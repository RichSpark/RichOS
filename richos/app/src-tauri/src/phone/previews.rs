//! **The small picture on a picture's file card** (design round 172, "The result"). The full
//! file still comes only when the card is pressed; this is what stands on the card before that.
//! Made by the Mac's own `sips`, so no picture format is decoded in this process.
use std::path::Path;

/// The longest side of a preview, in pixels: twice the card's width on the widest phone drawn.
pub const LONGEST_SIDE: u32 = 640;

/// Whether a file of this name gets a preview: the pictures a phone can draw.
pub fn offered(name: &str) -> bool {
    Path::new(name).extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase)
        .is_some_and(|ext| matches!(ext.as_str(), "png" | "jpg" | "jpeg" | "gif" | "heic" | "webp" | "tiff" | "bmp"))
}

/// A JPEG of the picture, no side longer than [`LONGEST_SIDE`]. `None` for anything that is
/// not a picture or that the Mac cannot read as one.
pub fn small(name: &str, bytes: &[u8]) -> Option<Vec<u8>> {
    if !offered(name) {
        return None;
    }
    let dir = tempfile::tempdir().ok()?;
    let ext = Path::new(name).extension()?.to_str()?.to_ascii_lowercase();
    let (from, to) = (dir.path().join(format!("in.{ext}")), dir.path().join("out.jpg"));
    std::fs::write(&from, bytes).ok()?;
    let done = std::process::Command::new("/usr/bin/sips")
        .args(["-Z", &LONGEST_SIDE.to_string(), "-s", "format", "jpeg", "-s", "formatOptions", "70"])
        .arg(&from).arg("--out").arg(&to)
        .stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null())
        .status().ok()?;
    done.success().then(|| std::fs::read(&to).ok()).flatten().filter(|jpeg| jpeg.starts_with(&[0xFF, 0xD8]))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A 1 x 1 PNG, the smallest picture there is.
    const PNG: &[u8] = &[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0, 0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x56, 0xC7, 0x2F, 0x0D, 0x00, 0x00,
        0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];

    #[test]
    fn a_picture_gets_a_small_jpeg_and_a_document_gets_none() {
        let jpeg = small("Window.PNG", PNG).expect("the Mac reads a PNG");
        assert!(jpeg.starts_with(&[0xFF, 0xD8]) && jpeg.len() < 65_536, "{} bytes", jpeg.len());
        assert_eq!(small("Report.pdf", PNG), None);
        assert_eq!(small("broken.png", b"not a picture"), None);
        assert!(offered("a.heic") && !offered("a.docx") && !offered("noextension"));
    }
}
