//! Keep the original Edge vector pages resident while macOS has headroom.
use block2::RcBlock;
use dispatch2::{dispatch_source_memorypressure_flags_t as Pressure, DispatchObject, DispatchRetained, DispatchSource};
use memmap2::{MmapOptions, MmapRaw};
use std::fs::File;
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

const MAX_BYTES: usize = 768 * 1024 * 1024;
static RESERVED: AtomicUsize = AtomicUsize::new(0);

pub(crate) struct ResidentVectors {
    state: Arc<State>,
    pressure: DispatchRetained<DispatchSource>,
}

#[derive(Default)]
struct State {
    pressured: AtomicBool,
    maps: Mutex<Option<ResidentSet>>,
}

impl State {
    fn on_memory_pressure(&self, data: usize) {
        let mut maps = self.maps.lock().unwrap();
        let warned = data & (Pressure::DISPATCH_MEMORYPRESSURE_WARN.0 | Pressure::DISPATCH_MEMORYPRESSURE_CRITICAL.0) as usize != 0;
        self.pressured.store(warned, Ordering::Release);
        if warned && maps.take().is_some() {
            eprintln!("[richos] document search: released resident vector pages under memory pressure");
        }
    }
}

struct ResidentSet {
    maps: Vec<MmapRaw>,
    bytes: usize,
}

impl Drop for ResidentSet {
    fn drop(&mut self) {
        // Unmapping also unlocks the pages. Release them before offering the
        // same budget to another shard.
        self.maps.clear();
        RESERVED.fetch_sub(self.bytes, Ordering::AcqRel);
    }
}

impl ResidentVectors {
    pub(crate) fn new() -> Self {
        let state = Arc::new(State::default());
        let observed = Arc::downgrade(&state);
        let flags = Pressure::DISPATCH_MEMORYPRESSURE_NORMAL.0
            | Pressure::DISPATCH_MEMORYPRESSURE_WARN.0 | Pressure::DISPATCH_MEMORYPRESSURE_CRITICAL.0;
        // SAFETY: The documented memory-pressure source takes handle zero and
        // these event flags. Dispatch copies the handler on registration.
        let pressure = unsafe {
            let kind = (&raw const dispatch2::_dispatch_source_type_memorypressure).cast_mut();
            let source = DispatchSource::new(kind, 0, flags as usize, None);
            // The handler is invoked by this source while it is live. Store
            // its address without retaining the source from its own callback.
            let address = DispatchRetained::as_ptr(&source).as_ptr() as usize;
            let handler = RcBlock::new(move || {
                if let Some(state) = observed.upgrade() {
                    let source = &*(address as *const DispatchSource);
                    state.on_memory_pressure(source.data());
                }
            });
            source.set_event_handler_with_block(RcBlock::as_ptr(&handler));
            source.activate();
            source
        };
        Self { state, pressure }
    }

    // None means conditions changed while loading. Zero means there are no
    // eligible vectors within the memory budget.
    pub(crate) fn load(&self, index: &Path, stopped: &dyn Fn() -> bool) -> io::Result<Option<usize>> {
        let budget = MAX_BYTES.min(physical_memory() / 6);
        if self.pressured() || stopped() { return Ok(None); }
        if budget == 0 { return Ok(Some(0)); }
        self.release();
        let mut maps = Vec::new();
        let mut bytes = 0usize;
        for entry in std::fs::read_dir(index.join("shard/segments"))? {
            let entry = entry?;
            if !entry.file_type()?.is_dir() { continue; }
            // The pinned Edge format has one read-only matrix per immutable
            // dense segment. Mutable appendable vectors stay demand-paged.
            let path = entry.path().join("vector_storage/matrix.dat");
            let meta = match path.symlink_metadata() {
                Ok(meta) if meta.is_file() && meta.len() > 0 => meta,
                Ok(_) => continue,
                Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
                Err(error) => return Err(error),
            };
            let size = usize::try_from(meta.len()).unwrap_or(usize::MAX);
            bytes = bytes.saturating_add(size);
            if bytes > budget { return Ok(Some(0)); }
            let file = File::open(path)?;
            maps.push(MmapOptions::new().len(size).map_raw_read_only(&file)?);
        }
        if bytes == 0 { return Ok(Some(0)); }
        if RESERVED.fetch_update(Ordering::AcqRel, Ordering::Acquire, |held| {
            held.checked_add(bytes).filter(|&total| total <= budget)
        }).is_err() {
            return Ok(None);
        }
        let resident = ResidentSet { maps, bytes };
        for map in &resident.maps {
            if stopped() || self.pressured() { return Ok(None); }
            map.lock()?;
        }
        let mut owned = self.state.maps.lock().unwrap();
        if self.pressured() || stopped() { return Ok(None); }
        *owned = Some(resident);
        Ok(Some(bytes))
    }

    pub(crate) fn pressured(&self) -> bool {
        self.state.pressured.load(Ordering::Acquire)
    }

    pub(crate) fn release(&self) {
        drop(self.state.maps.lock().unwrap().take());
    }

    pub(crate) fn enabled(&self) -> bool {
        self.state.maps.lock().unwrap().is_some()
    }
}

impl Drop for ResidentVectors {
    fn drop(&mut self) {
        self.pressure.cancel();
        self.release();
    }
}

fn physical_memory() -> usize {
    let mut bytes = 0u64;
    let mut size = std::mem::size_of_val(&bytes);
    // SAFETY: sysctl writes one u64 to the provided buffer and its actual size
    // to the adjacent size argument. The new-value buffer is absent.
    let status = unsafe {
        libc::sysctlbyname(c"hw.memsize".as_ptr(), (&mut bytes as *mut u64).cast(), &mut size, std::ptr::null_mut(), 0)
    };
    if status == 0 && size == std::mem::size_of_val(&bytes) {
        usize::try_from(bytes).unwrap_or(0)
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pressure_and_cancellation_release_the_reservation() {
        let root = std::env::temp_dir().join(format!("richos-resident-vectors-{}", std::process::id()));
        let storage = root.join("shard/segments/test/vector_storage");
        std::fs::create_dir_all(&storage).unwrap();
        std::fs::write(storage.join("matrix.dat"), [1u8; 8192]).unwrap();
        let resident = ResidentVectors::new();
        assert_eq!(resident.load(&root, &|| true).unwrap(), None);
        // Test the release callback without depending on the host's memory
        // limits or inducing system-wide memory pressure in a unit test.
        RESERVED.fetch_add(8192, Ordering::AcqRel);
        *resident.state.maps.lock().unwrap() = Some(ResidentSet { maps: Vec::new(), bytes: 8192 });
        resident.state.on_memory_pressure(Pressure::DISPATCH_MEMORYPRESSURE_WARN.0 as usize);
        assert!(resident.state.maps.lock().unwrap().is_none());
        assert_eq!(resident.load(&root, &|| false).unwrap(), None);
        resident.state.on_memory_pressure(Pressure::DISPATCH_MEMORYPRESSURE_NORMAL.0 as usize);
        assert!(!resident.pressured());
        assert_eq!(resident.load(&root, &|| false).unwrap(), Some(8192));
        assert!(resident.enabled());
        std::fs::remove_dir_all(root).unwrap();
    }
}
