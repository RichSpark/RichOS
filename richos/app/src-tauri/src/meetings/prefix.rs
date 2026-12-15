//! The Mac recorder rewrites both sizes every second. A killed recorder
//! can leave additional samples beyond the last fully described prefix.
use std::{fs::File, io::Read, path::Path};

pub(super) fn saved_ms(dir: &Path) -> Option<u64> {
    prefix(dir).map(|(ms, _)| ms)
}

fn prefix(dir: &Path) -> Option<(u64, u64)> {
    let path = dir.join(super::meeting_notes::CAPTURED_RECORDING);
    if !path.symlink_metadata().ok()?.is_file() {
        return None;
    }
    let mut file = File::open(path).ok()?;
    let mut header = [0; 44];
    file.read_exact(&mut header).ok()?;
    let u32_at =
        |i| u32::from_le_bytes([header[i], header[i + 1], header[i + 2], header[i + 3]]) as u64;
    let rate = u32_at(24);
    let bytes = u32_at(40);
    // WavWriter.swift always writes two channels of little-endian 16-bit PCM.
    if &header[..4] != b"RIFF"
        || &header[8..16] != b"WAVEfmt "
        || u32_at(16) != 16
        || header[20..24] != [1, 0, 2, 0]
        || rate == 0
        || u32_at(28) != rate * 4
        || header[32..36] != [4, 0, 16, 0]
        || &header[36..40] != b"data"
        || bytes == 0
        || !bytes.is_multiple_of(4)
        || u32_at(4) < bytes + 36
        || file.metadata().ok()?.len() < bytes + 44
    {
        return None;
    }
    Some(((bytes * 1000 / (rate * 4)).max(1), bytes + 44))
}

// Only after the app has reaped its own child. The stale heartbeat would
// otherwise turn an immediate retry away, and the transcriber sees zero
// parts until the recorder's manifest describes the verified prefix.
pub(super) fn interrupted(dir: &Path, until: u64) -> std::io::Result<()> {
    use serde_json::{json, Value};
    use std::io::Write;
    let path = dir.join("session.json");
    if !path.symlink_metadata()?.is_file() {
        return Ok(());
    }
    let mut record: Value = serde_json::from_reader(File::open(&path)?)?;
    if record["status"] != "open"
        || record["capture"]["source"] != "desktop-companion-macos"
        || record["sessionId"]
            .as_str()
            .is_none_or(|id| dir.file_name().and_then(|s| s.to_str()) != Some(id))
    {
        return Ok(());
    }
    record["status"] = json!("interrupted");
    record["endedAt"] = json!(until);
    if let Some((_, bytes)) = prefix(dir) {
        record["audio"] = json!({"bytesTotal":bytes,"chunkCount":1,"parts":[{
            "part":0,"file":super::meeting_notes::CAPTURED_RECORDING,
            "bytes":bytes,"firstChunkAt":null,"lastChunkAt":null,"written":true
        }]});
    }
    let mut pending = tempfile::NamedTempFile::new_in(dir)?;
    serde_json::to_writer(&mut pending, &record)?;
    pending.flush()?;
    pending.as_file().sync_all()?;
    pending.persist(&path)?;
    Ok(())
}

#[cfg(test)]
mod ownership {
    use super::*;
    use serde_json::{json, Value};

    #[test]
    fn only_retire_the_failed_native_owner_and_publish_its_verified_part() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("owned");
        std::fs::create_dir(&dir).unwrap();
        let file = dir.join("session.json");
        let record = json!({"sessionId":"owned","status":"open","capture":{"source":"desktop-companion-macos"},"audio":{"parts":[],"bytesTotal":0},"pipeline":{"status":"pending"}});
        let read = || serde_json::from_slice::<Value>(&std::fs::read(&file).unwrap()).unwrap();
        for (key, value) in [
            ("status", json!("closed")),
            ("sessionId", json!("elsewhere")),
            ("capture", json!({"source":"browser"})),
        ] {
            let mut other = record.clone();
            other[key] = value;
            std::fs::write(&file, other.to_string()).unwrap();
            interrupted(&dir, 100).unwrap();
            assert_eq!(read(), other);
        }
        std::fs::write(&file, record.to_string()).unwrap();
        interrupted(&dir, 110).unwrap();
        assert_eq!(read()["status"], "interrupted");
        assert_eq!(read()["audio"], record["audio"]);
        let mut wav=b"RIFF\x24\xfa\0\0WAVEfmt \x10\0\0\0\x01\0\x02\0\x80\x3e\0\0\0\xfa\0\0\x04\0\x10\0data\0\xfa\0\0".to_vec();
        wav.resize(64044, 0);
        std::fs::write(
            dir.join(super::super::meeting_notes::CAPTURED_RECORDING),
            wav,
        )
        .unwrap();
        std::fs::write(&file, record.to_string()).unwrap();
        interrupted(&dir, 120).unwrap();
        let after = read();
        assert_eq!(after["status"], "interrupted");
        assert_eq!(after["endedAt"], 120);
        assert_eq!(after["audio"]["parts"][0]["bytes"], 64044);
        assert_eq!(after["audio"]["bytesTotal"], 64044);
        assert_eq!(after["pipeline"], record["pipeline"]);
        interrupted(&dir, 140).unwrap();
        assert_eq!(read(), after);
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_report_flushed_stereo_samples() {
        let root = tempfile::tempdir().unwrap();
        let f = root
            .path()
            .join(super::super::meeting_notes::CAPTURED_RECORDING);
        let mut wav = b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0\x01\0\x02\0\x80\x3e\0\0\0\xfa\0\0\x04\0\x10\0data\0\0\0\0".to_vec();
        wav.resize(44 + 72_000, 0);
        wav[4..8].copy_from_slice(&72_036u32.to_le_bytes());
        for (bytes, expected) in [
            (0u32, None),
            (64_000, Some(1000)),
            (64_001, None),
            (96_000, None),
        ] {
            wav[40..44].copy_from_slice(&bytes.to_le_bytes());
            std::fs::write(&f, &wav).unwrap();
            assert_eq!(saved_ms(root.path()), expected);
        }
        wav[40..44].copy_from_slice(&64_000u32.to_le_bytes());
        wav.truncate(44);
        std::fs::write(&f, wav).unwrap();
        assert_eq!(saved_ms(root.path()), None);
    }
}
