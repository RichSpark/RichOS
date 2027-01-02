//! **THE PICTURE OF A WINDOW HOLDS ITS PAGE AND NOTHING ELSE** (the RichCleaner window
//! once stood in a video with a white bar at its bottom, as high as a title bar).
//!
//! A real WKWebView from this Mac's own WebKit, in a window built as Tauri builds RichOS's windows
//! (the content view reaches under the title bar, `tauri-runtime-wry`'s `TitleBarStyle::Visible`)
//! that is never put on screen. Its page is a green band at the top, a blue band at the bottom and
//! gray between. `src/window_picture.rs` is compiled by path and pictures it, in light and dark and
//! at several sizes, as Make a video (capped width) and as Bust a bug (no cap). Each picture must
//! have the page's own shape and end with the page's own bands. Where the pointer is drawn is held
//! against WebKit itself: the page is handed a click and says where it was.
//!
//! A window without a strip under its title bar, as a full-screen one has none, must come whole.
//!
//! Run by `scripts/window-picture-probe.test.sh`. It has its own `main` and needs the main thread,
//! so it is not a libtest target.
#![allow(dead_code)]

#[cfg(target_os = "macos")]
#[path = "../src/dictation/appkit.rs"]
pub mod appkit;
#[cfg(target_os = "macos")]
mod dictation {
    pub use super::appkit;
}
/// Dictation's own log, which nothing here writes to.
#[cfg(target_os = "macos")]
mod log {
    pub fn line(_: &str) {}
}
#[cfg(target_os = "macos")]
#[path = "../src/window_picture.rs"]
mod window_picture;

#[cfg(not(target_os = "macos"))]
fn main() {
    println!("window_picture_probe: the picture is taken on macOS only; nothing to check");
}

#[cfg(target_os = "macos")]
fn main() {
    std::process::exit(probe::run());
}

#[cfg(target_os = "macos")]
mod probe {
    use super::appkit::{NSPoint, NSRect, NSSize};
    use super::window_picture::mac;
    use objc2::msg_send;
    use objc2::runtime::{AnyClass, AnyObject, Bool};
    use std::cell::RefCell;
    use std::ffi::{c_char, c_void, CStr, CString};
    use std::rc::Rc;
    use std::time::{Duration, Instant};

    #[link(name = "WebKit", kind = "framework")]
    extern "C" {}

    /// `NSWindowStyleMaskTitled | NSWindowStyleMaskResizable`.
    const TITLED: usize = 1 | 8;
    /// `NSWindowStyleMaskFullSizeContentView`.
    const UNDER_THE_TITLE_BAR: usize = 1 << 15;
    const BAND: f64 = 20.0;

    const PAGE: &str = "<!doctype html><html><head><meta name='color-scheme' content='light dark'></head>\
        <body style='margin:0;background:#808080'>\
        <div style='position:fixed;left:0;right:0;top:0;height:20px;background:#00c000'></div>\
        <div style='position:fixed;left:0;right:0;bottom:0;height:20px;background:#0000e0'></div>\
        <script>addEventListener('mousedown', e => document.title = e.clientX + ' ' + e.clientY)</script>\
        </body></html>";

    fn class(name: &CStr) -> &'static AnyClass {
        AnyClass::get(name).expect("the framework is loaded")
    }

    fn ns(s: &str) -> *mut AnyObject {
        let c = CString::new(s).expect("no NUL in the probe's own strings");
        // SAFETY: documented class method; the string is autoreleased into the caller's pool.
        unsafe { msg_send![class(c"NSString"), stringWithUTF8String: c.as_ptr()] }
    }

    fn until(seconds: u64, done: impl Fn() -> bool) -> bool {
        let started = Instant::now();
        while !done() {
            if started.elapsed() > Duration::from_secs(seconds) {
                return false;
            }
            // SAFETY: documented Foundation methods; main thread.
            unsafe {
                let date: *mut AnyObject = msg_send![class(c"NSDate"), dateWithTimeIntervalSinceNow: 0.02f64];
                let run_loop: *mut AnyObject = msg_send![class(c"NSRunLoop"), currentRunLoop];
                let () = msg_send![run_loop, runUntilDate: date];
            }
        }
        true
    }

    struct Window {
        window: *mut AnyObject,
        view: *mut AnyObject,
        height: f64,
    }

    impl Window {
        fn open(width: f64, height: f64, mask: usize, dark: bool) -> Window {
            // SAFETY: documented AppKit and WebKit constructors and setters; main thread. Nothing
            // here orders the window on screen.
            unsafe {
                let frame = NSRect { origin: NSPoint { x: 0., y: 0. }, size: NSSize { width, height } };
                let window: *mut AnyObject = msg_send![class(c"NSWindow"), alloc];
                // NSBackingStoreBuffered.
                let window: *mut AnyObject =
                    msg_send![window, initWithContentRect: frame, styleMask: mask, backing: 2usize, defer: Bool::NO];
                let () = msg_send![window, setReleasedWhenClosed: Bool::NO];
                let name = ns(if dark { "NSAppearanceNameDarkAqua" } else { "NSAppearanceNameAqua" });
                let look: *mut AnyObject = msg_send![class(c"NSAppearance"), appearanceNamed: name];
                let () = msg_send![window, setAppearance: look];
                // As wry builds a window: a parent content view holding the WKWebView.
                let parent: *mut AnyObject = msg_send![class(c"NSView"), alloc];
                let parent: *mut AnyObject = msg_send![parent, initWithFrame: frame];
                let config: *mut AnyObject = msg_send![class(c"WKWebViewConfiguration"), new];
                let view: *mut AnyObject = msg_send![class(c"WKWebView"), alloc];
                let view: *mut AnyObject = msg_send![view, initWithFrame: frame, configuration: config];
                // NSViewWidthSizable | NSViewHeightSizable.
                let () = msg_send![view, setAutoresizingMask: 2usize | 16];
                let () = msg_send![parent, addSubview: view];
                let () = msg_send![window, setContentView: parent];
                let none: *mut AnyObject = std::ptr::null_mut();
                let _navigation: *mut AnyObject = msg_send![view, loadHTMLString: ns(PAGE), baseURL: none];
                let made = Window { window, view, height };
                assert!(
                    until(15, || {
                        let loading: Bool = msg_send![view, isLoading];
                        !loading.as_bool()
                    }),
                    "the page did not load"
                );
                made
            }
        }

        fn ask(&self, source: &str) -> String {
            let answer = Rc::new(RefCell::new(None));
            let to = answer.clone();
            let done = block2::RcBlock::new(move |result: *mut AnyObject, _error: *mut AnyObject| {
                // SAFETY: a JavaScript string arrives as an NSString; its bytes are copied here.
                let text = (!result.is_null()).then(|| unsafe {
                    let utf8: *const c_char = msg_send![result, UTF8String];
                    CStr::from_ptr(utf8).to_string_lossy().into_owned()
                });
                *to.borrow_mut() = Some(text.unwrap_or_default());
            });
            // SAFETY: documented WKWebView method; WebKit copies the block.
            unsafe {
                let () = msg_send![self.view, evaluateJavaScript: ns(source), completionHandler: &*done];
            }
            assert!(until(10, || answer.borrow().is_some()), "the page did not answer");
            answer.take().unwrap_or_default()
        }

        fn numbers(&self, source: &str) -> (f64, f64) {
            let text = self.ask(source);
            let mut parts = text.split(' ').map(|n| n.parse().unwrap_or_else(|_| panic!("the page said {text:?}")));
            (parts.next().expect("a first number"), parts.next().expect("a second number"))
        }

        /// The page's own width and height.
        fn page(&self) -> (f64, f64) {
            self.numbers("innerWidth + ' ' + innerHeight")
        }

        fn picture(&self, cap: Option<f64>) -> Result<Picture, String> {
            let answer = Rc::new(RefCell::new(None));
            let to = answer.clone();
            mac::snapshot(self.view.cast::<c_void>(), cap, move |jpeg| *to.borrow_mut() = Some(jpeg));
            if !until(10, || answer.borrow().is_some()) {
                return Err("WebKit took no picture".into());
            }
            let jpeg = answer.take().flatten().ok_or("WebKit could not draw the view")?;
            Picture::read(&jpeg)
        }

        /// A click at a point of the window, handed to the view only: where the page says it was.
        fn click(&self, x: f64, from_top: f64) -> (NSPoint, (f64, f64)) {
            let at = NSPoint { x, y: self.height - from_top };
            self.ask("document.title = ''");
            // SAFETY: documented NSEvent constructor and NSResponder methods; main thread. The
            // events go to this view only, never to the system's input.
            unsafe {
                let number: isize = msg_send![self.window, windowNumber];
                let none: *mut AnyObject = std::ptr::null_mut();
                let info: *mut AnyObject = msg_send![class(c"NSProcessInfo"), processInfo];
                for (kind, pressure) in [(1usize, 1.0f32), (2usize, 0.0f32)] {
                    let now: f64 = msg_send![info, systemUptime];
                    let event: *mut AnyObject = msg_send![class(c"NSEvent"),
                        mouseEventWithType: kind, location: at, modifierFlags: 0usize, timestamp: now,
                        windowNumber: number, context: none, eventNumber: 1isize, clickCount: 1isize,
                        pressure: pressure];
                    if kind == 1 {
                        let () = msg_send![self.view, mouseDown: event];
                    } else {
                        let () = msg_send![self.view, mouseUp: event];
                    }
                }
            }
            assert!(until(10, || !self.ask("document.title").is_empty()), "the page never saw the click");
            (at, self.numbers("document.title"))
        }

        fn close(self) {
            // SAFETY: documented NSWindow method; the window was never on screen.
            unsafe {
                let () = msg_send![self.window, close];
            }
        }
    }

    /// A JPEG's pixels.
    struct Picture {
        width: usize,
        height: usize,
        bitmap: objc2::rc::Retained<AnyObject>,
    }

    impl Picture {
        fn read(jpeg: &[u8]) -> Result<Picture, String> {
            // SAFETY: documented Foundation and AppKit methods; the data object copies the bytes.
            unsafe {
                let data: *mut AnyObject =
                    msg_send![class(c"NSData"), dataWithBytes: jpeg.as_ptr().cast::<c_void>(), length: jpeg.len()];
                let bitmap: *mut AnyObject = msg_send![class(c"NSBitmapImageRep"), imageRepWithData: data];
                let bitmap = objc2::rc::Retained::retain(bitmap).ok_or("the picture is not a JPEG")?;
                let width: isize = msg_send![&*bitmap, pixelsWide];
                let height: isize = msg_send![&*bitmap, pixelsHigh];
                Ok(Picture { width: width as usize, height: height as usize, bitmap })
            }
        }

        /// Red, green and blue in the middle of a row, 0 to 255.
        fn row(&self, y: usize) -> [f64; 3] {
            // SAFETY: documented AppKit methods; the bitmap's own colors are already RGB.
            unsafe {
                let color: *mut AnyObject = msg_send![&*self.bitmap, colorAtX: (self.width / 2) as isize, y: y as isize];
                let red: f64 = msg_send![color, redComponent];
                let green: f64 = msg_send![color, greenComponent];
                let blue: f64 = msg_send![color, blueComponent];
                [red * 255., green * 255., blue * 255.]
            }
        }

        /// The page's two bands, where the page has them and as high as the page has them.
        fn holds_only(&self, (width, height): (f64, f64)) -> Result<String, String> {
            let size = format!("page {width} x {height}, picture {} x {}", self.width, self.height);
            let scale = self.width as f64 / width;
            let wanted = height * scale;
            if (self.height as f64 - wanted).abs() > 1.5 {
                return Err(format!("{size}: {:.0} rows more than the page", self.height as f64 - wanted));
            }
            let green = |c: [f64; 3]| c[1] > c[0] + 80. && c[1] > c[2] + 80.;
            let blue = |c: [f64; 3]| c[2] > c[0] + 80. && c[2] > c[1] + 80.;
            let gray = |c: [f64; 3]| (c[0] - c[1]).abs() < 30. && (c[1] - c[2]).abs() < 30. && c[0] > 90. && c[0] < 170.;
            let (inside, outside) = (((BAND - 4.) * scale) as usize, ((BAND + 4.) * scale) as usize);
            for (what, y, right) in [
                ("the first row", 1, &green as &dyn Fn([f64; 3]) -> bool),
                ("the end of the top band", inside, &green),
                ("below the top band", outside, &gray),
                ("above the bottom band", self.height - 1 - outside, &gray),
                ("the start of the bottom band", self.height - 1 - inside, &blue),
                ("the last row", self.height - 2, &blue),
            ] {
                let color = self.row(y);
                if !right(color) {
                    return Err(format!("{size}: {what} is {color:.0?}"));
                }
            }
            Ok(size)
        }
    }

    pub fn run() -> i32 {
        let mut failed = 0;
        let mut check = |name: String, result: Result<String, String>| match result {
            Ok(note) => println!("PASS {name} ({note})"),
            Err(why) => {
                failed += 1;
                println!("FAIL {name}: {why}");
            }
        };
        objc2::rc::autoreleasepool(|_| {
            // SAFETY: documented AppKit methods; main thread.
            unsafe {
                let app: *mut AnyObject = msg_send![class(c"NSApplication"), sharedApplication];
                // NSApplicationActivationPolicyProhibited: no Dock icon, never activated.
                let _set: Bool = msg_send![app, setActivationPolicy: 2isize];
            }
            for (width, height, dark) in [(900., 580., false), (900., 580., true), (650., 480., false), (1371., 883., true)] {
                let look = if dark { "dark" } else { "light" };
                let window = Window::open(width, height, TITLED | UNDER_THE_TITLE_BAR, dark);
                let page = window.page();
                check(
                    format!("{look}, a {width} x {height} window has a strip its page does not fill"),
                    if page.0 == width && page.1 < height { Ok(format!("{} points", height - page.1)) } else { Err(format!("its page is {page:?}")) },
                );
                for (whose, cap) in [("the video's", Some(1200.)), ("the bug report's", None)] {
                    check(
                        format!("{look}, {width} x {height}: {whose} picture is the page and nothing else"),
                        window.picture(cap).and_then(|picture| picture.holds_only(page)),
                    );
                }
                for (x, from_top) in [(width / 3., 45.), (width - 7., height - 9.)] {
                    let (at, said) = window.click(x, from_top);
                    // SAFETY: the view is live; main thread.
                    let drawn = unsafe { mac::place_in_picture(window.view, at) };
                    let drawn = (f64::from(drawn.0) * page.0, f64::from(drawn.1) * page.1);
                    check(
                        format!("{look}, {width} x {height}: the pointer is drawn where the page has it"),
                        if (drawn.0 - said.0).abs() < 1.1 && (drawn.1 - said.1).abs() < 1.1 {
                            Ok(format!("{said:?}"))
                        } else {
                            Err(format!("the page says {said:?}, the picture has it at {drawn:?}"))
                        },
                    );
                }
                // SAFETY: the view is live; main thread.
                let (x, y) = unsafe { mac::place_in_picture(window.view, NSPoint { x: width / 2., y: height - 10. }) };
                check(
                    format!("{look}, {width} x {height}: a pointer on the title bar is not in the picture"),
                    if x.is_nan() && y.is_nan() { Ok("no pointer".into()) } else { Err(format!("drawn at {x}, {y}")) },
                );
                window.close();
            }
            // Full screen has no title bar over the page, like this window's.
            let window = Window::open(1200., 700., TITLED, false);
            let page = window.page();
            check("a window whose page fills its view comes whole".into(), match page {
                (1200., 700.) => window.picture(Some(1200.)).and_then(|picture| picture.holds_only(page)),
                _ => Err(format!("its page is {page:?}")),
            });
            window.close();
        });
        println!("=== window_picture_probe: {failed} failed ===");
        i32::from(failed > 0)
    }
}
