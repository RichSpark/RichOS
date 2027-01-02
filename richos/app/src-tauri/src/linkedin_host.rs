//! **THE USER'S OWN BROWSER, READ AND PRESSED THROUGH ACCESSIBILITY** — the shell's half of
//! `richos_core::linkedin_tools` (Rich's `richos_linkedin.read_profile`).
//!
//! Every decision (which address, which tab is the page, when it has settled, what to press,
//! which pages to open, what text goes to Rich) is in `richos-core`, tested against a fake.
//! This file is only the readings and the presses, the split `screen.rs` documents:
//!
//!   - the default browser: Launch Services' default application for an `https:` address
//!     (`LSCopyDefaultApplicationURLForURL`, as `output_files.rs` asks it for a file);
//!   - opening a page: `/usr/bin/open -g -b <browser> <address>`, in the background, so nothing
//!     is raised over RichOS (`opener.rs` runs `/usr/bin/open` the same way);
//!   - the page: the browser's `AXWebArea` in each window, walked in document order: headings
//!     (`AXHeading`, level from `AXValue`), words (`AXStaticText` `AXValue`), links (`AXLink`,
//!     `AXURL`) and buttons, each with the landmark it sits in (`AXSubrole` `AXLandmark…`);
//!   - a press: `AXUIElementPerformAction(…, "AXPress")` on the controls the core names, found
//!     by the same walk, so the numbering is the one the core saw;
//!   - Chromium's switch: `AXEnhancedUserInterface` on the application element, what VoiceOver
//!     sets. The guest walk of 2026-11-10 measured Chrome exposing no page until it was set;
//!   - the tabs: each window's (`AXWindows`) tab bar, the `AXRadioButton`s whose subrole is
//!     `AXTabButton` or that sit in an `AXTabGroup` (never inside the page itself), selected
//!     when their `AXValue` is 1 or true, and the
//!     page the window shows; a window whose bar shows no tab is one tab. A tab keeps its number
//!     because the element is kept and compared (`CFEqual`) at every reading;
//!   - closing a tab: `AXPress` on its close button (the child button whose subrole is
//!     `AXCloseButton`, or its only button), or on a one-tab window's own close button.
//!
//! No cookie, password, keychain item or browser file is read. The permission is the
//! Accessibility one RichScribe already asks for (`dictation_app::mac::prompt_accessibility`).
//! This process is a child of the app (through `claude`), so macOS attributes it to RichOS.
use core_foundation::array::CFArray;
use core_foundation::base::{CFType, TCFType};
use core_foundation::boolean::CFBoolean;
use core_foundation::bundle::CFBundle;
use core_foundation::dictionary::CFDictionary;
use core_foundation::error::CFErrorRef;
use core_foundation::number::CFNumber;
use core_foundation::string::CFString;
use core_foundation::url::{CFURLRef, CFURL};
use objc2::msg_send;
use objc2::runtime::{AnyClass, AnyObject};
use richos_core::linkedin_tools::{Block, BrowserApp, BrowserHost, Page, Piece, Switch, Tab};
use std::ffi::c_void;
use std::sync::Mutex;
use std::time::{Duration, Instant};

type AXUIElementRef = *const c_void;
type CFTypeRef = *const c_void;

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    fn AXIsProcessTrusted() -> bool;
    fn AXUIElementCreateApplication(pid: i32) -> AXUIElementRef;
    fn AXUIElementCopyAttributeValue(element: AXUIElementRef, attribute: CFTypeRef, value: *mut CFTypeRef) -> i32;
    fn AXUIElementSetAttributeValue(element: AXUIElementRef, attribute: CFTypeRef, value: CFTypeRef) -> i32;
    fn AXUIElementPerformAction(element: AXUIElementRef, action: CFTypeRef) -> i32;
    fn AXUIElementSetMessagingTimeout(element: AXUIElementRef, seconds: f32) -> i32;
}

#[link(name = "CoreServices", kind = "framework")]
extern "C" {
    fn LSCopyDefaultApplicationURLForURL(url: CFURLRef, roles: u32, error: *mut CFErrorRef) -> CFURLRef;
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFURLCreateWithString(allocator: CFTypeRef, string: CFTypeRef, base: CFURLRef) -> CFURLRef;
    static kCFRunLoopDefaultMode: CFTypeRef;
    fn CFRunLoopRunInMode(mode: CFTypeRef, seconds: f64, return_after_source: bool) -> i32;
}

/// `kCFRunLoopRunHandledSource`.
const HANDLED_SOURCE: i32 = 4;

/// Take in what macOS has told this process since the last call, without waiting for more.
///
/// `AXIsProcessTrusted` keeps its first answer until a notice from macOS is read from the run
/// loop, and the reader's process (`--linkedin-mcp`, `--browser-mcp`) runs none. Measured in the
/// test VM on 2027-01-01 (macOS 15.7.7) while RichOS was turned on in System Settings: asked once
/// a second, it still answered no 42 s after the grant, where a process that had its run loop
/// turned, one asking from a thread beside a running loop and one newly started each answered
/// yes within the second. Bounded against a source that is never done.
fn take_in_notices() {
    for _ in 0..100 {
        // SAFETY: a constant CoreFoundation exports; zero seconds, so it returns at once.
        if unsafe { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0, true) } != HANDLED_SOURCE {
            return;
        }
    }
}

/// `kLSRolesAll`.
const ROLES_ALL: u32 = 0xFFFF_FFFF;
/// How deep the walk goes. LinkedIn's saved pages nest about forty levels; this is room, and a
/// bound against a tree that loops.
const MAX_DEPTH: usize = 200;
/// Nodes walked per page at most: a saved profile is a few thousand.
const MAX_NODES: usize = 60_000;

/// Nodes walked per window looking for its tab bar (the page itself is never walked).
const MAX_CHROME_NODES: usize = 5_000;

/// The Mac's browsers through Accessibility. `seen` is every tab and window element read so far
/// in this process; a tab's number is its place here.
#[derive(Default)]
pub struct MacBrowser {
    seen: Mutex<Vec<Element>>,
    /// The elements of the general reader's last reading (`browser_host.rs`).
    pub(crate) kept: Mutex<crate::browser_host::Kept>,
}

/// An Accessibility element or CF value we own.
pub(crate) type Element = CFType;

pub(crate) fn attribute(element: &Element, name: &'static str) -> Option<CFType> {
    let name = CFString::from_static_string(name);
    let mut value: CFTypeRef = std::ptr::null();
    // SAFETY: a live element, a CFString attribute name and an out-parameter; a value returned
    // is +1 (the Copy rule) and wrapped under the create rule exactly once.
    let error = unsafe { AXUIElementCopyAttributeValue(element.as_CFTypeRef(), name.as_CFTypeRef(), &mut value) };
    if value.is_null() {
        return None;
    }
    let value = unsafe { CFType::wrap_under_create_rule(value) };
    (error == 0).then_some(value)
}

pub(crate) fn text(element: &Element, name: &'static str) -> Option<String> {
    let value = attribute(element, name)?;
    if let Some(s) = value.downcast::<CFString>() {
        return Some(s.to_string());
    }
    value.downcast::<CFURL>().map(|u| u.get_string().to_string())
}

pub(crate) fn children(element: &Element) -> Vec<Element> {
    let Some(value) = attribute(element, "AXChildren") else { return Vec::new() };
    let Some(array) = value.downcast::<CFArray<*const c_void>>() else { return Vec::new() };
    // SAFETY: each item is a live element the array holds; wrapping under the get rule
    // retains it, so it outlives the array.
    array.iter().filter(|item| !item.is_null()).map(|item| unsafe { CFType::wrap_under_get_rule(*item) }).collect()
}

/// The words under an element, joined: a heading's or a control's text.
fn words_under(element: &Element) -> String {
    let mut out: Vec<String> = Vec::new();
    let mut stack: Vec<(Element, usize)> = vec![(element.clone(), 0)];
    let mut seen = 0;
    while let Some((el, depth)) = stack.pop() {
        seen += 1;
        if seen > 2_000 || depth > 40 {
            break;
        }
        if text(&el, "AXRole").as_deref() == Some("AXStaticText") {
            if let Some(v) = text(&el, "AXValue") {
                out.push(v);
            }
            continue;
        }
        let mut kids = children(&el);
        kids.reverse();
        stack.extend(kids.into_iter().map(|k| (k, depth + 1)));
    }
    out.join(" ").split_whitespace().collect::<Vec<_>>().join(" ")
}

fn labels(element: &Element) -> Vec<String> {
    let mut out: Vec<String> = ["AXTitle", "AXDescription"].iter().filter_map(|a| text(element, a)).collect();
    out.push(words_under(element));
    out.retain(|l| !l.trim().is_empty());
    out
}

/// One page in document order, and the element of every control in it (same order).
fn walk(area: &Element) -> (Vec<Piece>, Vec<Element>) {
    let mut pieces = Vec::new();
    let mut controls = Vec::new();
    let mut stack: Vec<(Element, usize, Option<String>)> = children(area).into_iter().rev().map(|c| (c, 1, None)).collect();
    let mut nodes = 0;
    while let Some((el, depth, region)) = stack.pop() {
        nodes += 1;
        if nodes > MAX_NODES {
            break;
        }
        let role = text(&el, "AXRole").unwrap_or_default();
        let region = text(&el, "AXSubrole").filter(|s| s.starts_with("AXLandmark")).or(region);
        let mut descend = true;
        match role.as_str() {
            // A frame inside the page (an ad, an embed) is another page.
            "AXWebArea" => descend = false,
            "AXStaticText" => {
                if let Some(v) = text(&el, "AXValue").filter(|v| !v.trim().is_empty()) {
                    pieces.push(Piece { block: Block::Text(v), region: region.clone() });
                }
                descend = false;
            }
            "AXHeading" => {
                let level = attribute(&el, "AXValue").and_then(|v| v.downcast::<CFNumber>()).and_then(|n| n.to_i64())
                    .filter(|n| (1..=6).contains(n)).unwrap_or(0) as u8;
                let words = text(&el, "AXTitle").filter(|t| !t.trim().is_empty()).unwrap_or_else(|| words_under(&el));
                pieces.push(Piece { block: Block::Heading(level, words), region: region.clone() });
                // A link inside a heading still counts as a link.
                for link in links_under(&el) {
                    pieces.push(Piece { block: Block::Control { labels: labels(&link), url: text(&link, "AXURL") },
                        region: region.clone() });
                    controls.push(link);
                }
                descend = false;
            }
            "AXLink" => {
                pieces.push(Piece { block: Block::Control { labels: labels(&el), url: text(&el, "AXURL") },
                    region: region.clone() });
                controls.push(el.clone());
            }
            "AXButton" | "AXDisclosureTriangle" => {
                pieces.push(Piece { block: Block::Control { labels: labels(&el), url: None }, region: region.clone() });
                controls.push(el.clone());
                descend = false;
            }
            _ => {}
        }
        if descend && depth < MAX_DEPTH {
            for child in children(&el).into_iter().rev() {
                stack.push((child, depth + 1, region.clone()));
            }
        }
    }
    (pieces, controls)
}

fn links_under(element: &Element) -> Vec<Element> {
    let mut out = Vec::new();
    let mut stack = children(element);
    stack.reverse();
    let mut seen = 0;
    while let Some(el) = stack.pop() {
        seen += 1;
        if seen > 2_000 {
            break;
        }
        if text(&el, "AXRole").as_deref() == Some("AXLink") {
            out.push(el);
            continue;
        }
        let mut kids = children(&el);
        kids.reverse();
        stack.extend(kids);
    }
    out
}

/// Every `AXWebArea` that is a window's page (not a frame inside one), with its address.
fn web_areas(app: &Element) -> Vec<(Element, String)> {
    let mut out = Vec::new();
    let mut stack: Vec<(Element, usize)> = children(app).into_iter().map(|c| (c, 0)).collect();
    let mut seen = 0;
    while let Some((el, depth)) = stack.pop() {
        seen += 1;
        if seen > 20_000 {
            break;
        }
        if text(&el, "AXRole").as_deref() == Some("AXWebArea") {
            out.push((el.clone(), text(&el, "AXURL").unwrap_or_default()));
            continue;
        }
        if depth < 60 {
            stack.extend(children(&el).into_iter().map(|c| (c, depth + 1)));
        }
    }
    out
}

/// The running app with this bundle identifier, by `NSRunningApplication`.
fn pid_of(bundle_id: &str) -> Option<i32> {
    objc2::rc::autoreleasepool(|_| {
        let class = AnyClass::get(c"NSRunningApplication")?;
        let id = CFString::new(bundle_id);
        // SAFETY: documented read-only class and instance messages; a CFString is toll-free
        // bridged to NSString, and the array and its first object are autoreleased.
        unsafe {
            let list: *mut AnyObject = msg_send![class, runningApplicationsWithBundleIdentifier: id.as_concrete_TypeRef() as *mut AnyObject];
            if list.is_null() {
                return None;
            }
            let first: *mut AnyObject = msg_send![list, firstObject];
            if first.is_null() {
                return None;
            }
            let pid: i32 = msg_send![first, processIdentifier];
            (pid > 0).then_some(pid)
        }
    })
}

/// Whether the element is a panel the browser lays over a window: a dialog or a sheet. Never
/// the window's tab bar and never its page.
///
/// Measured in the guest walks of 2026-11-13 (Chrome 157, Brave): on a page in another
/// language than the browser's, Chrome shows "Translate this page?" as a window of its own
/// (`AXWindow`, subrole `AXUnknown`) and again inside the browser window (an `AXGroup` with the
/// subrole `AXApplicationAlertDialog`), each holding an `AXTabGroup` of two `AXTabButton`s,
/// "German" and "English". Counted as tabs, they made every such page unreadable: no tab could
/// be told to be the reader's.
fn is_overlay(element: &Element, role: &str) -> bool {
    role == "AXSheet" || (role == "AXGroup" && matches!(text(element, "AXSubrole").as_deref(),
        Some("AXApplicationAlertDialog" | "AXApplicationDialog" | "AXDialog" | "AXSystemDialog")))
}

/// The window's tab buttons: `AXRadioButton`s with the subrole `AXTabButton`, or inside an
/// `AXTabGroup`, never inside a web page (a page's own tab list is the page's) and never inside
/// a panel laid over the window ([`is_overlay`]). Measured in the
/// guest (walk-59ad5d5270c7, Safari): the tab bar is an `AXGroup` ("Tab bar, 13 tabs"), each tab
/// an `AXRadioButton`/`AXTabButton` holding one `AXButton` (its close button, "Close") and an
/// image, while Safari's `AXTabGroup` holds the page.
pub(crate) fn tab_buttons(window: &Element) -> Vec<Element> {
    let mut out = Vec::new();
    let mut stack: Vec<(Element, usize, bool)> = children(window).into_iter().rev().map(|c| (c, 1, false)).collect();
    let mut nodes = 0;
    while let Some((el, depth, in_tab_group)) = stack.pop() {
        nodes += 1;
        if nodes > MAX_CHROME_NODES {
            break;
        }
        let role = text(&el, "AXRole").unwrap_or_default();
        match role.as_str() {
            "AXWebArea" => continue,
            "AXRadioButton" if in_tab_group || text(&el, "AXSubrole").as_deref() == Some("AXTabButton") => {
                out.push(el);
                continue;
            }
            _ if is_overlay(&el, &role) => continue,
            _ => {}
        }
        if depth < 30 {
            let in_tab_group = in_tab_group || role == "AXTabGroup";
            for child in children(&el).into_iter().rev() {
                stack.push((child, depth + 1, in_tab_group));
            }
        }
    }
    out
}

/// The page a window shows: its first `AXWebArea` at a web address, or else its first
/// `AXWebArea` (a page still on its way, a start page). A frame inside a page is not walked, and
/// neither is a panel laid over the window ([`is_overlay`]): a browser's own panels can be web
/// pages too, at an address of the browser's own.
pub(crate) fn window_area(window: &Element) -> Option<Element> {
    let mut stack: Vec<(Element, usize)> = children(window).into_iter().map(|c| (c, 1)).collect();
    let mut nodes = 0;
    let mut first = None;
    while let Some((el, depth)) = stack.pop() {
        nodes += 1;
        if nodes > MAX_CHROME_NODES {
            break;
        }
        let role = text(&el, "AXRole").unwrap_or_default();
        if role == "AXWebArea" {
            if text(&el, "AXURL").is_some_and(|url| url.starts_with("http")) {
                return Some(el);
            }
            first.get_or_insert(el);
            continue;
        }
        if depth < 30 && !is_overlay(&el, &role) {
            stack.extend(children(&el).into_iter().map(|c| (c, depth + 1)));
        }
    }
    first
}

/// The address of the page a window shows.
fn window_url(window: &Element) -> String {
    window_area(window).and_then(|area| text(&area, "AXURL")).unwrap_or_default()
}

/// The app's browser windows, or `None` when they cannot be read: its standard windows
/// (`AXStandardWindow`), never a bubble or a dialog the browser shows as a window of its own
/// ([`is_overlay`]'s measurement). An app that lists no standard window at all is taken as it is.
pub(crate) fn windows_of(app: &Element) -> Option<Vec<Element>> {
    let windows = attribute(app, "AXWindows")?.downcast::<CFArray<*const c_void>>()?;
    // SAFETY: each item is a live element the array holds; the get rule retains it.
    let all: Vec<Element> = windows.iter().filter(|w| !w.is_null()).map(|w| unsafe { CFType::wrap_under_get_rule(*w) }).collect();
    let standard: Vec<Element> = all.iter().filter(|w| text(w, "AXSubrole").as_deref() == Some("AXStandardWindow")).cloned().collect();
    Some(if standard.is_empty() { all } else { standard })
}

pub(crate) fn is_selected(tab: &Element) -> bool {
    let Some(value) = attribute(tab, "AXValue") else { return false };
    if let Some(n) = value.downcast::<CFNumber>() {
        return n.to_i64() == Some(1);
    }
    value.downcast::<CFBoolean>().map(bool::from).unwrap_or(false)
}

/// A tab's close button: its child (or grandchild) button whose subrole is `AXCloseButton`, or
/// its only button. None when there are several and none says it closes: nothing is guessed.
fn close_button(tab: &Element) -> Option<Element> {
    let mut buttons = Vec::new();
    for child in children(tab) {
        for el in std::iter::once(child.clone()).chain(children(&child)) {
            if text(&el, "AXRole").as_deref() == Some("AXButton") {
                buttons.push(el);
            }
        }
    }
    if let Some(close) = buttons.iter().find(|b| text(b, "AXSubrole").as_deref() == Some("AXCloseButton")) {
        return Some(close.clone());
    }
    (buttons.len() == 1).then(|| buttons.remove(0))
}

fn press_element(element: &Element) -> bool {
    let action = CFString::from_static_string("AXPress");
    // SAFETY: a live element and a CFString action name.
    unsafe { AXUIElementPerformAction(element.as_CFTypeRef(), action.as_CFTypeRef()) == 0 }
}

impl MacBrowser {
    /// The number of `element`: where it sits in `seen`, added at the end when it is new.
    /// The tab or window element numbered `id`, when one was read.
    pub(crate) fn element_of(&self, id: u64) -> Option<Element> {
        self.seen.lock().unwrap_or_else(|e| e.into_inner()).get(id as usize).cloned()
    }

    pub(crate) fn id_of(&self, element: &Element) -> u64 {
        let mut seen = self.seen.lock().unwrap_or_else(|e| e.into_inner());
        // CFType's equality is CFEqual, which compares two Accessibility elements by the process
        // and the element they name.
        if let Some(n) = seen.iter().position(|e| e == element) {
            return n as u64;
        }
        seen.push(element.clone());
        (seen.len() - 1) as u64
    }
}

pub(crate) fn app_element(app: &BrowserApp) -> Option<Element> {
    let pid = pid_of(&app.bundle_id)?;
    // SAFETY: AXUIElementCreateApplication returns a +1 element, wrapped once.
    let element = unsafe { CFType::wrap_under_create_rule(AXUIElementCreateApplication(pid)) };
    // A busy browser must not hang the tool: each Accessibility message waits 3 s at most.
    unsafe { AXUIElementSetMessagingTimeout(element.as_CFTypeRef(), 3.0) };
    Some(element)
}

fn describe(url: &CFURL) -> Option<BrowserApp> {
    let path = url.to_path()?;
    let bundle = CFBundle::new(url.clone())?;
    let info: CFDictionary<CFString, CFType> = bundle.info_dictionary();
    let field = |key: &'static str| info.find(CFString::from_static_string(key))
        .and_then(|value| value.downcast::<CFString>()).map(|s| s.to_string()).filter(|s| !s.trim().is_empty());
    let bundle_id = field("CFBundleIdentifier")?;
    let name = field("CFBundleDisplayName").or_else(|| field("CFBundleName"))
        .or_else(|| path.file_stem().map(|s| s.to_string_lossy().into_owned()))?;
    Some(BrowserApp { bundle_id, name })
}

impl BrowserHost for MacBrowser {
    fn trusted(&self) -> bool {
        take_in_notices();
        // SAFETY: no arguments.
        unsafe { AXIsProcessTrusted() }
    }

    fn ask_for_permission(&self) {
        crate::dictation_app::mac::prompt_accessibility();
    }

    fn default_browser(&self) -> Option<BrowserApp> {
        let address = CFString::from_static_string("https://www.linkedin.com/");
        // SAFETY: both calls follow the Create rule; a null result is "none", checked first.
        unsafe {
            let url = CFURLCreateWithString(std::ptr::null(), address.as_CFTypeRef(), std::ptr::null());
            if url.is_null() {
                return None;
            }
            let url = CFURL::wrap_under_create_rule(url);
            let app = LSCopyDefaultApplicationURLForURL(url.as_concrete_TypeRef(), ROLES_ALL, std::ptr::null_mut());
            if app.is_null() {
                return None;
            }
            describe(&CFURL::wrap_under_create_rule(app))
        }
    }

    fn open(&self, url: &str, app: &BrowserApp) -> Result<(), String> {
        // The core accepted the address (`http`/`https` only), so `open` cannot read it as an option.
        let status = std::process::Command::new("/usr/bin/open").args(["-g", "-b", &app.bundle_id, url]).status()
            .map_err(|e| e.to_string())?;
        if status.success() { Ok(()) } else { Err(format!("open exited with {status}")) }
    }

    fn pages(&self, app: &BrowserApp) -> Vec<Page> {
        let Some(element) = app_element(app) else { return Vec::new() };
        web_areas(&element).into_iter().map(|(area, url)| Page { url, pieces: walk(&area).0 }).collect()
    }

    fn addresses(&self, app: &BrowserApp) -> Vec<String> {
        let Some(element) = app_element(app) else { return Vec::new() };
        web_areas(&element).into_iter().map(|(_, url)| url).collect()
    }

    fn press(&self, app: &BrowserApp, url: &str, controls: &[usize]) -> usize {
        let Some(element) = app_element(app) else { return 0 };
        let Some((area, _)) = web_areas(&element).into_iter().find(|(_, u)| u == url) else { return 0 };
        let (_, elements) = walk(&area);
        let action = CFString::from_static_string("AXPress");
        controls.iter().filter_map(|n| elements.get(*n))
            // SAFETY: a live element and a CFString action name.
            .filter(|el| unsafe { AXUIElementPerformAction(el.as_CFTypeRef(), action.as_CFTypeRef()) } == 0)
            .count()
    }

    fn tabs(&self, app: &BrowserApp) -> Option<Vec<Tab>> {
        let Some(element) = app_element(app) else { return Some(Vec::new()) };
        let windows = windows_of(&element)?;
        let mut out = Vec::new();
        for window in windows {
            let url = window_url(&window);
            let buttons = tab_buttons(&window);
            if buttons.is_empty() {
                out.push(Tab { id: self.id_of(&window), selected: true, url });
                continue;
            }
            for button in buttons {
                let selected = is_selected(&button);
                out.push(Tab { id: self.id_of(&button), selected, url: if selected { url.clone() } else { String::new() } });
            }
        }
        Some(out)
    }

    fn close_tab(&self, _: &BrowserApp, id: u64) -> bool {
        let Some(element) = self.seen.lock().unwrap_or_else(|e| e.into_inner()).get(id as usize).cloned() else { return false };
        match text(&element, "AXRole").as_deref() {
            Some("AXWindow") => attribute(&element, "AXCloseButton")
                .filter(|b| b.type_of() == element.type_of()).is_some_and(|b| press_element(&b)),
            Some("AXRadioButton") => close_button(&element).is_some_and(|b| press_element(&b)),
            // Gone, or no longer a tab: nothing to close.
            _ => false,
        }
    }

    fn set_tree_switch(&self, app: &BrowserApp, on: bool) -> Switch {
        let Some(element) = app_element(app) else { return Switch::NotRunning };
        let was = attribute(&element, "AXEnhancedUserInterface").and_then(|v| v.downcast::<CFBoolean>()).map(bool::from);
        let name = CFString::from_static_string("AXEnhancedUserInterface");
        let value = if on { CFBoolean::true_value() } else { CFBoolean::false_value() };
        // SAFETY: a live element, a CFString name and a CFBoolean. Chrome answers -25208 (not
        // implemented) and builds its tree all the same (measured 2026-11-10), so the code
        // returned is not a verdict.
        unsafe { AXUIElementSetAttributeValue(element.as_CFTypeRef(), name.as_CFTypeRef(), value.as_CFTypeRef()) };
        Switch::Set { was }
    }

    fn sleep(&self, how_long: Duration) {
        std::thread::sleep(how_long);
    }

    fn now(&self) -> Instant {
        Instant::now()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Launch Services names a default browser for an `https:` address on any Mac with one; the
    /// question opens nothing and needs no permission.
    #[test]
    fn the_default_browser_is_named_by_its_bundle_identifier() {
        let app = MacBrowser::default().default_browser().expect("this Mac names no default browser");
        assert!(app.bundle_id.contains('.'), "{app:?}");
        assert!(!app.name.trim().is_empty(), "{app:?}");
    }

    /// A permission given while the reader runs is seen only when macOS's notice is taken in
    /// from the run loop ([`take_in_notices`]). A grant cannot be made in a test, so a signaled
    /// source stands for the notice: it runs when, and only when, the question turns the loop. (A
    /// timer that is due does not do: the kernel sends its message a moment after it is set, and a
    /// turn of zero seconds on a busy Mac is over before.)
    #[test]
    fn asking_for_the_permission_takes_in_what_macos_has_sent_this_process() {
        use core_foundation::runloop::{kCFRunLoopDefaultMode, CFRunLoop, CFRunLoopSource, CFRunLoopSourceContext,
            CFRunLoopSourceCreate, CFRunLoopSourceSignal};
        use std::sync::atomic::{AtomicBool, Ordering};
        extern "C" fn told(info: *const c_void) {
            // SAFETY: `info` is the flag below, alive until the source is gone.
            unsafe { &*(info as *const AtomicBool) }.store(true, Ordering::SeqCst);
        }
        let flag = AtomicBool::new(false);
        let mut context = CFRunLoopSourceContext { version: 0, info: &flag as *const _ as *mut c_void, retain: None,
            release: None, copyDescription: None, equal: None, hash: None, schedule: None, cancel: None, perform: told };
        // SAFETY: documented CoreFoundation calls on a source made here, and a constant it exports.
        let (notice, mode) = unsafe {
            let notice = CFRunLoopSource::wrap_under_create_rule(CFRunLoopSourceCreate(std::ptr::null(), 0, &mut context));
            CFRunLoopSourceSignal(notice.as_concrete_TypeRef());
            (notice, kCFRunLoopDefaultMode)
        };
        CFRunLoop::get_current().add_source(&notice, mode);
        MacBrowser::default().trusted();
        CFRunLoop::get_current().remove_source(&notice, mode);
        assert!(flag.load(Ordering::SeqCst), "the notice was never taken in, so a grant would stay unseen");
    }

    /// A browser that is not running has no page, no tab, nothing to press or close and no
    /// switch to set, and nothing is started to find that out.
    #[test]
    fn a_browser_that_is_not_running_answers_nothing_and_is_not_started() {
        let absent = BrowserApp { bundle_id: "com.richos.no-such-browser".into(), name: "None".into() };
        let host = MacBrowser::default();
        assert!(host.pages(&absent).is_empty());
        assert_eq!(host.press(&absent, "https://www.linkedin.com/in/x/", &[0]), 0);
        assert_eq!(host.set_tree_switch(&absent, true), Switch::NotRunning);
        assert_eq!(host.tabs(&absent), Some(Vec::new()));
        assert!(!host.close_tab(&absent, 0), "a tab never read is never closed");
        assert_eq!(pid_of("com.richos.no-such-browser"), None);
    }
}
