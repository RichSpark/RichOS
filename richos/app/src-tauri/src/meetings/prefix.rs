//! The Mac recorder rewrites both sizes every second. A killed recorder
//! can leave additional samples beyond the last fully described prefix.
use std::{fs::File, io::Read, path::Path};

pub(super) fn saved_ms(dir: &Path) -> Option<u64> {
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
    Some((bytes * 1000 / (rate * 4)).max(1))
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
