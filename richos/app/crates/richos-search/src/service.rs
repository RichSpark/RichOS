//! The search service the palette and Rich's tool both call: one folder, one text list, one
//! meaning index, and the truth about which of them is ready.
//!
//! Search PRD v3.1. The parts this file owns:
//!
//! - **Text first.** The folder is read into memory on a background thread at start; text
//!   search answers from then on, whatever happens to the model or the index (*"Text search
//!   must work independently of Edge availability and model startup."*).
//! - **Meaning second.** On the same thread, after the text: load the embedder, open the index
//!   for this folder and this embedder, reconcile it with the folder by content hash
//!   (*"replace changed files' passage sets, remove missing files and keep compatible unchanged
//!   work … on startup redo any file still marked indexing"*), then index what is missing, in
//!   small batches, flushing before a batch is marked complete, and optimize once at the end.
//! - **Truthful status.** [`Status`] says whether meaning search is ready, indexing (with
//!   counts) or unavailable (with the reason), and where the index is kept.
//! - **Truthful fallback.** A request with Super Finder checked while meaning search is
//!   unavailable is answered with text matches and says so ([`SearchResponse::effective`]).
//! - **Current sources only.** Every result on a returned page is checked against the file on
//!   disk (still inside the folder, still a regular file, same content hash) and dropped if not;
//!   opening a result checks the same again.
use crate::chunk::CHUNKER_IDENTITY;
use crate::corpus::{self, Corpus, Document, Documents, FileVersion, MetadataSource};
use crate::embed::Embedder;
use crate::manifest::{point_id, Manifest, SourceEntry, SourceState};
use crate::query::{self, ParsedQuery};
use crate::rank::{self, Ranked, SemanticHit, Why};
use crate::vector::VectorIndex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex, OnceLock, RwLock};
use std::time::Instant;
use std::time::Duration;

/// Retrieval settings the harness may vary; the app uses [`Tuning::default`].
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tuning {
    /// Passages asked of the vector index per query.
    pub semantic_passages: usize,
    /// Distinct documents kept from them, best first.
    pub semantic_sources: usize,
    /// A passage scoring at or below this cosine similarity is not a meaning match. Zero keeps
    /// every passage with any similarity; the harness measures whether a floor helps.
    pub min_score: f32,
    /// Files indexed between two flushes of the index and the manifest.
    pub batch_files: usize,
}

impl Default for Tuning {
    fn default() -> Self {
        Tuning { semantic_passages: 120, semantic_sources: 40, min_score: 0.0, batch_files: 16 }
    }
}

/// Longest passage text a result carries (characters). Passages are at most
/// [`crate::chunk::MAX_CHARS`] already; this bounds the reply even if that changes.
pub const MAX_PASSAGE_CHARS: usize = 1400;
/// Largest page a caller may ask for.
pub const MAX_PAGE: usize = 50;
/// How long indexing steps aside before each passage while [`Config::busy`] says a turn is
/// running.
pub const BUSY_YIELD: std::time::Duration = std::time::Duration::from_millis(100);
const MODEL_RETRY_COOLDOWN: std::time::Duration = std::time::Duration::from_secs(5);
const INDEX_WRITE_BATCH: usize = 32;

pub type MakeEmbedder = Box<dyn Fn() -> Result<Box<dyn Embedder>, String> + Send + Sync>;
pub type Busy = Arc<dyn Fn() -> bool + Send + Sync>;
pub type Grant = Box<dyn Fn() -> bool + Send + Sync>;
type ReadProjection = dyn Fn(&dyn Fn() -> bool) -> Result<Vec<Arc<Document>>, String> + Send + Sync;
type WaitForProjection = dyn Fn(std::time::Duration) -> bool + Send + Sync;

/// A host-authorized source whose truth is a projection rather than a file tree.
/// The host revalidates the selected records against its live authority at query time.
pub struct ProjectionSource {
    pub index_key: PathBuf,
    pub read: Box<ReadProjection>,
    pub wait_for_change: Box<WaitForProjection>,
}
/// Local relevance scores for the already retrieved sources, in candidate order.
pub type Reranker = Arc<ScorePassages>;
type ScorePassages = dyn Fn(&str, &[String], &dyn Fn() -> bool) -> Option<Vec<f32>> + Send + Sync;

pub struct Config {
    /// `RICHOS_SEARCH_DOCUMENTS_ROOT`, or `None` when unset.
    pub root: Option<PathBuf>,
    /// The resolved `search` cache folder, or why it could not be resolved.
    pub cache: Result<PathBuf, String>,
    pub make_embedder: MakeEmbedder,
    /// Asked before each passage while indexing; `true` (a turn is running) makes indexing
    /// yield [`BUSY_YIELD`] first. Information, not a scheduler (PRD: *"`work_gate.rs` supplies
    /// busy information, not a scheduler"*): indexing slows while he is talking to Rich and
    /// never stops, and its thread already runs at utility priority.
    pub busy: Option<Busy>,
    pub tuning: Tuning,
}

/// The user-selected folder set. The shell owns authorization and supplies the
/// current exclusions (for example its own data directory and search cache).
#[derive(Clone, PartialEq, Eq)]
pub struct FolderSetConfig {
    pub selected: Vec<PathBuf>,
    pub excluded: Vec<PathBuf>,
    pub automatic: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum FolderStatus {
    /// No folder configured: the palette says "No search folder configured".
    None,
    Loading,
    Ready { files: usize, passages: usize, skipped: usize, links_skipped: usize },
    Error { message: String },
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum MeaningStatus {
    /// Waiting for the text to load, or loading the model.
    Starting,
    Indexing { files_done: usize, files_total: usize, passages_done: usize, passages_total: usize },
    Ready { files: usize, passages: usize },
    Unavailable { reason: String },
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Status {
    pub folder: FolderStatus,
    pub meaning: MeaningStatus,
    /// Where the index is kept (resolved `search` cache), or why it could not be resolved.
    pub index_location: String,
    /// Unreachable folders, separate from skipped files that could be counted.
    #[serde(skip_serializing_if = "is_zero")]
    pub unavailable_folders: usize,
    /// For a narrowed search, link skips are not attributed to individual folders.
    #[serde(skip_serializing_if = "is_false")]
    pub link_count_unknown: bool,
    /// Changes whenever the searchable set changes; part of a result's identity.
    pub generation: u64,
}

fn is_zero(value: &usize) -> bool {
    *value == 0
}

fn is_false(value: &bool) -> bool {
    !*value
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct SearchRequest {
    pub query: String,
    pub super_finder: bool,
    pub strict: bool,
    #[serde(default)]
    pub offset: usize,
    #[serde(default = "default_limit")]
    pub limit: usize,
}

fn default_limit() -> usize {
    12
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub struct Mode {
    pub super_finder: bool,
    pub strict: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct PassageView {
    pub heading: String,
    pub text: String,
    /// 1-based line of the passage in its file.
    pub line: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct DocHit {
    pub source_id: String,
    #[serde(skip_serializing)]
    pub revision: String,
    pub title: String,
    /// Path inside the search folder, for display.
    pub rel_path: String,
    pub modified_ms: u64,
    pub why: Why,
    /// The quoted spans this document contains, as folded.
    pub exact: Vec<String>,
    pub passage: PassageView,
}

/// Why a search returned no documents when it did, said in words by the caller.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Empty {
    /// Nothing typed.
    NoQuery,
    /// No folder, or the folder is unusable: see the status.
    NoFolder,
    /// Require quoted text is checked and a quote mark has no partner.
    QuoteMismatch,
    /// Require quoted text is checked and no document has every quoted span.
    NoExact,
    NoMatch,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct SearchResponse {
    pub requested: Mode,
    /// What was actually run: Super Finder is off here when it was asked for and meaning search
    /// is unavailable, which the caller must say (*"Super Finder unavailable; showing text
    /// matches"*).
    pub effective: Mode,
    pub status: Status,
    /// Documents in the whole ranked list (the page is `hits`).
    pub total: usize,
    pub offset: usize,
    pub hits: Vec<DocHit>,
    /// Ranked results passed over while filling this page because their file changed or left
    /// the folder. The page holds `limit` current results unless the list ran out first.
    pub dropped: usize,
    pub empty: Option<Empty>,
    /// The quoted spans and words the query was read as, for marking the excerpts.
    pub spans: Vec<String>,
    pub words: Vec<String>,
    /// Time in the service, query embedding included.
    pub elapsed_ms: f64,
}

/// What the meaning half holds once its model is loaded and its index open.
struct Meaning {
    index: VectorIndex,
    embedder: Box<dyn Embedder>,
    /// Use source identity and version, since a catalog edit can move a document's position.
    points: RwLock<HashMap<u64, (Arc<Document>, usize)>>,
}

enum IndexFailure {
    Model(String),
    Other(String),
}

impl From<String> for IndexFailure {
    fn from(reason: String) -> Self { Self::Other(reason) }
}

impl From<&str> for IndexFailure {
    fn from(reason: &str) -> Self { Self::Other(reason.into()) }
}

struct IndexWriter {
    meaning: Arc<Meaning>,
    manifest: Manifest,
    dir: PathBuf,
    #[cfg(target_os = "macos")]
    next_residency_attempt: Option<Instant>,
}

/// Coalesce small Edge writes without changing the durable publication unit.
/// A stopped worker drops unwritten vectors and the manifest still says indexing.
struct IndexWrites<'a> {
    index: &'a VectorIndex,
    pending: Vec<(u64, Vec<f32>)>,
}

impl<'a> IndexWrites<'a> {
    fn new(index: &'a VectorIndex) -> Self {
        Self { index, pending: Vec::with_capacity(INDEX_WRITE_BATCH) }
    }

    fn push(&mut self, id: u64, vector: Vec<f32>) -> Result<(), String> {
        self.pending.push((id, vector));
        if self.pending.len() == INDEX_WRITE_BATCH {
            self.index.upsert(std::mem::replace(&mut self.pending, Vec::with_capacity(INDEX_WRITE_BATCH)))?;
        }
        Ok(())
    }

    fn flush(self) -> Result<(), String> {
        self.index.upsert(self.pending)?;
        self.index.flush()
    }
}

struct MediaUpdate {
    path: String,
    doc: Result<Option<Arc<Document>>, String>,
}

#[derive(Clone, PartialEq, Eq)]
struct CacheKey {
    query: String,
    super_finder: bool,
    strict: bool,
    generation: u64,
    scope: Option<corpus::FolderScope>,
}

struct CachedRanking {
    snapshot: Arc<SearchableCorpus>,
    rows: Vec<Ranked>,
    query_vector: Option<Vec<f32>>,
    selected_passages: HashMap<usize, usize>,
    revision_path: Option<Vec<usize>>,
}

struct SearchableCorpus {
    corpus: Arc<Corpus>,
    lexical: Arc<rank::LexicalIndex>,
    revisions: Arc<crate::revisions::Revisions>,
    media: Vec<Arc<Document>>,
    skipped_media: Vec<corpus::Skipped>,
}

impl SearchableCorpus {
    fn docs(&self) -> Documents<'_> {
        Documents { base: &self.corpus.docs, media: &self.media }
    }
}

/// The background reader changes only the paths in each batch. A consumer
/// takes an immutable view of the media on demand and shares the base and
/// its postings with all other snapshots.
struct CorpusState {
    corpus: Arc<Corpus>,
    lexical: Arc<rank::LexicalIndex>,
    revisions: Arc<crate::revisions::Revisions>,
    media: BTreeMap<String, Result<Arc<Document>, corpus::Skipped>>,
    media_files: usize,
    passages: usize,
    snapshot: OnceLock<Arc<SearchableCorpus>>,
}

impl CorpusState {
    fn new(corpus: Arc<Corpus>, lexical: rank::LexicalIndex) -> Self {
        Self {
            passages: corpus.passage_count(),
            corpus,
            lexical: Arc::new(lexical),
            revisions: Arc::default(),
            media: BTreeMap::new(),
            media_files: 0,
            snapshot: OnceLock::new(),
        }
    }

    fn snapshot(&self) -> Arc<SearchableCorpus> {
        self.snapshot.get_or_init(|| {
            let mut media = Vec::with_capacity(self.media_files);
            let mut skipped_media = Vec::with_capacity(self.media.len() - self.media_files);
            for entry in self.media.values() {
                match entry {
                    Ok(doc) => media.push(doc.clone()),
                    Err(skipped) => skipped_media.push(skipped.clone()),
                }
            }
            Arc::new(SearchableCorpus { corpus: self.corpus.clone(), lexical: self.lexical.clone(), revisions: self.revisions.clone(), media, skipped_media })
        }).clone()
    }

    fn files(&self) -> usize {
        self.corpus.docs.len() + self.media_files
    }

    fn skipped(&self) -> usize {
        self.corpus.skipped.len() + self.media.len() - self.media_files
    }

    fn apply_media(&mut self, updates: &[MediaUpdate]) -> bool {
        let mut changed = false;
        for update in updates {
            let previous = match &update.doc {
                Ok(Some(doc)) => {
                    self.media_files += 1;
                    self.passages += doc.passages.len();
                    self.media.insert(update.path.clone(), Ok(doc.clone()))
                }
                Ok(None) => {
                    let removed = self.media.remove(&update.path);
                    if removed.is_none() { continue; }
                    removed
                }
                Err(reason) => {
                    if matches!(self.media.get(&update.path), Some(Err(old)) if old.reason == *reason) {
                        continue;
                    }
                    let skipped = corpus::Skipped { rel_path: update.path.clone(), reason: reason.clone() };
                    self.media.insert(update.path.clone(), Err(skipped))
                }
            };
            if let Some(Ok(doc)) = previous {
                self.media_files -= 1;
                self.passages -= doc.passages.len();
            }
            changed = true;
        }
        if changed {
            self.snapshot.take();
        }
        changed
    }
}

struct Inner {
    config: Config,
    folders: Option<FolderSetConfig>,
    projection: Option<ProjectionSource>,
    metadata: Option<MetadataSource>,
    reranker: Option<Reranker>,
    corpus: RwLock<Option<CorpusState>>,
    folder: RwLock<FolderStatus>,
    meaning_status: RwLock<MeaningStatus>,
    meaning: RwLock<Option<Arc<Meaning>>>,
    generation: AtomicU64,
    stop: AtomicBool,
    grant: Option<Grant>,
    access: Mutex<()>,
    last: Mutex<Option<(CacheKey, Arc<CachedRanking>)>>,
    retry_model_requested: AtomicBool,
    worker: Mutex<Option<std::thread::JoinHandle<()>>>,
    initial: (Mutex<bool>, Condvar),
}

impl Inner {
    fn initial_ready(&self) {
        *self.initial.0.lock().unwrap() = true;
        self.initial.1.notify_all();
    }
}

struct InitialRead<'a>(&'a Inner);

impl Drop for InitialRead<'_> {
    fn drop(&mut self) { self.0.initial_ready(); }
}

#[derive(Clone)]
pub struct SearchService(Arc<Inner>);

/// The index folder for one search folder and one embedder: a different model or chunking, or
/// a different folder, is a different index, so vectors are never mixed.
pub fn index_dir(cache: &Path, root: &Path, identity: &str) -> PathBuf {
    let digest = Sha256::digest(format!("{identity}\0{}", root.display()).as_bytes());
    let hex: String = digest.iter().take(8).map(|b| format!("{b:02x}")).collect();
    cache.join(format!("index-{hex}"))
}

#[cfg(target_os = "macos")]
fn lower_this_thread() {
    // QOS_CLASS_UTILITY (sys/qos.h): long-running work the user is not waiting on. The kernel
    // runs it behind interactive work and on efficiency cores where it can.
    extern "C" {
        fn pthread_set_qos_class_self_np(qos_class: u32, relative_priority: i32) -> i32;
    }
    unsafe {
        pthread_set_qos_class_self_np(0x11, 0);
    }
}

#[cfg(not(target_os = "macos"))]
fn lower_this_thread() {}

impl SearchService {
    /// Start the service: reading the folder and building the meaning index happen on a
    /// background thread; this returns at once.
    pub fn start(config: Config) -> Self {
        Self::start_with_grant(config, None, None, None, || {})
    }

    /// Read the corpus right away, then wait for the host's previous index to close.
    /// Background reads and embeddings check the grant even when nobody is searching.
    pub fn start_with_grant(
        config: Config,
        metadata: Option<MetadataSource>,
        reranker: Option<Reranker>,
        grant: Option<Grant>,
        before_index: impl FnOnce() + Send + 'static,
    ) -> Self {
        Self::start_configured(config, None, None, metadata, reranker, grant, before_index)
    }

    pub fn start_with_folders(
        config: Config,
        mut folders: FolderSetConfig,
        metadata: Option<MetadataSource>,
        reranker: Option<Reranker>,
        grant: Grant,
        before_index: impl FnOnce() + Send + 'static,
    ) -> Self {
        if let Ok(cache) = &config.cache {
            folders.excluded.push(cache.clone());
        }
        Self::start_configured(config, Some(folders), None, metadata, reranker, Some(grant), before_index)
    }

    pub fn start_projection(config: Config, source: ProjectionSource, reranker: Option<Reranker>) -> Self {
        Self::start_configured(config, None, Some(source), None, reranker, None, || {})
    }

    fn start_configured(
        config: Config,
        folders: Option<FolderSetConfig>,
        projection: Option<ProjectionSource>,
        metadata: Option<MetadataSource>,
        reranker: Option<Reranker>,
        grant: Option<Grant>,
        before_index: impl FnOnce() + Send + 'static,
    ) -> Self {
        let loading = projection.is_some()
            || folders.as_ref().map_or(config.root.is_some(), |scope| !scope.selected.is_empty());
        let service = SearchService(Arc::new(Inner {
            folder: RwLock::new(if loading { FolderStatus::Loading } else { FolderStatus::None }),
            config,
            folders,
            projection,
            metadata,
            reranker,
            corpus: RwLock::new(None),
            meaning_status: RwLock::new(MeaningStatus::Starting),
            meaning: RwLock::new(None),
            generation: AtomicU64::new(1),
            stop: AtomicBool::new(false),
            grant,
            access: Mutex::new(()),
            last: Mutex::new(None),
            retry_model_requested: AtomicBool::new(false),
            worker: Mutex::new(None),
            initial: (Mutex::new(false), Condvar::new()),
        }));
        service.spawn(false, before_index);
        service
    }

    fn spawn(&self, rebuild: bool, before_index: impl FnOnce() + Send + 'static) {
        let me = self.clone();
        let handle = std::thread::Builder::new()
            .name("richos-search".into())
            .spawn(move || {
                lower_this_thread();
                let _initial = InitialRead(&me.0);
                me.run(rebuild, before_index);
            })
            .expect("the search thread could not start");
        *self.0.worker.lock().unwrap() = Some(handle);
    }

    /// Stop background work and wait for it; the index is flushed as it closes.
    pub fn shutdown(&self) {
        self.request_stop();
        let mut worker = self.0.worker.lock().unwrap();
        if let Some(handle) = worker.take() {
            if handle.join().is_err() {
                eprintln!("document search: the search thread ended in a panic");
            }
        }
        // A query can hold a reference to the old index while its result is being discarded.
        // Release that reference before allowing a replacement to open the same index.
        let _access = self.0.access.lock().unwrap();
        *self.0.meaning.write().unwrap() = None;
    }

    pub fn request_stop(&self) {
        self.0.stop.store(true, Ordering::SeqCst);
    }

    /// Explicit Reindex: re-read the selected folders and reconcile the index with
    /// current files. The multi-folder index retains compatible vectors; a single-root rebuild starts fresh.
    pub fn reindex(&self) {
        self.shutdown();
        self.0.stop.store(false, Ordering::SeqCst);
        *self.0.initial.0.lock().unwrap() = false;
        *self.0.corpus.write().unwrap() = None;
        *self.0.meaning_status.write().unwrap() = MeaningStatus::Starting;
        if self.0.folders.as_ref().map_or(self.0.config.root.is_some(), |scope| !scope.selected.is_empty()) {
            *self.0.folder.write().unwrap() = FolderStatus::Loading;
        }
        self.bump();
        self.spawn(self.0.folders.is_none(), || {});
    }

    /// Wait (for tests and the harness) until the initial corpus and index have been processed.
    pub fn wait_idle(&self) {
        let ready = self.0.initial.0.lock().unwrap();
        let _ready = self.0.initial.1.wait_while(ready, |ready| !*ready).unwrap();
    }

    fn bump(&self) {
        self.0.generation.fetch_add(1, Ordering::SeqCst);
        *self.0.last.lock().unwrap() = None;
    }

    pub fn stopping(&self) -> bool {
        self.0.stop.load(Ordering::SeqCst)
    }

    fn background_stopping(&self) -> bool {
        if self.stopping() {
            return true;
        }
        if self.0.grant.as_ref().is_some_and(|authorized| !authorized()) {
            if !self.0.stop.swap(true, Ordering::SeqCst) {
                eprintln!("[richos] document search: background grant revoked");
            }
            return true;
        }
        self.stopping()
    }

    fn ready_for_background_passage(&self) -> bool {
        if self.0.config.busy.as_ref().is_some_and(|busy| busy()) {
            std::thread::sleep(BUSY_YIELD);
        }
        if self.stopping() { return false; }
        // Let the current query finish before submitting more inference. Release
        // the lock before embedding: a new query can always overtake a passage
        // already in flight on the isolated helper.
        drop(self.0.access.lock().unwrap());
        !self.background_stopping()
    }

    fn set_meaning(&self, status: MeaningStatus) {
        *self.0.meaning_status.write().unwrap() = status;
    }

    fn run(&self, mut rebuild: bool, before_index: impl FnOnce()) {
        if let Some(source) = &self.0.projection {
            self.run_projection(source);
            return;
        }
        let root = self.0.config.root.as_deref();
        let metadata = self.0.metadata.as_ref();
        if self.0.folders.as_ref().map_or(root.is_none(), |scope| scope.selected.is_empty()) {
            return;
        }
        let changes = metadata.map(|source| (source.watch)());
        let stopped = || self.background_stopping();
        let loaded = match &self.0.folders {
            Some(scope) => {
                let selected = if scope.automatic { corpus::automatic_roots(&scope.selected) } else { scope.selected.clone() };
                Ok(corpus::load_scope_until_stopped(&selected, &scope.excluded, scope.automatic, metadata, stopped))
            }
            None => corpus::load_until_stopped(root.expect("a pilot root was configured"), metadata, stopped),
        };
        let pending = match loaded {
            Ok(Some(c)) => c,
            Ok(None) => return,
            Err(message) => {
                *self.0.folder.write().unwrap() = FolderStatus::Error { message };
                self.set_meaning(MeaningStatus::Unavailable { reason: "No search folder to index.".into() });
                return;
            }
        };
        let base = Arc::new(pending.corpus);
        let Some(lexical) = rank::LexicalIndex::build(&base, || self.background_stopping()) else { return };
        let Some(revisions) = crate::revisions::Revisions::build(&base, &stopped) else { return };
        let mut state = CorpusState::new(base.clone(), lexical);
        state.revisions = Arc::new(revisions);
        self.publish_corpus(state);
        if self.0.folders.is_some() && base.roots.is_empty() {
            self.set_meaning(MeaningStatus::Unavailable { reason: "None of the selected search folders can be read.".into() });
            return;
        }

        self.0.retry_model_requested.store(false, Ordering::Release);
        let (mut writer, mut retry_after, initial_media) = std::thread::scope(|scope| {
            let reader = metadata.map(|source| {
                let corpus = base.as_ref();
                let paths = &pending.media;
                scope.spawn(move || {
                    lower_this_thread();
                    self.read_media(corpus, paths, source)
                })
            });
            before_index();
            let pending_paths: HashSet<_> = pending.media.iter().map(String::as_str).collect();
            let (writer, retry_after) = if self.background_stopping() {
                (None, None)
            } else {
                match self.build_meaning(&mut rebuild, &base, &[], &pending_paths) {
                    Ok(writer) => (writer, None),
                    Err(failure) => (None, self.index_failed(failure)),
                }
            };
            let initial = reader.map(|reader| reader.join().expect("metadata reader panicked")).unwrap_or_default();
            (writer, retry_after, initial)
        });
        if let Some(failure) = self.update_media_index(&mut writer, &initial_media) {
            retry_after = self.index_failed(failure);
        }
        // Give a transient failure one delayed retry even if nobody searches.
        // Further retry bursts require a new meaning search and the same cooldown.
        self.0.retry_model_requested.store(retry_after.is_some(), Ordering::Release);
        self.0.initial_ready();
        let mut changes = changes;
        while !self.stopping() {
            #[cfg(target_os = "macos")]
            let check_residency = writer.as_mut().is_some_and(|writer| self.maintain_resident_vectors(writer));
            #[cfg(not(target_os = "macos"))]
            let check_residency = false;
            if retry_after.is_some_and(|due| Instant::now() >= due)
                && self.0.retry_model_requested.swap(false, Ordering::AcqRel)
            {
                let snapshot = self.corpus_snapshot();
                if let Some(snapshot) = snapshot {
                    self.set_meaning(MeaningStatus::Starting);
                    match self.build_meaning(&mut rebuild, &snapshot.corpus, &snapshot.media, &HashSet::new()) {
                        Ok(recovered) => {
                            writer = recovered;
                            retry_after = None;
                        }
                        Err(failure) => retry_after = self.index_failed(failure),
                    }
                }
            }
            let (Some(source), Some(receiver)) = (metadata, &changes) else {
                if check_residency || retry_after.is_some() && self.0.retry_model_requested.load(Ordering::Acquire) {
                    std::thread::sleep(if check_residency { Duration::from_secs(1) } else { BUSY_YIELD });
                    continue;
                }
                break;
            };
            let paths = match receiver.recv_timeout(BUSY_YIELD) {
                Ok(paths) => paths,
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
                Err(mpsc::RecvTimeoutError::Disconnected) => {
                    changes = None;
                    continue;
                }
            };
            let paths: BTreeSet<_> = paths.into_iter().chain(receiver.try_iter().flatten())
                .filter_map(|path| base.catalog_key(root, &path, source)).collect();
            if !paths.is_empty() {
                let updates = self.read_media(&base, &paths.into_iter().collect::<Vec<_>>(), source);
                if let Some(failure) = self.update_media_index(&mut writer, &updates) {
                    retry_after = self.index_failed(failure);
                    self.0.retry_model_requested.store(retry_after.is_some(), Ordering::Release);
                }
            }
        }
    }

    fn run_projection(&self, source: &ProjectionSource) {
        let stopped = || self.stopping();
        let mut previous: Option<Arc<Corpus>> = None;
        let mut writer = None;
        let mut retry_after = None;
        let mut refresh = true;
        while !stopped() {
            if refresh {
                match (source.read)(&stopped) {
                    Ok(mut docs) if !stopped() => {
                        docs.sort_unstable_by(|a, b| a.rel_path.cmp(&b.rel_path));
                        let corpus = Arc::new(Corpus { root: source.index_key.clone(), docs, ..Corpus::default() });
                        if let Some(lexical) = rank::LexicalIndex::build(&corpus, stopped) {
                            self.publish_corpus(CorpusState::new(corpus.clone(), lexical));
                            if let Some(old) = previous.replace(corpus.clone()) {
                                let changes = projection_updates(&old, &corpus);
                                if let Some(failure) = self.update_media_index(&mut writer, &changes) {
                                    retry_after = self.index_failed(failure);
                                }
                            }
                        }
                    }
                    Err(message) if !stopped() => {
                        writer = None;
                        previous = None;
                        *self.0.corpus.write().unwrap() = None;
                        *self.0.folder.write().unwrap() = FolderStatus::Error { message: message.clone() };
                        self.meaning_failed(message);
                    }
                    _ => break,
                }
            }
            if writer.is_none() && retry_after.is_none_or(|due| Instant::now() >= due) {
                match previous.as_ref() {
                    Some(corpus) if corpus.docs.is_empty() => {
                        self.set_meaning(MeaningStatus::Ready { files: 0, passages: 0 });
                    }
                    Some(corpus) => {
                        let access = self.0.access.lock().unwrap();
                        *self.0.meaning.write().unwrap() = None;
                        drop(access);
                        match self.build_meaning(&mut false, corpus, &[], &HashSet::new()) {
                            Ok(index) => { writer = index; retry_after = None; }
                            Err(failure) => {
                                retry_after = self.index_failed(failure).or_else(|| Some(Instant::now() + MODEL_RETRY_COOLDOWN));
                            }
                        }
                    }
                    None => {}
                }
            }
            self.0.initial_ready();
            refresh = (source.wait_for_change)(BUSY_YIELD);
        }
    }

    fn corpus_snapshot(&self) -> Option<Arc<SearchableCorpus>> {
        self.0.corpus.read().unwrap().as_ref().map(CorpusState::snapshot)
    }

    fn publish_corpus(&self, state: CorpusState) {
        let status = self.folder_status(&state);
        *self.0.corpus.write().unwrap() = Some(state);
        *self.0.folder.write().unwrap() = status;
        self.bump();
    }

    fn folder_status(&self, state: &CorpusState) -> FolderStatus {
        if self.0.folders.is_some() && state.corpus.roots.is_empty() {
            FolderStatus::Error { message: "None of the selected search folders can be read.".into() }
        } else {
            FolderStatus::Ready {
                files: state.files(),
                passages: state.passages,
                skipped: state.skipped(),
                links_skipped: state.corpus.links_skipped,
            }
        }
    }

    fn meaning_failed(&self, reason: String) {
        *self.0.meaning.write().unwrap() = None;
        self.set_meaning(MeaningStatus::Unavailable { reason });
        self.bump();
    }

    fn index_failed(&self, failure: IndexFailure) -> Option<Instant> {
        let (reason, retry_after) = match failure {
            IndexFailure::Model(reason) => (reason, Some(Instant::now() + MODEL_RETRY_COOLDOWN)),
            IndexFailure::Other(reason) => (reason, None),
        };
        self.meaning_failed(reason);
        retry_after
    }

    fn build_meaning(&self, rebuild: &mut bool, corpus: &Corpus, media: &[Arc<Document>], pending_media: &HashSet<&str>) -> Result<Option<IndexWriter>, IndexFailure> {
        let cache = self.0.config.cache.clone()?;
        let embedder = (self.0.config.make_embedder)()?;
        embedder.prepare(&|| self.background_stopping()).map_err(IndexFailure::Model)?;
        if self.background_stopping() {
            return Ok(None);
        }
        let identity = format!("{}|{}", embedder.identity(), CHUNKER_IDENTITY);
        // Folder changes reconcile one derived shard, so adding an unrelated root
        // does not embed every previously included file again.
        let index_key = if self.0.folders.is_some() { Path::new("richfinder-folder-set-v1") } else { corpus.root.as_path() };
        let dir = index_dir(&cache, index_key, &identity);
        if *rebuild && dir.exists() {
            std::fs::remove_dir_all(&dir).map_err(|e| format!("The old search index could not be removed: {e}"))?;
        }
        *rebuild = false;
        let (index, mut manifest) = open_index(&dir, embedder.dimension(), &identity)?;
        let meaning = Arc::new(Meaning { index, embedder, points: RwLock::new(HashMap::new()) });

        // Reconcile what the index holds with the folder as it is now.
        let docs = Documents { base: &corpus.docs, media };
        let by_id: BTreeMap<_, _> = docs.iter().map(|doc| (doc.id.as_str(), doc)).collect();
        let mut stale: Vec<u64> = Vec::new();
        let mut keep = HashMap::new();
        manifest.sources.retain(|id, entry| {
            if pending_media.contains(entry.rel_path.as_str()) {
                // Reuse the vectors once the portable or catalog note verifies.
                return true;
            }
            let current = by_id.get(id.as_str()).copied();
            match current {
                Some(doc) if entry.state == SourceState::Complete && entry.hash == doc.hash && entry.points.len() == doc.passages.len() => {
                    entry.rel_path.clone_from(&doc.rel_path);
                    for (p, point) in entry.points.iter().enumerate() {
                        keep.insert(*point, (doc.clone(), p));
                    }
                    true
                }
                _ => {
                    stale.extend(entry.points.iter().copied());
                    false
                }
            }
        });
        meaning.index.delete(&stale)?;
        meaning.index.flush()?;
        manifest.save(&dir)?;
        if self.background_stopping() { return Ok(None); }
        let mut passages_done = keep.len();
        *meaning.points.write().unwrap() = keep;
        *self.0.meaning.write().unwrap() = Some(meaning.clone());

        let mut todo: Vec<_> = docs.iter().filter(|doc| !manifest.sources.contains_key(&doc.id)).collect();
        // A retry with both kinds of documents keeps the original path order.
        if !media.is_empty() {
            todo.sort_unstable_by(|a, b| a.rel_path.cmp(&b.rel_path));
        }
        let files_total = docs.len();
        let passages_total = docs.iter().map(|d| d.passages.len()).sum();
        let mut files_done = files_total - todo.len();
        self.bump();
        let report = |files_done: usize, passages_done: usize| {
            if files_done == files_total {
                MeaningStatus::Ready { files: files_total, passages: passages_total }
            } else {
                MeaningStatus::Indexing { files_done, files_total, passages_done, passages_total }
            }
        };
        self.set_meaning(report(files_done, passages_done));

        let stopping = || self.background_stopping();
        let mut bulk_indexer = if todo.is_empty() { None } else { meaning.embedder.bulk_indexer() };
        for batch in todo.chunks(self.0.config.tuning.batch_files.max(1)) {
            if self.background_stopping() {
                return Ok(None);
            }
            // Mark the batch indexing, with the points it will write, before writing any.
            for &doc in batch {
                manifest.sources.insert(
                    doc.id.clone(),
                    SourceEntry {
                        rel_path: doc.rel_path.clone(),
                        hash: doc.hash.clone(),
                        state: SourceState::Indexing,
                        points: (0..doc.passages.len()).map(|p| point_id(&doc.id, &doc.hash, p)).collect(),
                        locators: doc.passages.iter().map(|p| (p.start, p.end, p.line)).collect(),
                    },
                );
            }
            manifest.save(&dir)?;
            let mut writes = IndexWrites::new(&meaning.index);
            for &doc in batch {
                for (p, passage) in doc.passages.iter().enumerate() {
                    if !self.ready_for_background_passage() {
                        return Ok(None);
                    }
                    let text = embedding_text(&doc.title, &passage.heading, passage.text(&doc.text));
                    let vector = if let Some(index) = &mut bulk_indexer {
                        index(&text, &stopping).map_err(IndexFailure::Model)?
                    } else {
                        meaning.embedder.embed_for_index(&[&text], &stopping)
                            .map_err(IndexFailure::Model)?.pop().ok_or("The embedding model returned nothing.")?
                    };
                    if self.background_stopping() {
                        return Ok(None);
                    }
                    writes.push(point_id(&doc.id, &doc.hash, p), vector)?;
                }
            }
            writes.flush()?;
            {
                let mut points = meaning.points.write().unwrap();
                for &doc in batch {
                    if let Some(entry) = manifest.sources.get_mut(&doc.id) {
                        entry.state = SourceState::Complete;
                        for (p, point) in entry.points.iter().enumerate() {
                            points.insert(*point, (doc.clone(), p));
                        }
                    }
                    files_done += 1;
                    passages_done += doc.passages.len();
                }
            }
            manifest.save(&dir)?;
            self.bump();
            self.set_meaning(report(files_done, passages_done));
        }
        drop(bulk_indexer);
        if !todo.is_empty() && !self.background_stopping() {
            meaning.index.optimize()?;
        }
        self.set_meaning(report(files_done, passages_done));
        Ok(Some(IndexWriter {
            meaning, manifest, dir,
            #[cfg(target_os = "macos")]
            next_residency_attempt: (self.0.projection.is_none() && passages_done >= 50_000).then(Instant::now),
        }))
    }

    #[cfg(target_os = "macos")]
    fn maintain_resident_vectors(&self, writer: &mut IndexWriter) -> bool {
        let Some(due) = writer.next_residency_attempt else { return false; };
        let index = &writer.meaning.index;
        let stopped = || self.background_stopping() || self.0.config.busy.as_ref().is_some_and(|busy| busy());
        if due > Instant::now() || index.has_resident_vector_pages() || index.vector_memory_pressure() || stopped() {
            return true;
        }
        let began = Instant::now();
        writer.next_residency_attempt = Some(began + Duration::from_secs(5));
        match index.keep_vector_pages_resident(&stopped) {
            Ok(Some(0)) => writer.next_residency_attempt = None,
            Ok(Some(bytes)) => eprintln!("[richos] document search: kept {bytes} vector bytes resident in {} ms", began.elapsed().as_millis()),
            Ok(None) => (),
            Err(_) => {
                eprintln!("[richos] document search: resident vectors unavailable, continuing with mapped storage");
                writer.next_residency_attempt = None;
            }
        }
        writer.next_residency_attempt.is_some()
    }

    fn read_media(&self, corpus: &Corpus, paths: &[String], source: &MetadataSource) -> Vec<MediaUpdate> {
        let mut updates = Vec::new();
        for batch in paths.chunks(8) {
            let start = updates.len();
            for path in batch {
                if self.background_stopping() {
                    return updates;
                }
                let doc = corpus.origin(path).map_or(Ok(None), |(root, relative)| {
                    if !root.join(relative).exists() { return Ok(None); }
                    corpus.resolve_key(path)?;
                    let mut doc = corpus::read_metadata_document(root, relative, source, self.0.config.cache.as_deref().ok())?;
                    if let Some(doc) = &mut doc {
                        corpus.key_media_document(path, doc);
                    }
                    Ok(doc)
                });
                updates.push(MediaUpdate { path: path.clone(), doc });
            }
            if self.stopping() { break; }
            let mut corpus = self.0.corpus.write().unwrap();
            let Some(state) = corpus.as_mut() else { break };
            if state.apply_media(&updates[start..]) {
                *self.0.folder.write().unwrap() = self.folder_status(state);
                drop(corpus);
                self.bump();
            }
        }
        updates
    }

    fn update_media_index(&self, writer: &mut Option<IndexWriter>, updates: &[MediaUpdate]) -> Option<IndexFailure> {
        if updates.is_empty() || self.stopping() {
            return None;
        }
        let failure = self.write_media(writer.as_mut()?, updates).err();
        if failure.is_some() {
            *writer = None;
        }
        failure
    }

    fn write_media(&self, writer: &mut IndexWriter, updates: &[MediaUpdate]) -> Result<(), IndexFailure> {
        let IndexWriter { meaning, manifest, dir, .. } = writer;
        let stopping = || self.background_stopping();
        let mut bulk_indexer = meaning.embedder.bulk_indexer();
        for update in updates {
            if self.background_stopping() {
                return Ok(());
            }
            let id = corpus::source_id(&update.path);
            let doc = update.doc.as_ref().ok().and_then(Option::as_ref);
            let old = manifest.sources.get(&id);
            if let Some((doc, entry)) = doc.zip(old).filter(|(doc, entry)| {
                entry.state == SourceState::Complete && entry.hash == doc.hash && entry.points.len() == doc.passages.len()
            }) {
                let mut points = meaning.points.write().unwrap();
                for (i, &id) in entry.points.iter().enumerate() {
                    points.insert(id, (doc.clone(), i));
                }
                continue;
            }
            if old.is_none() && doc.is_none() {
                continue;
            }
            let stale = old.map(|entry| entry.points.clone()).unwrap_or_default();
            let fresh: Vec<_> = doc.map(|doc| (0..doc.passages.len()).map(|i| point_id(&id, &doc.hash, i)).collect()).unwrap_or_default();
            let mut pending = stale.clone();
            pending.extend_from_slice(&fresh);
            let locators = doc.map(|doc| doc.passages.iter().map(|p| (p.start, p.end, p.line)).collect()).unwrap_or_default();
            manifest.sources.insert(id.clone(), SourceEntry {
                rel_path: update.path.clone(),
                hash: doc.map(|doc| doc.hash.clone()).unwrap_or_default(),
                state: SourceState::Indexing,
                points: pending,
                locators,
            });
            manifest.save(dir)?;
            {
                let mut points = meaning.points.write().unwrap();
                for id in &stale {
                    points.remove(id);
                }
            }
            meaning.index.delete(&stale)?;
            if let Some(doc) = doc {
                let mut writes = IndexWrites::new(&meaning.index);
                for (passage, &id) in doc.passages.iter().zip(&fresh) {
                    if !self.ready_for_background_passage() {
                        return Ok(());
                    }
                    let text = embedding_text(&doc.title, &passage.heading, passage.text(&doc.text));
                    let vector = if let Some(index) = &mut bulk_indexer {
                        index(&text, &stopping).map_err(IndexFailure::Model)?
                    } else {
                        meaning.embedder.embed_for_index(&[&text], &stopping)
                            .map_err(IndexFailure::Model)?.pop().ok_or("The embedding model returned nothing.")?
                    };
                    if self.background_stopping() {
                        return Ok(());
                    }
                    writes.push(id, vector)?;
                }
                writes.flush()?;
                if let Some(entry) = manifest.sources.get_mut(&id) {
                    entry.state = SourceState::Complete;
                    entry.points = fresh.clone();
                }
                manifest.save(dir)?;
                let mut points = meaning.points.write().unwrap();
                for (i, id) in fresh.into_iter().enumerate() {
                    points.insert(id, (doc.clone(), i));
                }
            } else {
                meaning.index.flush()?;
                manifest.sources.remove(&id);
                manifest.save(dir)?;
            }
        }
        if let Some(snapshot) = self.0.corpus.read().unwrap().as_ref() {
            self.set_meaning(MeaningStatus::Ready { files: snapshot.files(), passages: snapshot.passages });
        }
        self.bump();
        Ok(())
    }

    pub fn status(&self) -> Status {
        let unavailable_folders = self.0.corpus.read().unwrap().as_ref().map_or(0, |s| s.corpus.unavailable.len());
        Status {
            folder: self.0.folder.read().unwrap().clone(),
            meaning: self.0.meaning_status.read().unwrap().clone(),
            index_location: match &self.0.config.cache {
                Ok(p) => p.display().to_string(),
                Err(e) => e.clone(),
            },
            unavailable_folders,
            link_count_unknown: false,
            generation: self.0.generation.load(Ordering::SeqCst),
        }
    }

    /// The roots in the current corpus. Listing them does not traverse a drive.
    pub fn searchable_folders(&self) -> Vec<(String, PathBuf)> {
        if self.0.projection.is_some() { return Vec::new(); }
        let corpus = self.0.corpus.read().unwrap();
        let Some(snapshot) = corpus.as_ref() else { return Vec::new() };
        let corpus = &snapshot.corpus;
        if self.0.folders.is_none() && !corpus.root.as_os_str().is_empty() {
            return vec![(corpus::source_id(&corpus.root.to_string_lossy()), corpus.root.clone())];
        }
        corpus.roots.iter().map(|(id, root)| (id.clone(), root.clone())).collect()
    }

    pub fn folder_options(&self) -> Vec<corpus::SearchFolder> {
        self.corpus_snapshot().map_or_else(Vec::new, |snapshot| snapshot.corpus.folder_options(snapshot.docs()))
    }

    /// A request can narrow to IDs from this corpus only. Old or invented IDs
    /// grant nothing, including when a folder setting changes mid-request.
    pub fn limit_to_folder_ids(&self, ids: &[String]) -> corpus::FolderScope {
        let ids: std::collections::HashSet<_> = ids.iter().map(String::as_str).collect();
        let (direct, trees): (Vec<_>, Vec<_>) = self.folder_options().into_iter()
            .filter(|folder| folder.unavailable.is_none() && ids.contains(folder.id().as_str()))
            .partition(|folder| folder.direct);
        corpus::FolderScope::with_direct(trees.into_iter().map(|folder| folder.path).collect(),
            direct.into_iter().map(|folder| folder.path).collect())
    }

    /// The meaning half, when it can answer: a model loaded and at least the reconciled part of
    /// an index open. While indexing, it answers from the files already complete.
    fn meaning_for_query(&self) -> Option<Arc<Meaning>> {
        match &*self.0.meaning_status.read().unwrap() {
            MeaningStatus::Ready { .. } | MeaningStatus::Indexing { .. } => self.0.meaning.read().unwrap().clone(),
            MeaningStatus::Unavailable { .. } => {
                self.0.retry_model_requested.store(true, Ordering::Release);
                None
            }
            _ => None,
        }
    }

    /// Suggest names from the existing index without opening documents,
    /// embedding the query or waiting for a reader or writer to release it.
    pub fn indexed_names(
        &self,
        scope: Option<&corpus::FolderScope>,
        deadline: Instant,
        anchors: &[String],
        allow_path: impl Fn(&Path) -> bool,
        mut relevant: impl FnMut(&str) -> bool,
        mut body_names: impl FnMut(&str) -> Vec<String>,
    ) -> (Vec<String>, Vec<String>) {
        if scope.is_some_and(corpus::FolderScope::is_empty) || self.stopping() || self.0.projection.is_some() {
            return (Vec::new(), Vec::new());
        }
        let Ok(_access) = self.0.access.try_lock() else { return (Vec::new(), Vec::new()) };
        let Ok(corpus) = self.0.corpus.try_read() else { return (Vec::new(), Vec::new()) };
        let Some(snapshot) = corpus.as_ref().map(CorpusState::snapshot) else { return (Vec::new(), Vec::new()) };
        drop(corpus);
        let corpus = &snapshot.corpus;
        let path_for = |document: &Document| {
            if scope.is_some_and(|limit| !corpus.in_scope(&document.rel_path, limit)) { return None; }
            corpus.indexed_path(&document.rel_path).filter(|path| allow_path(path))
        };
        let candidates = snapshot.lexical.dictation_documents(anchors, 24);
        let mut local = std::collections::BTreeSet::new();
        for &index in candidates.iter().take(24) {
            if local.len() >= 24 || Instant::now() >= deadline { break; }
            let document = &corpus.docs[index];
            if path_for(document).is_none() || !still_current(corpus, document) { continue; }
            let end = document.text.floor_char_boundary(8_192.min(document.text.len()));
            local.extend(body_names(&document.text[..end]));
        }
        let mut names = Vec::new();
        let mut scanned = std::collections::BTreeSet::new();
        for index in candidates.into_iter().chain(0..snapshot.docs().len()) {
            if names.len() >= 12 || Instant::now() >= deadline {
                break;
            }
            if !scanned.insert(index) { continue; }
            let document = &snapshot.docs()[index];
            let Some(path) = path_for(document) else { continue };
            let stem = path.file_stem().and_then(|name| name.to_str()).unwrap_or_default();
            for source in [document.title.as_str(), stem] {
                if source.len() <= 160 && relevant(source) && !names.iter().any(|name| name == source)
                    && still_current(corpus, document) {
                    names.push(source.to_owned());
                }
            }
        }
        names.truncate(12);
        if self.stopping() { (Vec::new(), Vec::new()) } else { (names, local.into_iter().take(24).collect()) }
    }

    pub fn search(&self, request: &SearchRequest) -> SearchResponse {
        self.search_while_current(request, &|| false).expect("a search without cancellation returns a response")
    }

    pub fn search_while_current(&self, request: &SearchRequest, obsolete: &dyn Fn() -> bool) -> Option<SearchResponse> {
        self.search_in_folders_while_current(request, None, obsolete)
    }

    /// Optional company or request limit, applied before ranking. A supplied
    /// empty grant searches no files. The shell must use its current verified grant.
    pub fn search_in_folders_while_current(&self, request: &SearchRequest, scope: Option<&corpus::FolderScope>, obsolete: &dyn Fn() -> bool) -> Option<SearchResponse> {
        self.search_checked(request, scope, obsolete, &|corpus, document| {
            self.0.projection.is_none() && still_current(corpus, document)
        })
    }

    pub fn search_projection(
        &self,
        request: &SearchRequest,
        obsolete: &dyn Fn() -> bool,
        current: &dyn Fn(&Document) -> bool,
    ) -> Option<SearchResponse> {
        self.0.projection.as_ref()?;
        self.search_checked(request, None, obsolete, &|_, document| current(document))
    }

    fn search_checked(
        &self,
        request: &SearchRequest,
        scope: Option<&corpus::FolderScope>,
        obsolete: &dyn Fn() -> bool,
        current: &dyn Fn(&Corpus, &Document) -> bool,
    ) -> Option<SearchResponse> {
        let started = Instant::now();
        if obsolete() { return None; }
        let _access = self.0.access.lock().unwrap();
        if obsolete() { return None; }
        trace_query_stage("lock", started);
        let parsed = query::parse(&request.query);
        let requested = Mode { super_finder: request.super_finder, strict: request.strict };
        let generation = self.0.generation.load(Ordering::SeqCst);
        let stopped = self.stopping();
        let snapshot = if stopped { None } else { self.corpus_snapshot() };
        let meaning = if request.super_finder && !stopped { self.meaning_for_query() } else { None };
        let effective = Mode { super_finder: meaning.is_some(), strict: request.strict };
        let mut response = SearchResponse {
            requested,
            effective,
            status: Status { generation, ..self.status() },
            total: 0,
            offset: request.offset,
            hits: Vec::new(),
            dropped: 0,
            empty: None,
            spans: parsed.spans.clone(),
            words: parsed.words.clone(),
            elapsed_ms: 0.0,
        };
        let Some(snapshot) = snapshot else {
            response.empty = Some(Empty::NoFolder);
            return Some(finish(response, started));
        };
        let corpus = snapshot.corpus.as_ref();
        let docs = snapshot.docs();
        if self.0.folders.is_some() && corpus.roots.is_empty() {
            response.empty = Some(Empty::NoFolder);
            return Some(finish(response, started));
        }
        let allowed_points = if let Some(scope) = scope {
            let status_meaning = meaning.clone().or_else(|| self.meaning_for_query());
            let points = restrict_status(&mut response.status, &snapshot, status_meaning.as_deref(), scope);
            if scope.is_empty() {
                response.effective.super_finder = false;
                response.empty = Some(Empty::NoFolder);
                return Some(finish(response, started));
            }
            Some(points)
        } else {
            None
        };
        if parsed.is_empty() {
            response.empty = Some(Empty::NoQuery);
            return Some(finish(response, started));
        }
        if request.strict && parsed.unmatched_quote {
            response.empty = Some(Empty::QuoteMismatch);
            return Some(finish(response, started));
        }
        let key = CacheKey {
            query: request.query.trim().to_string(),
            super_finder: effective.super_finder,
            strict: request.strict,
            generation: response.status.generation,
            scope: scope.cloned(),
        };
        let revision_current = |index: usize| {
            let doc = &docs[index];
            !obsolete() && scope.is_none_or(|scope| corpus.in_scope(&doc.rel_path, scope))
                && current(corpus, doc)
        };
        let cached = self.0.last.lock().unwrap().as_ref()
            .filter(|(k, ranking)| *k == key && Arc::ptr_eq(&ranking.snapshot, &snapshot))
            .map(|(_, ranking)| ranking.clone());
        let cached = cached.filter(|ranking| ranking.revision_path.as_ref().is_none_or(|path| path.iter().copied().all(revision_current)));
        let ranked = match cached {
            Some(r) => r,
            None => {
                let phase = Instant::now();
                let mut lexical = snapshot.lexical.search(docs, &parsed, request.strict);
                if let Some(scope) = scope {
                    lexical.retain(|hit| corpus.in_scope(&docs[hit.doc].rel_path, scope));
                }
                trace_query_stage("lexical", phase);
                if obsolete() { return None; }
                let semantic = meaning.as_ref().map(|m| semantic_hits(m, docs, &request.query, &self.0.config.tuning, allowed_points.as_deref()));
                if obsolete() { return None; }
                let (semantic, query_vector) = match semantic {
                    Some(Ok((hits, query_vector))) => (Some(hits), (!query_vector.is_empty()).then_some(query_vector)),
                    Some(Err(_)) => {
                        // The model failed on this query: answer with text and say so.
                        response.effective.super_finder = false;
                        (None, None)
                    }
                    None => (None, None),
                };
                let mut rows = rank::rank_documents(docs, &parsed, request.strict, &lexical, semantic.as_deref());
                let selected_passages = if parsed.spans.is_empty() && !parsed.unmatched_quote && rows.len() > 1 {
                    self.0.reranker.as_ref().zip(meaning.as_deref()).zip(query_vector.as_deref())
                        .map(|((reranker, meaning), vector)| {
                            rerank_sources(&mut rows, docs, &parsed, request.query.trim(), (meaning, vector), reranker, obsolete)
                        }).unwrap_or_default()
                } else {
                    HashMap::new()
                };
                let revision_path = request.super_finder.then(|| parsed.latest_topic()).flatten().and_then(|topic| {
                    let phase = Instant::now();
                    let checked = std::cell::RefCell::new(HashMap::new());
                    let fresh = |doc| {
                        if obsolete() { return false; }
                        *checked.borrow_mut().entry(doc).or_insert_with(|| revision_current(doc))
                    };
                    snapshot.revisions.add_linked_results(&mut rows, docs, topic, &fresh);
                    let path = snapshot.revisions.promote(&mut rows, docs, topic, fresh);
                    trace_query_stage(if path.is_some() { "revision_promoted" } else { "revision_no_match" }, phase);
                    path
                });
                if obsolete() { return None; }
                let ranked = Arc::new(CachedRanking { snapshot: snapshot.clone(), rows, query_vector, selected_passages, revision_path });
                let mut last = self.0.last.lock().unwrap();
                if response.effective.super_finder == effective.super_finder
                    && self.0.generation.load(Ordering::SeqCst) == generation
                {
                    *last = Some((key, ranked.clone()));
                }
                ranked
            }
        };
        response.total = ranked.rows.len();
        if ranked.rows.is_empty() {
            response.empty = Some(if request.strict && !parsed.spans.is_empty() { Empty::NoExact } else { Empty::NoMatch });
            return Some(finish(response, started));
        }
        // The page is filled from the rows after a dropped one, so an empty page means no
        // current document is left from `offset` on, never that the first rows looked at had
        // left the folder (fifth review: the first twelve deleted gave an empty first page and
        // "No documents match." while two still matched). `offset + hits + dropped` is where
        // this page stopped looking, the next page's offset.
        let limit = request.limit.clamp(1, MAX_PAGE);
        for row in ranked.rows.iter().skip(request.offset) {
            if obsolete() { return None; }
            if self.stopping() || response.hits.len() == limit {
                break;
            }
            let doc = &docs[row.doc];
            if !current(corpus, doc) {
                response.dropped += 1;
                continue;
            }
            let passage = ranked.selected_passages.get(&row.doc).copied().unwrap_or_else(|| {
                selected_passage(doc, row, &parsed, meaning.as_deref().zip(ranked.query_vector.as_deref())).evidence
            });
            let mut result = hit(doc, row, &parsed, passage);
            if let Some(path) = corpus.display_key(&doc.rel_path) {
                result.rel_path = path;
            }
            response.hits.push(result);
        }
        (!obsolete()).then(|| finish(response, started))
    }

    /// Which of `texts` is closest in meaning to `query`, by the same model the index uses:
    /// for a passage matched by meaning alone, which stretch of it to show when only part fits.
    /// `None` when meaning search is not available or the model fails; the caller then keeps
    /// the passage's beginning.
    pub fn closest_in_meaning(&self, query: &str, texts: &[&str]) -> Option<usize> {
        let _access = self.0.access.lock().unwrap();
        if self.background_stopping() {
            return None;
        }
        let meaning = self.meaning_for_query()?;
        let mut all = Vec::with_capacity(texts.len() + 1);
        all.push(query.trim());
        all.extend_from_slice(texts);
        let vectors = meaning.embedder.embed_query(&all).ok()?;
        if self.background_stopping() {
            return None;
        }
        let (q, rest) = vectors.split_first()?;
        let dot = |v: &Vec<f32>| v.iter().zip(q).map(|(a, b)| a * b).sum::<f32>();
        rest.iter().enumerate().max_by(|a, b| dot(a.1).total_cmp(&dot(b.1)).then(b.0.cmp(&a.0))).map(|(i, _)| i)
    }

    /// The file behind a result, for Open original: found by its source ID, resolved inside the
    /// folder, and refused unless it is still the version that was searched.
    pub fn resolve_for_open(&self, source_id: &str) -> Result<PathBuf, String> {
        let _access = self.0.access.lock().unwrap();
        if self.stopping() {
            return Err("That document is not in the search folder.".into());
        }
        let snapshot = self.corpus_snapshot().ok_or("No search folder is configured.")?;
        let corpus = &snapshot.corpus;
        let doc = snapshot.docs().iter().find(|d| d.id == source_id).ok_or("That document is not in the search folder.")?;
        let path = corpus.resolve_key(&doc.rel_path)?;
        let current = if let Some(version) = &doc.metadata_version {
            std::fs::metadata(&path).map(|meta| FileVersion::of(&meta) == *version)
        } else {
            std::fs::read(&path).map(|bytes| corpus::content_hash(&bytes) == doc.hash)
        }.map_err(|_| "That document could not be read.".to_string())?;
        if !current {
            return Err("That document changed after it was searched. Search again to see it as it is now.".into());
        }
        Ok(path)
    }
}

fn projection_updates(old: &Corpus, new: &Corpus) -> Vec<MediaUpdate> {
    let mut updates = Vec::new();
    for doc in &new.docs {
        let changed = old.position(&doc.rel_path).is_none_or(|i| old.docs[i].hash != doc.hash);
        if changed {
            updates.push(MediaUpdate { path: doc.rel_path.clone(), doc: Ok(Some(doc.clone())) });
        }
    }
    for doc in &old.docs {
        if new.position(&doc.rel_path).is_none() {
            updates.push(MediaUpdate { path: doc.rel_path.clone(), doc: Ok(None) });
        }
    }
    updates
}

type QueryStages = Vec<(&'static str, f64)>;
thread_local! {
    static QUERY_STAGES: std::cell::RefCell<Option<QueryStages>> = const { std::cell::RefCell::new(None) };
}

/// Capture the stage durations for the synchronous app request on this thread.
pub fn capture_query_stages<T>(run: impl FnOnce() -> T) -> (T, QueryStages) {
    struct Restore(Option<QueryStages>);
    impl Drop for Restore {
        fn drop(&mut self) {
            let _removed = QUERY_STAGES.replace(self.0.take());
        }
    }

    let _restore = Restore(QUERY_STAGES.replace(Some(Vec::new())));
    let result = run();
    (result, QUERY_STAGES.take().unwrap_or_default())
}

/// Record numbers only, with no query, result or source details.
fn trace_query_stage(stage: &'static str, started: Instant) {
    static STDERR: OnceLock<bool> = OnceLock::new();
    let elapsed = started.elapsed().as_secs_f64() * 1_000.0;
    QUERY_STAGES.with_borrow_mut(|current| {
        if let Some(stages) = current { stages.push((stage, elapsed)); }
    });
    if *STDERR.get_or_init(|| std::env::var_os("RICHOS_SEARCH_TIMINGS").is_some()) {
        eprintln!("[richfinder timing] {stage}={elapsed:.1}ms");
    }
}

fn finish(mut response: SearchResponse, started: Instant) -> SearchResponse {
    trace_query_stage("total", started);
    response.elapsed_ms = started.elapsed().as_secs_f64() * 1000.0;
    response
}

fn open_index(dir: &Path, dimension: usize, identity: &str) -> Result<(VectorIndex, Manifest), String> {
    match Manifest::load(dir, identity) {
        Ok(Some(m)) => Ok((VectorIndex::open(dir, dimension)?, m)),
        Ok(None) => {
            // No manifest: whatever points a shard holds cannot be accounted for. Start clean.
            if let Err(error) = std::fs::remove_dir_all(dir.join("shard")) {
                if error.kind() != std::io::ErrorKind::NotFound {
                    eprintln!("search index: an unaccounted shard could not be removed: {error}");
                }
            }
            Ok((VectorIndex::open(dir, dimension)?, Manifest::new(identity)))
        }
        Err(_) => {
            // A damaged or foreign manifest: the index is derived data, so rebuild it.
            if let Err(error) = std::fs::remove_dir_all(dir) {
                if error.kind() != std::io::ErrorKind::NotFound {
                    eprintln!("search index: a damaged index could not be removed: {error}");
                }
            }
            Ok((VectorIndex::open(dir, dimension)?, Manifest::new(identity)))
        }
    }
}

/// What is embedded for a passage: the file's title and the heading it sits under give a short
/// passage its subject.
pub fn embedding_text(title: &str, heading: &str, passage: &str) -> String {
    match (title.is_empty(), heading.is_empty() || heading == title) {
        (false, false) => format!("{title}. {heading}.\n{passage}"),
        (false, true) => format!("{title}.\n{passage}"),
        _ => passage.to_string(),
    }
}

fn restrict_status(status: &mut Status, snapshot: &SearchableCorpus, meaning: Option<&Meaning>, scope: &corpus::FolderScope) -> Vec<u64> {
    let corpus = &snapshot.corpus;
    let mut versions = HashMap::new();
    let mut passages = 0;
    for doc in snapshot.docs().iter() {
        if corpus.in_scope(&doc.rel_path, scope) {
            versions.insert(doc.rel_path.as_str(), doc.hash.as_str());
            passages += doc.passages.len();
        }
    }
    let files = versions.len();
    let skipped = corpus.skipped.iter().chain(&snapshot.skipped_media).filter(|s| corpus.in_scope(&s.rel_path, scope)).count();
    status.folder = if scope.is_empty() {
        FolderStatus::None
    } else {
        FolderStatus::Ready { files, passages, skipped, links_skipped: 0 }
    };
    status.unavailable_folders = corpus.unavailable.iter().filter(|s| scope.contains_path(Path::new(&s.rel_path))).count();
    status.link_count_unknown = true;
    let mut allowed = Vec::new();
    let files_done = meaning.map_or(0, |m| {
        let points = m.points.read().unwrap();
        let mut seen = HashSet::new();
        for (&point, (doc, _)) in points.iter() {
            if versions.get(doc.rel_path.as_str()) == Some(&doc.hash.as_str()) {
                seen.insert(doc.id.as_str());
                allowed.push(point);
            }
        }
        seen.len()
    });
    let passages_done = allowed.len();
    match status.meaning {
        MeaningStatus::Ready { .. } => status.meaning = MeaningStatus::Ready { files: files_done, passages: passages_done },
        MeaningStatus::Indexing { .. } => status.meaning = MeaningStatus::Indexing { files_done, passages_done, files_total: files, passages_total: passages },
        _ => {}
    }
    allowed
}

fn semantic_hits(meaning: &Meaning, docs: Documents<'_>, query: &str, tuning: &Tuning, allowed: Option<&[u64]>) -> Result<(Vec<SemanticHit>, Vec<f32>), String> {
    if allowed.is_some_and(<[u64]>::is_empty) {
        return Ok((Vec::new(), Vec::new()));
    }
    let phase = Instant::now();
    let embedded = meaning.embedder.embed_query(&[query.trim()]);
    trace_query_stage("embedding", phase);
    let mut vector = embedded?.pop().ok_or("no query vector")?;
    let phase = Instant::now();
    let nearest = meaning.index.nearest_in(vector.clone(), tuning.semantic_passages, allowed)?;
    trace_query_stage("nearest", phase);
    #[cfg(target_os = "macos")]
    if meaning.index.has_resident_vector_pages() {
        trace_query_stage("nearest_resident_vectors", phase);
    }
    crate::embed::normalize(&mut vector);
    let points = meaning.points.read().unwrap();
    let mut out: Vec<SemanticHit> = Vec::new();
    for (id, score) in nearest {
        if score <= tuning.min_score {
            continue;
        }
        // A point not in the map belongs to a file that is not complete; it is never returned.
        let Some((indexed, passage)) = points.get(&id) else { continue };
        let Some(doc) = docs.position(&indexed.rel_path) else { continue };
        if docs[doc].hash != indexed.hash {
            continue;
        }
        if out.iter().any(|h| h.doc == doc) {
            continue;
        }
        out.push(SemanticHit { doc, passage: *passage });
        if out.len() >= tuning.semantic_sources {
            break;
        }
    }
    Ok((out, vector))
}

fn passage_scores(meaning: &Meaning, doc: &corpus::Document, query: &[f32]) -> Option<Vec<f32>> {
    if doc.passages.len() < 2 {
        return None;
    }
    let ids: Vec<_> = (0..doc.passages.len()).map(|i| point_id(&doc.id, &doc.hash, i)).collect();
    if !meaning.points.read().unwrap().contains_key(&ids[0]) {
        return None;
    }
    let mut by_id = HashMap::with_capacity(ids.len());
    // Bound the number of vectors held by Qdrant's response, even for very long files.
    for batch in ids.chunks(256) {
        by_id.extend(meaning.index.score_passages(batch, query).ok()?);
    }
    ids.iter().map(|id| by_id.get(id).copied()).collect()
}

/// Load the shortlist's vectors together, retaining the same exact per-passage
/// cosine scores. Each Edge read still has a bounded response and gives a
/// superseded query a chance to stop before asking for the next batch.
fn shortlist_passage_scores(
    rows: &[Ranked], docs: Documents<'_>, meaning: &Meaning, query: &[f32], obsolete: &dyn Fn() -> bool,
) -> Option<HashMap<usize, Vec<f32>>> {
    let mut ids = Vec::new();
    let mut documents = Vec::new();
    {
        let complete = meaning.points.read().unwrap();
        for row in rows.iter().filter(|row| row.semantic_passage.is_some()) {
            if obsolete() { return None; }
            let doc = &docs[row.doc];
            if doc.passages.len() < 2 { continue; }
            let first = point_id(&doc.id, &doc.hash, 0);
            if !complete.contains_key(&first) { continue; }
            let start = ids.len();
            ids.push(first);
            ids.extend((1..doc.passages.len()).map(|i| point_id(&doc.id, &doc.hash, i)));
            documents.push((row.doc, start..ids.len()));
        }
    }
    let mut by_id = HashMap::with_capacity(ids.len());
    for batch in ids.chunks(256) {
        if obsolete() { return None; }
        by_id.extend(meaning.index.score_passages(batch, query).ok()?);
    }
    Some(documents.into_iter().filter_map(|(doc, positions)| {
        let scores = ids[positions].iter().map(|id| by_id.get(id).copied()).collect::<Option<Vec<_>>>()?;
        Some((doc, scores))
    }).collect())
}

/// Is the file still the one that was read: inside the folder, a regular file, same content?
fn still_current(corpus: &Corpus, doc: &corpus::Document) -> bool {
    let Ok(path) = corpus.resolve_key(&doc.rel_path) else { return false };
    same_file_version(&path, doc)
}

fn same_file_version(path: &Path, doc: &corpus::Document) -> bool {
    if let Some(version) = &doc.metadata_version {
        return std::fs::metadata(path).is_ok_and(|meta| FileVersion::of(&meta) == *version);
    }
    match std::fs::metadata(path) {
        Ok(meta) if meta.len() == doc.size => {}
        _ => return false,
    }
    std::fs::read(path).map(|bytes| corpus::content_hash(&bytes) == doc.hash).unwrap_or(false)
}

/// The heading a result shows with its passage: the nearest heading, and, when an outer heading
/// it sits under holds a quoted span or a word of the query, the path from the outermost such
/// heading down to it ("Refunds within 30 days › Final decision"). Ranking matches the whole
/// heading path ([`rank::best_passage`]), so the words that chose the passage are in what the
/// palette and Rich are given (rv-20261014T110606Z-1e6b535c-f031 #2: only "Final decision" was
/// shown, and the quoted "30 days" was nowhere in the result).
fn shown_heading(doc: &corpus::Document, p: usize, parsed: &ParsedQuery) -> String {
    let passage = &doc.passages[p];
    let Some(folded) = doc.folded_passages.get(p) else { return passage.heading.clone() };
    let outer = passage.headings.len().saturating_sub(1);
    let matches = |f: &String| parsed.spans.iter().any(|s| crate::text::has_span(f, s)) || parsed.words.iter().any(|w| crate::text::has_word(f, w));
    match folded.iter().take(outer).position(matches) {
        Some(first) => passage.headings[first..].join(" › "),
        None => passage.heading.clone(),
    }
}

/// The bytes shown for passage `p`: the passage, or, when a quote of the query runs from it into
/// the next passage ([`rank::crosses_into_next`]), the text around that cut, from a word start at
/// most half of [`MAX_PASSAGE_CHARS`] before it, so the whole quote is delivered
/// (rv-20261014T132419Z-a81de6d6-6891 #3).
fn evidence(doc: &corpus::Document, p: usize, parsed: &ParsedQuery) -> (usize, usize) {
    let passage = &doc.passages[p];
    let Some(next) = doc.passages.get(p + 1).filter(|_| rank::crosses_into_next(doc, parsed, p)) else {
        return (passage.start, passage.end);
    };
    let tail = doc.text[passage.start..passage.end].char_indices().rev().nth(MAX_PASSAGE_CHARS / 2 - 1).map_or(passage.start, |(i, _)| passage.start + i);
    let start = if tail > passage.start {
        doc.text[tail..passage.end].char_indices().find(|(_, c)| c.is_whitespace()).map_or(tail, |(i, c)| tail + i + c.len_utf8())
    } else {
        tail
    };
    let end = doc.text[start..next.end].char_indices().nth(MAX_PASSAGE_CHARS).map_or(next.end, |(i, _)| start + i);
    (start, end)
}

fn selected_passage(doc: &corpus::Document, row: &Ranked, parsed: &ParsedQuery, meaning: Option<(&Meaning, &[f32])>) -> rank::PassageChoice {
    // A word-only result shows its word evidence. Quoted spans have their own rule.
    let scores = if row.semantic_passage.is_some() && parsed.spans.is_empty() {
        meaning.and_then(|(meaning, vector)| passage_scores(meaning, doc, vector))
    } else {
        None
    };
    rank::passage_choices(doc, parsed, row.semantic_passage, scores.as_deref())
}

fn rerank_sources(
    rows: &mut [Ranked], docs: Documents<'_>, parsed: &ParsedQuery, query: &str,
    meaning: (&Meaning, &[f32]), reranker: &Reranker, obsolete: &dyn Fn() -> bool,
) -> HashMap<usize, usize> {
    const SHORTLIST: usize = 16;
    let count = rows.len().min(SHORTLIST);
    let mut passages = HashMap::with_capacity(count);
    let mut candidates = Vec::with_capacity(count);
    let phase = Instant::now();
    let scores = if parsed.spans.is_empty() {
        shortlist_passage_scores(&rows[..count], docs, meaning.0, meaning.1, obsolete)
    } else {
        Some(HashMap::new())
    };
    for row in &rows[..count] {
        if obsolete() { return passages; }
        let doc = &docs[row.doc];
        let passage = match &scores {
            Some(scores) => rank::passage_choices(doc, parsed, row.semantic_passage, scores.get(&row.doc).map(Vec::as_slice)),
            None => selected_passage(doc, row, parsed, Some(meaning)),
        };
        passages.insert(row.doc, passage.evidence);
        let text = doc.passages.get(passage.ranking).map_or("", |p| p.text(&doc.text));
        candidates.push(format!("{}\n{}", doc.title, bounded_passage(text)));
    }
    trace_query_stage("passage_selection", phase);
    let phase = Instant::now();
    let scored = reranker(query, &candidates, obsolete);
    trace_query_stage("reranker", phase);
    if let Some(scores) = scored.filter(|scores| {
        scores.len() == count && scores.iter().all(|score| score.is_finite())
    }) {
        let mut scored: Vec<_> = scores.into_iter().zip(rows[..count].iter().cloned()).collect();
        scored.sort_by(|a, b| b.0.total_cmp(&a.0));
        for (row, (_, ranked)) in rows.iter_mut().zip(scored) {
            *row = ranked;
        }
    }
    passages
}

fn bounded_passage(text: &str) -> String {
    if text.chars().count() > MAX_PASSAGE_CHARS {
        text.chars().take(MAX_PASSAGE_CHARS).collect::<String>() + "…"
    } else {
        text.to_string()
    }
}

fn hit(doc: &corpus::Document, row: &Ranked, parsed: &ParsedQuery, p: usize) -> DocHit {
    let (heading, text, line) = match doc.passages.get(p) {
        Some(passage) => {
            let (start, end) = evidence(doc, p, parsed);
            let line = if start == passage.start { passage.line } else { 1 + doc.text[..start].matches('\n').count() as u32 };
            (shown_heading(doc, p, parsed), bounded_passage(&doc.text[start..end]), line)
        }
        None => (String::new(), String::new(), 1),
    };
    DocHit {
        source_id: doc.id.clone(),
        revision: doc.hash.clone(),
        title: doc.title.clone(),
        rel_path: doc.rel_path.clone(),
        modified_ms: doc.modified_ms,
        why: row.why,
        exact: parsed
            .spans
            .iter()
            .filter(|s| crate::text::has_span(&doc.folded_title, s) || crate::text::has_span(&doc.folded_text, s))
            .cloned()
            .collect(),
        passage: PassageView { heading, text, line },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::embed::ConceptEmbedder;

    #[cfg(target_os = "macos")]
    #[test]
    fn resident_vectors_resume_after_a_rich_turn() {
        let root = std::env::temp_dir().join(format!("richos-residency-turn-{}", std::process::id()));
        let busy = Arc::new(AtomicBool::new(true));
        let turn = busy.clone();
        let service = SearchService::start(Config {
            root: None,
            cache: Err("fixture opens its own index".into()),
            make_embedder: Box::new(|| Ok(Box::new(ConceptEmbedder::stand_in()))),
            busy: Some(Arc::new(move || turn.load(Ordering::Acquire))),
            tuning: Tuning::default(),
        });
        service.wait_idle();

        let index = VectorIndex::open(&root, 4).unwrap();
        let storage = root.join("shard/segments/immutable-fixture/vector_storage");
        std::fs::create_dir_all(&storage).unwrap();
        std::fs::write(storage.join("matrix.dat"), [0u8; 8192]).unwrap();
        let meaning = Arc::new(Meaning {
            embedder: Box::new(ConceptEmbedder::stand_in()),
            index,
            points: RwLock::new(HashMap::new()),
        });
        let mut writer = IndexWriter {
            meaning, manifest: Manifest::new("fixture"), dir: root.clone(),
            next_residency_attempt: Some(Instant::now()),
        };
        assert!(service.maintain_resident_vectors(&mut writer));
        assert!(!writer.meaning.index.has_resident_vector_pages());
        busy.store(false, Ordering::Release);
        assert!(service.maintain_resident_vectors(&mut writer));
        assert!(writer.meaning.index.has_resident_vector_pages());
        service.shutdown();
        drop(writer);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn media_batches_publish_only_changed_entries_and_keep_base_postings() {
        let base = std::env::temp_dir().join(format!("richos-search-media-batches-{}", std::process::id()));
        std::fs::create_dir_all(&base).unwrap();
        for i in 0..64 {
            std::fs::write(base.join(format!("text-{i:02}.md")), "# Ledger inv-2049\nA fixture entry.").unwrap();
        }
        let paths: Vec<_> = (0..40).map(|i| format!("media-{i:02}.png")).collect();
        for path in &paths {
            std::fs::write(base.join(path), "fixture").unwrap();
        }
        let service = SearchService::start(Config {
            root: Some(base.clone()),
            cache: Err("fixture has no meaning index".into()),
            make_embedder: Box::new(|| Ok(Box::new(ConceptEmbedder::stand_in()))),
            busy: None,
            tuning: Tuning::default(),
        });
        service.wait_idle();
        let query = |service: &SearchService, query: &str, strict| {
            service.search(&SearchRequest { query: query.into(), super_finder: false, strict, offset: 0, limit: 10 })
        };
        let paths_of = |response: SearchResponse| response.hits.into_iter().map(|hit| hit.rel_path).collect::<Vec<_>>();
        let words = "ledger inv-2049";
        let initial_order = paths_of(query(&service, words, false));
        assert_eq!(initial_order.len(), 10);
        let initial = service.corpus_snapshot().unwrap();
        let reader = service.clone();
        let original = initial.clone();
        let metadata = MetadataSource {
            extensions: &["png"],
            watch: Arc::new(|| mpsc::channel().1),
            read: Arc::new(move |path, _, _| {
                match path.file_stem().unwrap().to_str().unwrap() {
                    "media-00" => Ok(Some("First portable note".into())),
                    "media-16" => Ok(Some("Second portable note".into())),
                    "media-24" => Err("fixture reader failed".into()),
                    "media-08" | "media-32" => {
                        {
                            let state = reader.0.corpus.read().unwrap();
                            let state = state.as_ref().unwrap();
                            assert!(state.snapshot.get().is_none(), "publication leaves the snapshot to the reader");
                            assert_eq!(Arc::strong_count(&original.corpus.docs[0]), 1);
                            assert!(Arc::ptr_eq(&state.lexical, &original.lexical));
                        }
                        assert_eq!(paths_of(query(&reader, "\"First portable note\"", true)), ["media-00.png"]);
                        if path.ends_with("media-32.png") {
                            assert_eq!(paths_of(query(&reader, "second portable", false)), ["media-16.png", "media-00.png"]);
                            assert!(matches!(reader.status().folder, FolderStatus::Ready { files: 66, skipped: 1, .. }));
                        }
                        assert_eq!(paths_of(query(&reader, words, false)), initial_order);
                        Ok(None)
                    }
                    "media-15" => {
                        assert!(reader.0.corpus.read().unwrap().as_ref().unwrap().snapshot.get().is_some());
                        Ok(None)
                    }
                    _ => Ok(None),
                }
            }),
        };
        let generation = service.status().generation;
        assert_eq!(service.read_media(&initial.corpus, &paths, &metadata).len(), 40);
        assert_eq!(service.status().generation - generation, 3, "the two empty batches do not publish");
        let final_snapshot = service.corpus_snapshot().unwrap();
        assert!(Arc::ptr_eq(&initial.corpus, &final_snapshot.corpus));
        assert!(initial.docs().position("media-00.png").is_none());
        assert_eq!(final_snapshot.docs().position("media-00.png"), Some(64));

        std::fs::remove_file(base.join("media-00.png")).unwrap();
        service.read_media(&initial.corpus, &["media-00.png".into()], &metadata);
        assert!(query(&service, "\"First portable note\"", true).hits.is_empty());
        assert_eq!(final_snapshot.docs().position("media-00.png"), Some(64));
        assert!(matches!(service.status().folder, FolderStatus::Ready { files: 65, skipped: 1, .. }));
        service.shutdown();
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn cached_rows_are_only_reused_with_the_snapshot_that_ranked_them() {
        let base = std::env::temp_dir().join(format!("richos-search-snapshot-cache-{}", std::process::id()));
        let root = base.join("documents");
        std::fs::create_dir_all(&root).unwrap();
        let original = root.join("original.md");
        std::fs::write(&original, "unique fixture phrase").unwrap();
        let service = SearchService::start(Config {
            root: Some(root.clone()),
            cache: Ok(base.join("index")),
            make_embedder: Box::new(|| Ok(Box::new(ConceptEmbedder::stand_in()))),
            busy: None,
            tuning: Tuning::default(),
        });
        service.wait_idle();
        let request = SearchRequest { query: "fixture phrase".into(), super_finder: false, strict: false, offset: 0, limit: 1 };
        let initial = service.search(&request);
        assert_eq!(initial.hits[0].rel_path, "original.md");

        std::fs::rename(original, root.join("replacement.md")).unwrap();
        std::fs::write(root.join("alphabetically-first.md"), "unrelated content").unwrap();
        let corpus = Arc::new(corpus::load(&root).unwrap());
        let lexical = rank::LexicalIndex::build(&corpus, || false).unwrap();
        // Reproduce the instant after publication and before its generation bump.
        *service.0.corpus.write().unwrap() = Some(CorpusState::new(corpus, lexical));
        let replacement = service.search(&request);
        assert_eq!(replacement.status.generation, initial.status.generation);
        assert_eq!(replacement.hits[0].rel_path, "replacement.md");

        service.shutdown();
        std::fs::remove_dir_all(base).unwrap();
    }
}
