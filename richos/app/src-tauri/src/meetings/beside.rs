// Ask Rich may move our own window only. Read rectangles, never pixels or titles.
use super::*;
use core_foundation::{
    array::{CFArray, CFArrayRef},
    base::{CFType, TCFType},
    dictionary::CFDictionary,
    number::CFNumber,
    string::CFString,
};

const ROOM: &str =
    "Make a little room beside the call or leave full screen, then press Ask Rich again.";

fn front_window() -> Result<Option<Rect>, String> {
    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        fn CGWindowListCopyWindowInfo(options: u32, relative: u32) -> *const std::ffi::c_void;
    }
    // SAFETY: Copy returns an owned array of window dictionaries in front-to-back order.
    let raw = unsafe { CGWindowListCopyWindowInfo(1 | 16, 0) };
    if raw.is_null() {
        return Err(ROOM.into());
    }
    type Row = CFDictionary<CFString, CFType>;
    let windows = unsafe { CFArray::<Row>::wrap_under_create_rule(raw as CFArrayRef) };
    fn number(row: &Row, key: &str) -> Option<f64> {
        row.find(CFString::new(key))?
            .downcast::<CFNumber>()?
            .to_f64()
    }
    for row in windows.iter() {
        if number(&row, "kCGWindowLayer") != Some(0.0)
            || number(&row, "kCGWindowOwnerPID") == Some(std::process::id() as f64)
        {
            continue;
        }
        let bounds = row.find(CFString::new("kCGWindowBounds")).ok_or(ROOM)?;
        let bounds = bounds.downcast::<CFDictionary>().ok_or(ROOM)?;
        // SAFETY: WindowServer's bounds is a retained dictionary with string keys and numeric values.
        let bounds = unsafe { Row::wrap_under_get_rule(bounds.as_concrete_TypeRef()) };
        let r = Rect {
            x: number(&bounds, "X").ok_or(ROOM)?,
            y: number(&bounds, "Y").ok_or(ROOM)?,
            w: number(&bounds, "Width").ok_or(ROOM)?,
            h: number(&bounds, "Height").ok_or(ROOM)?,
        };
        if r.w >= 100.0 && r.h >= 100.0 {
            return Ok(Some(r));
        }
    }
    Ok(None)
}

fn place(screens: &[Rect], call: Option<Rect>) -> Option<Rect> {
    for s in screens {
        let right = s.x + s.w;
        let mut left_end = s.x;
        let mut right_start = s.x;
        if let Some(c) = call {
            if c.y < s.y + s.h && c.y + c.h > s.y && c.x < right && c.x + c.w > s.x {
                right_start = c.x + c.w + 8.0;
                left_end = c.x - 8.0;
            }
        }
        for (start, end) in [(right_start, right), (s.x, left_end)] {
            let w = (end - start).min(900.0).floor();
            // Leave the top strip free for the floating recording controls.
            if w >= 480.0 && s.h >= 600.0 {
                return Some(Rect {
                    x: end - w,
                    y: s.y + 66.0,
                    w,
                    h: s.h - 66.0,
                });
            }
        }
    }
    None
}

pub(super) fn show(app: &AppHandle) -> Result<(), String> {
    let screens: Vec<_> = appkit::screen_rects()
        .into_iter()
        .map(|(_, visible)| visible)
        .collect();
    let rect = place(&screens, front_window()?).ok_or(ROOM)?;
    if crate::conversation_window(app).is_none() {
        crate::rebuild_conversation(app, false);
    }
    let window = crate::conversation_window(app).ok_or("Open RichOS and try again.")?;
    if window.is_fullscreen().unwrap_or(true) {
        return Err(ROOM.into());
    }
    let error = |_: tauri::Error| ROOM.to_owned();
    window
        .set_min_size(Some(tauri::LogicalSize::new(480.0, 480.0)))
        .map_err(error)?;
    if window.is_maximized().map_err(error)? {
        window.unmaximize().map_err(error)?;
    }
    let win = Win(window.ns_window().map_err(error)? as *mut _);
    win.set_frame(rect);
    let actual = win.frame();
    if (actual.x - rect.x).abs() > 2.0 || actual.w > rect.w + 2.0 {
        return Err(ROOM.into());
    }
    window.unminimize().map_err(error)?;
    window.show().map_err(error)?;
    window.set_focus().map_err(error)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fits_either_side_or_another_display_and_refuses_overlap() {
        let screen = Rect {
            x: 0.,
            y: 0.,
            w: 1440.,
            h: 900.,
        };
        let call = Rect { w: 900., ..screen };
        assert!(place(&[screen], Some(call)).unwrap().x >= 900.);
        assert!(place(&[screen], Some(Rect { x: 540., ..call })).unwrap().w <= 540.);
        assert!(place(&[screen], Some(screen)).is_none());
        let other = Rect {
            x: -1440.,
            ..screen
        };
        assert!(place(&[screen, other], Some(screen)).unwrap().x < 0.);
    }
}
