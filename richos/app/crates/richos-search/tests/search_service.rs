//! The search service end to end over the synthetic stand-in folder (`tests/fixtures/standin`),
//! with the stand-in embedder so no model is needed: the four checkbox combinations, the
//! truthful fallback, current-source checks, restart reconciliation and Open original.
use richos_search::corpus::{FolderScope, MetadataSource};
use richos_search::embed::{ConceptEmbedder, Embedder};
use richos_search::rank::Why;
use richos_search::manifest::{point_id, Manifest, SourceEntry, SourceState};
use richos_search::service::{index_dir, Config, Empty, FolderSetConfig, MeaningStatus, SearchRequest, SearchService, Tuning};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;

fn fixture_copy(name: &str) -> (PathBuf, PathBuf) {
    let base = std::env::temp_dir().join(format!("richos-search-service-{name}-{}", std::process::id()));
    if let Err(error) = std::fs::remove_dir_all(&base) {
        if error.kind() != std::io::ErrorKind::NotFound {
            eprintln!("fixture cleanup: {error}");
        }
    }
    let folder = base.join("folder");
    copy_dir(&Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/standin"), &folder);
    let cache = base.join("cache");
    (folder, cache)
}

fn copy_dir(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).unwrap();
    for entry in std::fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_dir(&entry.path(), &target);
        } else {
            std::fs::copy(entry.path(), &target).unwrap();
        }
    }
}

/// The stand-in embedder, counting every call so a test can prove a mode never embedded.
struct Counting(Arc<AtomicUsize>, ConceptEmbedder);
impl Embedder for Counting {
    fn identity(&self) -> String {
        self.1.identity()
    }
    fn dimension(&self) -> usize {
        self.1.dimension()
    }
    fn embed(&self, texts: &[&str]) -> Result<Vec<Vec<f32>>, String> {
        self.0.fetch_add(1, Ordering::SeqCst);
        self.1.embed(texts)
    }
}

fn start(folder: &Path, cache: &Path, calls: Arc<AtomicUsize>) -> SearchService {
    let service = SearchService::start(Config {
        root: Some(folder.to_path_buf()),
        cache: Ok(cache.to_path_buf()),
        make_embedder: Box::new(move || Ok(Box::new(Counting(calls.clone(), ConceptEmbedder::stand_in())) as Box<dyn Embedder>)),
        busy: None,
        tuning: Tuning::default(),
    });
    service.wait_idle();
    service
}

fn ask(service: &SearchService, query: &str, super_finder: bool, strict: bool) -> richos_search::SearchResponse {
    service.search(&SearchRequest { query: query.into(), super_finder, strict, offset: 0, limit: 12 })
}

fn files(r: &richos_search::SearchResponse) -> Vec<String> {
    r.hits.iter().map(|h| h.rel_path.clone()).collect()
}

#[test]
fn latest_topic_follows_current_revision_links_within_the_search_scope() {
    let (folder, cache) = fixture_copy("revision-chain");
    let folder = folder.canonicalize().unwrap();
    for (path, content) in [
        ("original.md", "# Polaris expense approval guide\n\nHow to approve employee travel."),
        ("changes/second.md", "# New form fields\n\nUpdated version of [the prior guide](../original.md)."),
        ("changes/final.md", "# New reimbursement limits\n\nCopied forward from `second.md` with the limits changed."),
        ("changes/unrelated.md", "# Payroll\n\nSee `final.md` for expense approval."),
    ] {
        let path = folder.join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, content).unwrap();
    }
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    let query = "last polaris expense approval guide";
    let (result, stages) = richos_search::service::capture_query_stages(|| ask(&service, query, true, false));
    assert_eq!(result.hits[0].rel_path, "changes/final.md");
    assert_eq!(serde_json::to_value(result.hits[0].why).unwrap(), "newer revision");
    assert!(stages.iter().any(|(stage, _)| *stage == "revision_promoted"));
    assert_eq!(ask(&service, query, false, false).hits[0].rel_path, "original.md");
    assert_eq!(ask(&service, "Show me the latest Polaris expense approval guide", true, false).hits[0].rel_path, "changes/final.md");
    assert!(ask(&service, "polaris expense approval guide", true, false).hits.iter().all(|row| serde_json::to_value(row.why).unwrap() != "newer revision"));
    assert!(ask(&service, "last \"expense approval\"", true, true).hits.iter().all(|row| serde_json::to_value(row.why).unwrap() != "newer revision"));

    let scope = FolderScope::normalized(vec![folder.join("changes")]);
    let request = SearchRequest { query: query.into(), super_finder: true, strict: false, offset: 0, limit: 5 };
    let scoped = service.search_in_folders_while_current(&request, Some(&scope), &|| false).unwrap();
    assert!(scoped.hits.iter().all(|row| serde_json::to_value(row.why).unwrap() != "newer revision"));
    assert_eq!(serde_json::to_value(ask(&service, query, true, false).hits[0].why).unwrap(), "newer revision");
    std::fs::remove_file(folder.join("changes/second.md")).unwrap();
    assert!(ask(&service, query, true, false).hits.iter().all(|row| serde_json::to_value(row.why).unwrap() != "newer revision"));
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn latest_product_round_matches_titles_starting_with_an_article() {
    let (folder, cache) = fixture_copy("revision-product-title");
    let folder = folder.canonicalize().unwrap();
    for (path, content) in [
        ("round-64/README.md", "# Round 64: AcmePass master page\n\nMaster page."),
        ("round-64.1/README.md", "# Round 64.1: AcmePass master page back buttons\n\nBack buttons."),
        ("round-65/README.md", "# Round 65: the AcmePass page in the suite\n\nThe AcmePass page. AcmePass top for the AcmePass page."),
        ("round-65.1/README.md", "# Round 65.1: the AcmePass page in the suite, the copy changes\n\nThe AcmePass page. AcmePass copy for the AcmePass page, round 65.1."),
        ("round-70/README.md", "# Round 70: onboarding on a first install\n\nSuite onboarding."),
        ("round-117/README.md", "# Round 117: eight tools come with the suite\n\nAcmePass and AcmeDesk come with the suite at onboarding."),
        ("round-117.1/README.md", "# Round 117.1: a pointer shows what pointing does\n\nCopied forward from `../round-117/README.md`."),
        ("round-117.2/README.md", "# Round 117.2: AcmeDesk switches places\n\nCopied forward from `../round-117.1/README.md`."),
    ] {
        let path = folder.join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, content).unwrap();
    }
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    let result = ask(&service, "latest acmepass round", true, false);
    assert_eq!(result.hits[0].rel_path, "round-65.1/README.md");
    assert_eq!(ask(&service, "last suite onboarding round", true, false).hits[0].rel_path, "round-117.2/README.md");
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn latest_product_round_can_be_newer_than_an_explicitly_linked_pair() {
    let (folder, cache) = fixture_copy("revision-numbered-and-linked");
    let folder = folder.canonicalize().unwrap();
    for (path, content) in [
        ("round-24/README.md", "# Round 24: AcmeBrief navigation and icon\n\nAcmeBrief prompt popups."),
        ("round-25/README.md", "# Round 25: AcmeBrief, five animations\n\nAcmeBrief animations for five moments."),
        ("round-25.1/README.md", "# Round 25.1: the five AcmeBrief animations, improved\n\nSupersedes [the prior animations](../round-25/README.md)."),
        ("round-26/README.md", "# Round 26: AcmeBrief's five meeting workflows\n\nFive meeting workflows in AcmeBrief."),
    ] {
        let path = folder.join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, content).unwrap();
    }
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    assert_eq!(ask(&service, "latest acmebrief round", true, false).hits[0].rel_path, "round-26/README.md");
    assert_eq!(ask(&service, "latest acmebrief animations round", true, false).hits[0].rel_path, "round-25.1/README.md");
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn latest_revision_still_ranks_when_query_embedding_times_out() {
    let (folder, cache) = fixture_copy("latest-model-timeout");
    let folder = folder.canonicalize().unwrap();
    for (path, content) in [
        ("round-70/README.md", "# Round 70: onboarding on first install\n\nRichOS onboarding."),
        ("round-117/README.md", "# Round 117: tools come with Rich\n\nRichOS onboarding now includes eight tools."),
        ("round-117.1/README.md", "# Round 117.1: the pointer\n\nCopied forward from `../round-117/README.md`."),
        ("round-117.2/README.md", "# Round 117.2: new words for the tools\n\nCopied forward from `../round-117.1/README.md`."),
    ] {
        let path = folder.join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, content).unwrap();
    }
    struct QueryTimeout(ConceptEmbedder);
    impl Embedder for QueryTimeout {
        fn identity(&self) -> String { self.0.identity() }
        fn dimension(&self) -> usize { self.0.dimension() }
        fn embed(&self, texts: &[&str]) -> Result<Vec<Vec<f32>>, String> { self.0.embed(texts) }
        fn embed_query(&self, _: &[&str]) -> Result<Vec<Vec<f32>>, String> { Err("temporary query timeout".into()) }
    }
    let service = SearchService::start(Config {
        root: Some(folder.clone()),
        cache: Ok(cache),
        make_embedder: Box::new(|| Ok(Box::new(QueryTimeout(ConceptEmbedder::stand_in())))),
        busy: None,
        tuning: Tuning::default(),
    });
    service.wait_idle();
    assert!(matches!(service.status().meaning, MeaningStatus::Ready { .. }));
    for query in ["last richos onboarding round", "last onboarding round"] {
        let result = ask(&service, query, true, false);
        assert!(!result.effective.super_finder);
        assert_eq!(result.hits[0].rel_path, "round-117.2/README.md", "{query}");
        assert_eq!(result.hits[0].why, Why::Revision, "{query}");
        assert_eq!(ask(&service, query, false, false).hits[0].rel_path, "round-70/README.md");
    }
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn numbered_editions_and_document_links_respect_the_requested_topic() {
    let (folder, cache) = fixture_copy("edition-topic");
    let folder = folder.canonicalize().unwrap();
    for number in 7..12 {
        let path = folder.join(format!("safety-drill-aurora-round-{number}.md"));
        std::fs::write(path, format!("# Aurora safety drill round {number}\n\nSafety drill debrief and action items.")).unwrap();
    }
    for (name, text) in [
        ("round-12.2-aurora-drill.md", "# Round 12.2: Aurora drill\n\nSafety drill debrief and action items."),
        ("safety-drill-borealis-round-73.md", "# Borealis safety drill round 73\n\nShares a checklist with the Aurora safety drill."),
        ("safety-drill-borealis-round-74.md", "# Borealis safety drill round 74\n\nShares a checklist with the Aurora safety drill."),
        ("alder-expenses-9.md", "# Alder expense rules 9\n\nHow to claim expenses."),
        ("alder-expenses-10.md", "# Alder expense rules 10\n\nHow to claim expenses."),
        ("round-100/README.md", "# Round 100: setup for the whole suite\n\nThe setup lists Aurora and the safety drill in the menu."),
        ("round-101/README.md", "# Round 101: setup refinements\n\nCopied forward from `../round-100/README.md`."),
        ("round-102/README.md", "# Round 102: Cedar expense rules\n\nHow to claim expenses."),
        ("round-103/README.md", "# Round 103: Cedar expense rules\n\nHow to claim expenses."),
        ("round-104/README.md", "# Round 104: an unrelated project and Cedar\n\nCross-project handoff."),
        ("expense guide.md", "# Polaris expense approval guide\n\nHow to approve employee travel."),
        ("travel.md", "# New travel handbook\n\nSupersedes the old rule. For approvals see [expense guide](expense%20guide.md)."),
        ("draft.md", "# Draft forms\n\nRevision of [expense guide](expense%20guide.md)."),
        ("approved.md", "# Approved forms\n\nRevision of [expense guide](expense%20guide.md)."),
        ("current.md", "# Approved reimbursement changes\n\nSupersedes the [approved forms](approved.md)."),
    ] {
        let path = folder.join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }
    for (name, seconds) in [("draft.md", 4), ("approved.md", 2), ("current.md", 5), ("travel.md", 6)] {
        std::fs::File::open(folder.join(name)).unwrap().set_times(std::fs::FileTimes::new()
            .set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_700_000_000 + seconds))).unwrap();
    }
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    let newest = ask(&service, "last aurora safety drill round", true, false);
    assert_eq!(newest.hits[0].rel_path, "round-12.2-aurora-drill.md");
    assert_eq!(newest.hits[0].why, Why::Revision);
    let bare = ask(&service, "newest Alder expense rules", true, false);
    assert_eq!(bare.hits[0].rel_path, "alder-expenses-10.md");
    assert_eq!(bare.hits[0].why, Why::Revision);
    let directory_round = ask(&service, "latest Cedar round", true, false);
    assert_eq!(directory_round.hits[0].rel_path, "round-103/README.md");
    assert_eq!(directory_round.hits[0].why, Why::Revision);
    for query in ["Show me the latest Polaris expense approval guide", "What’s the latest Polaris expense approval guide?", "Latest version of the Polaris expense approval guide"] {
        let linked = ask(&service, query, true, false);
        assert_eq!(linked.hits[0].rel_path, "current.md");
        assert_eq!(linked.hits[0].why, Why::Revision);
    }
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn selected_folders_share_results_and_reindex_keeps_unchanged_embeddings() {
    let (first, cache) = fixture_copy("scope-service");
    let first = first.canonicalize().unwrap();
    let second = first.with_file_name("second");
    let missing = first.with_file_name("disconnected");
    std::fs::create_dir_all(&second).unwrap();
    std::fs::write(first.join("notes.md"), "# First\n\nRavenseal clue in the first folder.").unwrap();
    std::fs::write(second.join("notes.md"), "# Second\n\nRavenseal clue in the second folder.").unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let counted = calls.clone();
    let service = SearchService::start_with_folders(Config {
        root: None,
        cache: Ok(cache),
        make_embedder: Box::new(move || Ok(Box::new(Counting(counted.clone(), ConceptEmbedder::stand_in())))),
        busy: None,
        tuning: Tuning::default(),
    }, FolderSetConfig { selected: vec![first.clone(), second.clone(), missing], excluded: Vec::new(), automatic: false },
       None, None, Box::new(|| true), || {});
    service.wait_idle();
    let response = ask(&service, "ravenseal", false, false);
    assert_eq!(response.status.unavailable_folders, 1);
    assert_eq!(response.hits.len(), 2);
    let mut originals: Vec<_> = response.hits.iter().map(|hit| service.resolve_for_open(&hit.source_id).unwrap()).collect();
    originals.sort_unstable();
    assert_eq!(originals, [first.join("notes.md"), second.join("notes.md")]);
    assert!(response.hits.iter().any(|hit| hit.rel_path == "second/notes.md"));

    let request = SearchRequest { query: "\"ravenseal\"".into(), super_finder: true, strict: true, offset: 0, limit: 12 };
    assert_eq!(service.search(&request).hits.len(), 2);
    let (limit, unavailable) = FolderScope::resolve(std::slice::from_ref(&second));
    assert!(unavailable.is_empty());
    let narrowed = service.search_in_folders_while_current(&request, Some(&limit), &|| false).unwrap();
    assert!(narrowed.effective.super_finder);
    assert_eq!(files(&narrowed), ["second/notes.md"]);
    assert_eq!(narrowed.total, 1);
    assert!(narrowed.status.link_count_unknown);
    assert!(matches!(narrowed.status.meaning, MeaningStatus::Ready { files: 1, .. }));
    let no_grant = service.search_in_folders_while_current(&request, Some(&FolderScope::default()), &|| false).unwrap();
    assert_eq!(no_grant.empty, Some(Empty::NoFolder));
    assert!(no_grant.hits.is_empty());
    assert_eq!(service.search(&request).hits.len(), 2);

    let before = calls.load(Ordering::SeqCst);
    assert!(before > 0, "the first scan embedded the files");
    service.reindex();
    service.wait_idle();
    assert!(matches!(service.status().meaning, MeaningStatus::Ready { .. }));
    assert_eq!(calls.load(Ordering::SeqCst), before, "unchanged files must not be re-embedded");
    service.shutdown();
    std::fs::remove_dir_all(first.parent().unwrap()).unwrap();
}

#[test]
fn portable_media_does_not_delay_markdown_and_catalog_changes_touch_only_the_named_file() {
    use richos_search::embed::BulkIndexer;
    use std::sync::{mpsc, Mutex};
    use std::time::{Duration, Instant};
    struct ScopedMediaEmbedder {
        model: ConceptEmbedder,
        indexed: Arc<Mutex<Vec<String>>>,
    }
    impl Embedder for ScopedMediaEmbedder {
        fn identity(&self) -> String { self.model.identity() }
        fn dimension(&self) -> usize { self.model.dimension() }
        fn embed(&self, texts: &[&str]) -> Result<Vec<Vec<f32>>, String> { self.model.embed(texts) }
        fn bulk_indexer(&self) -> Option<Box<BulkIndexer<'_>>> {
            Some(Box::new(move |text, _stop| {
                let vector = self.model.embed(&[text])?.pop().unwrap();
                self.indexed.lock().unwrap().push(text.to_string());
                Ok(vector)
            }))
        }
    }
    let (folder, cache) = fixture_copy("media-background");
    std::fs::write(folder.join("00-slow.png"), "fixture").unwrap();
    std::fs::write(folder.join("01-noted.png"), "fixture").unwrap();
    let target = folder.join("01-noted.png");
    let (entered, reading) = mpsc::channel();
    let (release, blocked) = mpsc::channel();
    let (changed, watch) = mpsc::channel();
    let watch = Mutex::new(Some(watch));
    let blocked = Mutex::new(Some(blocked));
    let reads = Arc::new(Mutex::new(Vec::new()));
    let calls = reads.clone();
    let note = Arc::new(Mutex::new("Initial fixture note".to_string()));
    let current = note.clone();
    let indexed = Arc::new(Mutex::new(Vec::new()));
    let indexing = indexed.clone();
    let metadata = MetadataSource {
        extensions: &["png"],
        watch: Arc::new(move || watch.lock().unwrap().take().unwrap()),
        read: Arc::new(move |path, _, _| {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            calls.lock().unwrap().push(name.clone());
            if name == "00-slow.png" {
                if let Some(block) = blocked.lock().unwrap().take() {
                    entered.send(()).unwrap();
                    block.recv().map_err(|_| "the fixture released its reader")?;
                }
                Ok(None)
            } else {
                Ok(Some(current.lock().unwrap().clone()))
            }
        }),
    };
    let service = SearchService::start_with_grant(Config {
        root: Some(folder.clone()),
        cache: Ok(cache),
        make_embedder: Box::new(move || Ok(Box::new(ScopedMediaEmbedder {
            model: ConceptEmbedder::stand_in(),
            indexed: indexing.clone(),
        }))),
        busy: None,
        tuning: Tuning::default(),
    }, Some(metadata), None, None, || {});
    // load-bound: hang guard only; the metadata reader announces entry and stays blocked until released.
    reading.recv_timeout(Duration::from_secs(10)).unwrap();
    let text = ask(&service, "refund", false, false);
    release.send(()).unwrap();
    assert!(!text.hits.is_empty(), "Markdown must be searchable while the portable reader is blocked");
    service.wait_idle();
    assert_eq!(files(&ask(&service, "\"Initial fixture note\"", false, true)), ["01-noted.png"]);
    assert!(indexed.lock().unwrap().iter().any(|text| text.contains("Initial fixture note")));
    *note.lock().unwrap() = "Replacement fixture note".into();
    changed.send(vec![target]).unwrap();
    let guard = Instant::now() + Duration::from_secs(10); // load-bound: hang guard for the change notification.
    loop {
        if files(&ask(&service, "\"Replacement fixture note\"", false, true)) == ["01-noted.png"]
            && indexed.lock().unwrap().iter().any(|text| text.contains("Replacement fixture note"))
        {
            break;
        }
        assert!(Instant::now() < guard, "catalog change was never applied"); // load-bound: wait for the actual replacement.
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(ask(&service, "\"Initial fixture note\"", false, true).hits.is_empty());
    assert_eq!(files(&ask(&service, "replacement", false, false)), ["01-noted.png"]);
    assert_eq!(files(&ask(&service, "refund", false, false)), files(&text));
    assert_eq!(*reads.lock().unwrap(), ["00-slow.png", "01-noted.png", "01-noted.png"]);
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn transient_model_failure_recovers_after_a_bounded_attempt() {
    use std::time::{Duration, Instant};

    struct FailOnce {
        fail_at_start: bool,
        failed: Arc<AtomicBool>,
        delegate: ConceptEmbedder,
    }
    impl Embedder for FailOnce {
        fn identity(&self) -> String { self.delegate.identity() }
        fn dimension(&self) -> usize { self.delegate.dimension() }
        fn embed(&self, texts: &[&str]) -> Result<Vec<Vec<f32>>, String> { self.delegate.embed(texts) }
        fn prepare(&self, _: &dyn Fn() -> bool) -> Result<(), String> {
            if self.fail_at_start && !self.failed.swap(true, Ordering::SeqCst) {
                return Err("temporary startup failure".into());
            }
            Ok(())
        }
        fn embed_for_index(&self, texts: &[&str], _: &dyn Fn() -> bool) -> Result<Vec<Vec<f32>>, String> {
            if !self.fail_at_start && !self.failed.swap(true, Ordering::SeqCst) {
                return Err("temporary indexing failure".into());
            }
            self.embed(texts)
        }
    }

    for (fixture, fail_at_start) in [("retry-startup", true), ("retry-passage", false)] {
        let (folder, cache) = fixture_copy(fixture);
        let failed = Arc::new(AtomicBool::new(false));
        let witness = failed.clone();
        let service = SearchService::start(Config {
            root: Some(folder.clone()),
            cache: Ok(cache),
            make_embedder: Box::new(move || Ok(Box::new(FailOnce {
                fail_at_start, failed: failed.clone(), delegate: ConceptEmbedder::stand_in(),
            }))),
            busy: None,
            tuning: Tuning::default(),
        });
        service.wait_idle();
        assert!(witness.load(Ordering::SeqCst));
        assert!(!ask(&service, "refund", false, false).hits.is_empty());
        let guard = Instant::now() + Duration::from_secs(30); // load-bound: hang guard for a delayed model retry.
        loop {
            if matches!(service.status().meaning, MeaningStatus::Ready { .. }) {
                break;
            }
            assert!(Instant::now() < guard, "meaning search did not recover"); // load-bound: wait for the recovered index.
            std::thread::sleep(Duration::from_millis(20));
        }
        let meaning = ask(&service, "refund", true, false);
        assert!(meaning.effective.super_finder && !meaning.hits.is_empty());
        service.shutdown();
        std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
    }
}

#[test]
fn hybrid_word_only_results_show_the_matching_words() {
    struct Scores;
    impl Embedder for Scores {
        fn identity(&self) -> String { "word-evidence-test".into() }
        fn dimension(&self) -> usize { 2 }
        fn embed(&self, texts: &[&str]) -> Result<Vec<Vec<f32>>, String> {
            Ok(texts.iter().map(|text| {
                if *text == "Northwind 4471" || text.contains("Separate semantic result") {
                    vec![1.0, 0.0]
                } else if text.contains("Routine planning") {
                    vec![0.8, 0.6]
                } else {
                    vec![0.0, 1.0]
                }
            }).collect())
        }
    }
    let (folder, cache) = fixture_copy("word-evidence");
    std::fs::write(folder.join("invoice.md"), "# Invoices\n\nRoutine planning.\n\n## Payments\n\nPaid invoice 4471 to Northwind.").unwrap();
    std::fs::write(folder.join("semantic.md"), "Separate semantic result").unwrap();
    let service = SearchService::start(Config {
        root: Some(folder.clone()),
        cache: Ok(cache),
        make_embedder: Box::new(|| Ok(Box::new(Scores))),
        busy: None,
        tuning: Tuning { semantic_passages: 1, ..Tuning::default() },
    });
    service.wait_idle();
    let result = ask(&service, "Northwind 4471", true, false);
    assert!(result.effective.super_finder);
    let hit = result.hits.iter().find(|hit| hit.rel_path == "invoice.md").unwrap();
    assert_eq!(hit.why, Why::Words);
    assert!(hit.passage.text.contains("4471 to Northwind"));
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn revoked_folder_passages_are_never_sent_for_excerpt_selection() {
    let (folder, cache) = fixture_copy("excerpt-grant");
    let calls = Arc::new(AtomicUsize::new(0));
    let counted = calls.clone();
    let allowed = Arc::new(AtomicBool::new(true));
    let grant = allowed.clone();
    let service = SearchService::start_with_grant(Config {
        root: Some(folder.clone()),
        cache: Ok(cache),
        make_embedder: Box::new(move || Ok(Box::new(Counting(counted.clone(), ConceptEmbedder::stand_in())))),
        busy: None,
        tuning: Tuning::default(),
    }, None, None, Some(Box::new(move || grant.load(Ordering::SeqCst))), || {});
    service.wait_idle();
    let passages = ["Customer refund after cancellation.", "A walk in the garden."];
    assert_eq!(service.closest_in_meaning("money back", &passages), Some(0));
    let before = calls.load(Ordering::SeqCst);
    allowed.store(false, Ordering::SeqCst);
    assert_eq!(service.closest_in_meaning("money back", &passages), None);
    assert_eq!(calls.load(Ordering::SeqCst), before);
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn relevance_sort_uses_passage_evidence_and_preserves_text_quotes_and_pagination() {
    let (folder, cache) = fixture_copy("rerank");
    std::fs::write(folder.join("needleword.md"), "# Needleword plan

Introductory needleword.").unwrap();
    std::fs::write(folder.join("ledger.md"), "# Ledger

A green receipt filed under needleword.").unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let counted = calls.clone();
    let obsolete = Arc::new(AtomicBool::new(false));
    let obsolete_during_scoring = obsolete.clone();
    let reranker: richos_search::service::Reranker = Arc::new(move |query, candidates, _is_obsolete| {
        counted.fetch_add(1, Ordering::SeqCst);
        if query.ends_with("superseded") {
            obsolete_during_scoring.store(true, Ordering::SeqCst);
        }
        if query.ends_with("malfunction") {
            return Some(vec![f32::NAN; candidates.len()]);
        }
        assert!(candidates.iter().any(|text| text.starts_with("Ledger\n") && text.contains("green receipt")));
        Some(candidates.iter().map(|text| if text.starts_with("Ledger\n") { 1.0 } else { 0.0 }).collect())
    });
    let service = SearchService::start_with_grant(Config {
        root: Some(folder.clone()),
        cache: Ok(cache),
        make_embedder: Box::new(|| Ok(Box::new(ConceptEmbedder::stand_in()))),
        busy: None,
        tuning: Tuning::default(),
    }, None, Some(reranker), None, || {});
    service.wait_idle();
    assert_eq!(ask(&service, "needleword", false, false).hits[0].rel_path, "needleword.md");
    assert_eq!(ask(&service, "\"needleword\"", true, true).hits[0].rel_path, "needleword.md");
    assert_eq!(ask(&service, "\"needleword\"", true, false).hits[0].rel_path, "needleword.md");
    assert_eq!(ask(&service, "“needleword”", true, false).hits[0].rel_path, "needleword.md");
    assert_eq!(calls.load(Ordering::SeqCst), 0);

    let mut request = SearchRequest { query: "needleword".into(), super_finder: true, strict: false, offset: 0, limit: 1 };
    let first = service.search(&request);
    assert_eq!(first.hits[0].rel_path, "ledger.md");
    assert!(first.hits[0].passage.text.contains("green receipt"));
    request.offset = 1;
    assert_eq!(service.search(&request).hits[0].rel_path, "needleword.md");
    assert_eq!(calls.load(Ordering::SeqCst), 1, "the second page must reuse the same ranking");

    let fallback = ask(&service, "needleword malfunction", true, false);
    assert!(fallback.effective.super_finder);
    assert_eq!(fallback.hits[0].rel_path, "needleword.md");
    assert_eq!(calls.load(Ordering::SeqCst), 2);
    request.query = "needleword superseded".into();
    request.offset = 0;
    let is_obsolete = || obsolete.load(Ordering::SeqCst);
    assert!(service.search_while_current(&request, &is_obsolete).is_none());
    assert!(service.search_while_current(&request, &is_obsolete).is_none());
    assert_eq!(calls.load(Ordering::SeqCst), 3, "an already obsolete request must skip scoring");
    assert_eq!(service.search(&request).hits[0].rel_path, "ledger.md");
    assert_eq!(calls.load(Ordering::SeqCst), 4, "a superseded ranking must not be cached");
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn the_four_combinations_follow_the_table_and_off_never_embeds() {
    let (folder, cache) = fixture_copy("four");
    let calls = Arc::new(AtomicUsize::new(0));
    let service = start(&folder, &cache, calls.clone());
    assert!(matches!(service.status().meaning, MeaningStatus::Ready { files: 10, .. }), "{:?}", service.status().meaning);

    // On, not strict: a document with none of the words is found by meaning.
    let on = ask(&service, "the app felt slow on first open", true, false);
    assert!(on.effective.super_finder);
    let iphone = on.hits.iter().find(|h| h.rel_path == "2025/iphone-build-three-seconds.md").expect("found by meaning");
    assert_eq!(iphone.why, Why::Meaning);

    // Off, not strict: ordinary text search, which cannot find it, and no embedding at all.
    let before = calls.load(Ordering::SeqCst);
    let off = ask(&service, "the app felt slow on first open", false, false);
    assert!(!off.effective.super_finder);
    assert!(!files(&off).contains(&"2025/iphone-build-three-seconds.md".to_string()));
    let off_strict = ask(&service, "cancel \"30 days\"", false, true);
    assert_eq!(calls.load(Ordering::SeqCst), before, "Super Finder off must not embed the query");
    // Off, strict: only documents containing "30 days" literally.
    assert_eq!(files(&off_strict), vec!["2025/refund-window.md"]);
    assert_eq!(off_strict.hits[0].exact, vec!["30 days"]);

    // On, strict: same requirement, meaning and words rank the eligible ones.
    let on_strict = ask(&service, "cancel \"30 days\"", true, true);
    assert_eq!(files(&on_strict), vec!["2025/refund-window.md"]);
    // On, loose: the exact one first, related wording ("thirty days") allowed below it.
    let on_loose = ask(&service, "cancel \"30 days\"", true, false);
    assert_eq!(on_loose.hits[0].rel_path, "2025/refund-window.md");
    assert!(files(&on_loose).contains(&"2024/refund-thirty-days-draft.md".to_string()));
    // A complete identifier, hyphen included.
    assert_eq!(files(&ask(&service, "\"INV-2049\"", true, true)), vec!["2025/invoice-inv-2049.md"]);
    // Two spans in different passages of the same document.
    assert_eq!(files(&ask(&service, "\"pricing\" \"support cost\"", false, true)), vec!["2025/pricing-and-support-cost.md"]);
    // An unpaired quote with Require quoted text checked is said, never relaxed.
    let broken = ask(&service, "cancel \"30 days", true, true);
    assert_eq!(broken.empty, Some(Empty::QuoteMismatch));
    assert!(broken.hits.is_empty());
    assert_eq!(ask(&service, "\"ninety-one days\"", true, true).empty, Some(Empty::NoExact));
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn a_late_answer_in_a_long_file_is_the_excerpt() {
    let (folder, cache) = fixture_copy("late");
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    let r = ask(&service, "which subject line won", false, false);
    let hit = r.hits.iter().find(|h| h.rel_path == "2024/onboarding-email-brainstorm.md").unwrap();
    assert!(hit.passage.text.contains("Your first week, in three steps"), "{}", hit.passage.text);
    assert!(hit.passage.line > 200, "line {}", hit.passage.line);
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn the_heading_that_holds_the_quote_is_shown_with_the_passage() {
    // rv-20261014T110606Z-1e6b535c-f031 #2 (`fixtures/behavior_probes.py`): ranking chose the
    // passage under "### Final decision" because its parent "## Refunds within 30 days" holds the
    // quote, but the result showed only "Final decision", so "30 days" was not in what the palette
    // and Rich were given.
    let base = std::env::temp_dir().join(format!("richos-search-service-ancestor-{}", std::process::id()));
    if let Err(error) = std::fs::remove_dir_all(&base) {
        if error.kind() != std::io::ErrorKind::NotFound {
            eprintln!("fixture cleanup: {error}");
        }
    }
    let folder = base.join("folder");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(
        folder.join("billing.md"),
        "# Billing review\n\n## Refunds within 30 days\n\n### Final decision\n\nThis policy was approved for every new customer.\n",
    )
    .unwrap();
    let service = start(&folder, &base.join("cache"), Arc::new(AtomicUsize::new(0)));
    for super_finder in [false, true] {
        let r = ask(&service, "refunds \"30 days\"", super_finder, true);
        assert_eq!(files(&r), vec!["billing.md"]);
        let passage = &r.hits[0].passage;
        assert_eq!(passage.heading, "Refunds within 30 days › Final decision", "super_finder {super_finder}");
        assert_eq!(passage.text, "This policy was approved for every new customer.");
    }
    // A heading that holds no query word is not added: the nearest heading alone, as before.
    let r = ask(&service, "\"approved for every new customer\"", false, true);
    assert_eq!(r.hits[0].passage.heading, "Final decision");
    service.shutdown();
    std::fs::remove_dir_all(&base).unwrap();
}

#[test]
fn a_quote_cut_between_two_passages_is_shown_whole() {
    // rv-20261014T132419Z-a81de6d6-6891 #3 (`fixtures/search_review.py`): a long paragraph is cut
    // at 1,200 characters, and a quote across that cut was in no single passage, so the result
    // showed an unrelated agenda (or half the sentence) and the quoted answer was not delivered.
    let base = std::env::temp_dir().join(format!("richos-search-service-boundary-{}", std::process::id()));
    if let Err(error) = std::fs::remove_dir_all(&base) {
        if error.kind() != std::io::ErrorKind::NotFound {
            eprintln!("fixture cleanup: {error}");
        }
    }
    let folder = base.join("folder");
    std::fs::create_dir_all(&folder).unwrap();
    let prefix = "Routine discussion covered the company plans and team updates ".repeat(19);
    std::fs::write(
        folder.join("refunds.md"),
        format!("## Decision\n\n{prefix}The agreed customer refund window is exactly thirty days after purchase.\n\n## Agenda\n\nCustomer refund window exactly thirty days purchase planning.\n"),
    )
    .unwrap();
    let service = start(&folder, &base.join("cache"), Arc::new(AtomicUsize::new(0)));
    for super_finder in [false, true] {
        let r = ask(&service, "\"customer refund window is exactly thirty days\"", super_finder, true);
        assert_eq!(files(&r), vec!["refunds.md"]);
        let passage = &r.hits[0].passage;
        assert!(passage.text.contains("customer refund window is exactly thirty days"), "super_finder {super_finder}: {:?} | {}", passage.heading, passage.text);
        assert_eq!(passage.heading, "Decision");
    }
    service.shutdown();
    std::fs::remove_dir_all(&base).unwrap();
}

#[test]
fn text_search_works_when_the_model_is_unavailable_and_says_so() {
    let (folder, cache) = fixture_copy("nomodel");
    let service = SearchService::start(Config {
        root: Some(folder.clone()),
        cache: Ok(cache),
        make_embedder: Box::new(|| Err("Apple's sentence embedding for 'en' is not available on this Mac.".into())),
        busy: None,
        tuning: Tuning::default(),
    });
    service.wait_idle();
    assert!(matches!(service.status().meaning, MeaningStatus::Unavailable { .. }));
    let r = ask(&service, "refund", true, false);
    assert!(r.requested.super_finder && !r.effective.super_finder, "the checked box is kept; the fallback is reported");
    assert!(!r.hits.is_empty());
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn no_folder_and_a_missing_folder_are_named() {
    let none = SearchService::start(Config {
        root: None,
        cache: Err("unused".into()),
        make_embedder: Box::new(|| Err("unused".into())),
        busy: None,
        tuning: Tuning::default(),
    });
    none.wait_idle();
    assert_eq!(serde_json::to_value(none.status().folder).unwrap()["state"], "none");
    assert_eq!(ask(&none, "refund", true, false).empty, Some(Empty::NoFolder));
    let missing = SearchService::start(Config {
        root: Some(std::env::temp_dir().join("richos-search-no-such-folder-anywhere")),
        cache: Err("unused".into()),
        make_embedder: Box::new(|| Err("unused".into())),
        busy: None,
        tuning: Tuning::default(),
    });
    missing.wait_idle();
    let status = serde_json::to_value(missing.status().folder).unwrap();
    assert_eq!(status["state"], "error");
    assert!(status["message"].as_str().unwrap().contains("not found"));
}

#[test]
fn changed_and_deleted_files_are_dropped_before_return_and_open() {
    let (folder, cache) = fixture_copy("current");
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    let before = ask(&service, "refund", false, false);
    let window = before.hits.iter().find(|h| h.rel_path == "2025/refund-window.md").unwrap().source_id.clone();
    assert!(service.resolve_for_open(&window).unwrap().ends_with("2025/refund-window.md"));
    std::fs::write(folder.join("2025/refund-window.md"), "# Changed\nrefund rules changed completely, and longer now").unwrap();
    std::fs::remove_file(folder.join("2024/refund-thirty-days-draft.md")).unwrap();
    let after = ask(&service, "refund", false, false);
    assert!(!files(&after).contains(&"2025/refund-window.md".to_string()), "no excerpt absent from the current file");
    assert!(!files(&after).contains(&"2024/refund-thirty-days-draft.md".to_string()));
    assert_eq!(after.dropped, 2);
    assert!(service.resolve_for_open(&window).is_err());
    assert!(service.resolve_for_open("doc-not-a-real-id").is_err());
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn a_page_is_filled_past_dropped_results_so_later_matches_are_never_hidden() {
    // The fifth review's fixture: more matches than a page, the whole first page deleted. A page
    // taken before the dropped rows are removed came back empty ("No documents match." in the
    // palette, nothing for Rich) while later matches were still in the folder.
    let (folder, cache) = fixture_copy("dropped-page");
    for i in 0..14 {
        std::fs::write(folder.join(format!("refund-policy-{i:02}.md")), "# Refund policy\n\nRefund policy for the annual plan.\n").unwrap();
    }
    let service = start(&folder, &cache, Arc::new(AtomicUsize::new(0)));
    let first = ask(&service, "refund policy", false, false);
    assert_eq!(first.hits.len(), 12);
    for h in &first.hits {
        std::fs::remove_file(folder.join(&h.rel_path)).unwrap();
    }
    let page = ask(&service, "refund policy", false, false);
    let surviving = page.total - 12;
    assert!(surviving > 0, "the folder must still hold matches: total {}", page.total);
    assert_eq!(page.dropped, 12);
    assert_eq!(page.hits.len(), surviving.min(12), "the page is filled from the matches after the dropped ones");
    assert!(page.hits.iter().all(|h| folder.join(&h.rel_path).is_file()));
    // The next page starts where this one stopped looking (the palette's own sum) and holds the
    // rest: every surviving match exactly once.
    let next = service.search(&SearchRequest {
        query: "refund policy".into(),
        super_finder: false,
        strict: false,
        offset: page.offset + page.hits.len() + page.dropped,
        limit: 12,
    });
    let mut all = files(&page);
    all.extend(files(&next));
    let mut once = all.clone();
    once.sort();
    once.dedup();
    assert_eq!(once.len(), all.len(), "a match repeated across pages: {all:?}");
    assert_eq!(all.len(), surviving, "every surviving match across the two pages");
    service.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}

#[test]
fn restart_redoes_an_interrupted_file_and_keeps_completed_work() {
    let (folder, cache) = fixture_copy("restart");
    let calls = Arc::new(AtomicUsize::new(0));
    let service = start(&folder, &cache, calls.clone());
    let identity = format!("{}|{}", ConceptEmbedder::stand_in().identity(), richos_search::chunk::CHUNKER_IDENTITY);
    let dir = index_dir(&cache, &folder.canonicalize().unwrap(), &identity);
    service.shutdown();

    // What a kill in the middle of a batch leaves: one file marked indexing.
    let mut manifest = Manifest::load(&dir, &identity).unwrap().unwrap();
    let total_files = manifest.sources.len();
    let (id, entry) = manifest.sources.iter().find(|(_, e)| e.rel_path == "2025/refund-window.md").map(|(k, v)| (k.clone(), v.clone())).unwrap();
    manifest.sources.insert(id.clone(), SourceEntry { state: SourceState::Indexing, ..entry.clone() });
    manifest.save(&dir).unwrap();
    // And a file changed while the app was not running.
    std::fs::write(folder.join("2024/lisbon-trip.md"), "# Lisbon\nThe flight moved to Tuesday.").unwrap();

    calls.store(0, Ordering::SeqCst);
    let again = start(&folder, &cache, calls.clone());
    assert!(matches!(again.status().meaning, MeaningStatus::Ready { files: 10, .. }));
    // Only the two files were embedded again (one call per passage), not the whole folder.
    let redone = calls.load(Ordering::SeqCst);
    assert!((2..=3).contains(&redone), "{redone} embedding calls");
    let manifest = Manifest::load(&dir, &identity).unwrap().unwrap();
    assert_eq!(manifest.sources.len(), total_files, "no duplicate source after reconciliation");
    assert!(manifest.sources.values().all(|e| e.state == SourceState::Complete));
    let lisbon = manifest.sources.values().find(|e| e.rel_path == "2024/lisbon-trip.md").unwrap();
    assert_eq!(lisbon.points[0], point_id(&richos_search::corpus::source_id("2024/lisbon-trip.md"), &lisbon.hash, 0));
    let r = ask(&again, "flight tuesday", true, false);
    assert!(r.hits.iter().any(|h| h.passage.text.contains("Tuesday")));
    again.shutdown();
    std::fs::remove_dir_all(folder.parent().unwrap()).unwrap();
}
