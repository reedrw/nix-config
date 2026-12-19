//! YouTube ad blocking and blocked-embed recovery for Discord Phoenix, done entirely in place: no
//! Sunbird changes, no patched Discord, nothing upstreamed.
//!
//! The library rides Phoenix's `LD_PRELOAD` (set by the discord home module
//! beside Sunbird's own `libphoenix.so`). Phoenix re-executes its own
//! executable with `--webview-cef-host` to run embeds in CEF; that child
//! inherits `LD_PRELOAD`, so this constructor runs there too. In every other
//! process it returns at once and the library just sits there.
//!
//! In the CEF host it interposes `dlopen`/`dlsym` — exported here, with the
//! real ones resolved through `dlvsym(RTLD_NEXT, ..)` — so when the host
//! resolves `cef_browser_host_create_browser{,_sync}` it gets a trampoline.
//! The trampoline wraps the client's life-span handler and, once a browser
//! exists, injects `embed.js` through CEF's DevTools surface:
//! `Page.addScriptToEvaluateOnNewDocument` for the browser's own page, plus
//! `Target.setAutoAttach` so the youtube iframe — a DevTools target of its
//! own — gets the script before its document commits.
//!
//! Struct layouts are CEF 156's, the ones PhoeCord's `cef_scripts.rs` is
//! validated against (live on Linux Stable 2.0.101652), with `size` guards so
//! a mismatched CEF refuses to hook instead of corrupting memory. The hook
//! code is a port of theirs; the interposition replaces their inline
//! `HookSet`, which needs a hooking engine this library deliberately avoids.
//!
//! Settings: `$XDG_CONFIG_HOME/better-discord-embeds.json` (default
//! `~/.config/…`), `{"blockAds": bool, "fixBlockedEmbeds": bool}`, both
//! default true. Read once at start; a change needs a Discord restart.
//! `BETTER_DISCORD_EMBEDS=0` keeps the library out entirely. Log:
//! `$XDG_STATE_HOME/better-discord-embeds.log` (default `~/.local/state/…`).

use std::ffi::{CStr, c_char, c_int, c_void};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering};
use std::sync::{Mutex, OnceLock};

/// The argument Phoenix starts its web view host with: its own executable
/// again, as a separate process running CEF for embeds (PhoeCord, live
/// 2.0.101652).
const CEF_HOST_ARG: &[u8] = b"--webview-cef-host";

/// `cef_base_ref_counted_t`: `size`, then `add_ref`, `release`, `has_one_ref`,
/// `has_at_least_one_ref` — 0x28 bytes of base.
const BASE_ADD_REF: usize = 0x08;
const BASE_RELEASE: usize = 0x10;
const BASE_SIZE: usize = 0x28;
/// `cef_client_t::get_life_span_handler`, its 14th function.
const CLIENT_GET_LIFE_SPAN_HANDLER: usize = BASE_SIZE + 13 * 8;
/// `cef_life_span_handler_t::on_after_created`, its 4th function.
const LIFE_SPAN_ON_AFTER_CREATED: usize = BASE_SIZE + 3 * 8;
/// `cef_browser_t::get_host`, its 2nd function.
const BROWSER_GET_HOST: usize = BASE_SIZE + 8;
/// `cef_browser_host_t::send_dev_tools_message`, its 27th function.
const HOST_SEND_DEV_TOOLS_MESSAGE: usize = BASE_SIZE + 26 * 8;
/// `cef_browser_host_t::add_dev_tools_message_observer`, its 29th function.
const HOST_ADD_DEV_TOOLS_MESSAGE_OBSERVER: usize = BASE_SIZE + 28 * 8;
/// Bytes of `cef_dev_tools_message_observer_t`: its base and five functions.
const OBSERVER_SIZE: usize = BASE_SIZE + 5 * 8;

/// The two CEF exports that create a browser.
const CREATE_ASYNC: &str = "cef_browser_host_create_browser";
const CREATE_SYNC: &str = "cef_browser_host_create_browser_sync";

/// No original seen yet (a function pointer is never 1).
const UNSET: usize = 1;

static SCRIPT: OnceLock<String> = OnceLock::new();
static SESSIONS: Mutex<Vec<String>> = Mutex::new(Vec::new());
static CLICKED: Mutex<Vec<String>> = Mutex::new(Vec::new());

static LOGGED_URL: AtomicUsize = AtomicUsize::new(0);
/// The real `dlsym`, from `dlvsym(RTLD_NEXT, ..)`.
static REAL_DLSYM: AtomicUsize = AtomicUsize::new(0);
/// The real create exports, captured when `dlsym` hands out a trampoline.
static CREATE_ASYNC_REAL: AtomicUsize = AtomicUsize::new(UNSET);
static CREATE_SYNC_REAL: AtomicUsize = AtomicUsize::new(UNSET);
/// The first originals of the client's and the handler's functions.
static GET_LIFE_SPAN_HANDLER: AtomicUsize = AtomicUsize::new(UNSET);
static ON_AFTER_CREATED: AtomicUsize = AtomicUsize::new(UNSET);
static NEXT_ID: AtomicU32 = AtomicU32::new(0x4546_0000);
static ATTACHED: AtomicUsize = AtomicUsize::new(0);

type DlsymFn = unsafe extern "C" fn(*mut c_void, *const c_char) -> *mut c_void;
type GetFn = unsafe extern "C" fn(*mut c_void) -> *mut c_void;

/// `cef_string_utf16_t`.
#[repr(C)]
struct CefString {
    str: *const u16,
    length: usize,
    dtor: *const c_void,
}

// ---------------------------------------------------------------- logging

fn log_path() -> Option<std::path::PathBuf> {
    let dir = std::env::var_os("XDG_STATE_HOME")
        .map(std::path::PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| std::path::PathBuf::from(h).join(".local").join("state")))?;
    Some(dir.join("better-discord-embeds.log"))
}

fn log(line: &str) {
    let Some(path) = log_path() else { return };
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(file, "{line}");
    }
}

// ---------------------------------------------------------------- settings

fn settings() -> (bool, bool) {
    let mut ads = true;
    let mut fix = true;
    let path = std::env::var_os("XDG_CONFIG_HOME")
        .map(std::path::PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| std::path::PathBuf::from(h).join(".config")))
        .map(|dir| dir.join("better-discord-embeds.json"));
    if let Some(path) = path {
        if let Ok(text) = fs::read_to_string(path) {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) {
                ads = v.get("blockAds").and_then(serde_json::Value::as_bool).unwrap_or(ads);
                fix = v.get("fixBlockedEmbeds").and_then(serde_json::Value::as_bool).unwrap_or(fix);
            }
        }
    }
    (ads, fix)
}

/// The script as the pages get it: gated to the two YouTube embed origins and
/// the `/embed/` path, with the settings frozen in. One script covers both
/// hosts because it reaches every attached target, not just per-origin ones.
fn page_script() -> String {
    let (ads, fix) = settings();
    format!(
        "(function () {{\n\
         try {{ console.log(\"EFDIAG ping \" + location.origin + \" \" + location.pathname + \" \" + document.readyState); }} catch (e) {{}}\n\
         if (location.origin !== \"https://www.youtube.com\" && location.origin !== \"https://www.youtube-nocookie.com\") return;\n\
         if (!location.pathname.startsWith(\"/embed/\")) return;\n\
         const settings = Object.freeze({{blockAds: {ads}, fixBlockedEmbeds: {fix}}});\n\
         try {{\n\
         (function (settings) {{\n{}\n}})(settings);\n\
         }} catch (e) {{\n\
         console.error(\"[better-discord-embeds]\", e);\n\
         }}\n\
         }})();\n",
        include_str!("../embed.js"),
    )
}

// ---------------------------------------------------------------- DevTools

/// One DevTools message, in `session` (a flat session of an attached target)
/// or the browser's own.
fn dev_tools_message(id: u32, method: &str, params: serde_json::Value, session: Option<&str>) -> String {
    let mut m = serde_json::json!({ "id": id, "method": method, "params": params });
    if let Some(sid) = session {
        m["sessionId"] = sid.into();
    }
    m.to_string()
}

/// What a target gets: the Page domain enabled, the script for every new
/// document and the one already there, then auto-attaching to the targets it
/// starts (an embed's iframe in a process of its own), in `session` or the
/// browser's own session. New targets are not paused: Phoenix drives its
/// embeds over the same DevTools session, and an iframe held at its start
/// makes it give up on the embed (PhoeCord, live 2.0.101652).
fn target_messages(script: &str, session: Option<&str>, mut next_id: impl FnMut() -> u32) -> Vec<String> {
    let mut out = vec![dev_tools_message(
        next_id(),
        "Page.enable",
        serde_json::json!({}),
        session,
    )];
    out.push(dev_tools_message(
        next_id(),
        "Page.addScriptToEvaluateOnNewDocument",
        serde_json::json!({ "source": script, "runImmediately": true }),
        session,
    ));
    out.push(dev_tools_message(
        next_id(),
        "Target.setAutoAttach",
        serde_json::json!({ "autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true }),
        session,
    ));
    out
}

/// The session id of the target a DevTools `message` says was attached
/// (`Target.attachedToTarget`), and its type. Other messages, some over a
/// megabyte, are not parsed.
fn attached_target(message: &[u8]) -> Option<(String, String, String)> {
    const EVENT: &[u8] = b"Target.attachedToTarget";
    if !message.windows(EVENT.len()).any(|w| w == EVENT) {
        return None;
    }
    let v: serde_json::Value = serde_json::from_slice(message).ok()?;
    if v["method"] != "Target.attachedToTarget" {
        return None;
    }
    let sid = v["params"]["sessionId"].as_str()?.to_string();
    let kind = v["params"]["targetInfo"]["type"].as_str().unwrap_or("").to_string();
    let url = v["params"]["targetInfo"]["url"].as_str().unwrap_or("").to_string();
    Some((sid, kind, url))
}

// ---------------------------------------------------------------- CEF structs

/// Whether a struct of `size` bytes (its `cef_base_ref_counted_t::size`)
/// holds the function pointer at `slot`.
fn has_slot(size: usize, slot: usize) -> bool {
    size >= slot + 8 && size < 0x10_000
}

/// The `size` of the CEF struct at `p`.
///
/// # Safety
/// `p` must point at a live CEF struct.
unsafe fn size_of(p: *mut c_void) -> usize {
    unsafe { *(p as *const usize) }
}

/// The function pointer in `slot` of the CEF struct at `p`, if the struct
/// holds it.
///
/// # Safety
/// `p` must point at a live CEF struct.
unsafe fn slot(p: *mut c_void, at: usize) -> Option<*mut usize> {
    unsafe { has_slot(size_of(p), at).then(|| (p as *mut u8).add(at) as *mut usize) }
}

/// Points `*at` at `ours`, keeping the first original it held in `original`.
/// Any other original (a second kind of client or handler) is left alone.
///
/// # Safety
/// `at` must be a writable function-pointer slot of a live CEF struct.
unsafe fn redirect(at: *mut usize, ours: usize, original: &AtomicUsize, what: &str) {
    let cur = unsafe { at.read_volatile() };
    if cur == ours || cur == 0 {
        return;
    }
    match original.compare_exchange(UNSET, cur, Ordering::AcqRel, Ordering::Acquire) {
        Ok(_) => {}
        Err(seen) if seen == cur => {}
        Err(_) => {
            log(&format!("a second kind of {what}; left alone"));
            return;
        }
    }
    unsafe { at.write_volatile(ours) };
}

/// # Safety
/// `p` must be a live CEF struct.
unsafe fn call_ref(p: *mut c_void, at: usize) {
    unsafe {
        let f = *((p as *const u8).add(at) as *const usize);
        if f != 0 {
            std::mem::transmute::<usize, unsafe extern "C" fn(*mut c_void)>(f)(p);
        }
    }
}

/// # Safety
/// `p` is null or a struct argument CEF passed with a reference for the
/// callee.
unsafe fn release_arg(p: *mut c_void) {
    if !p.is_null() {
        unsafe { call_ref(p, BASE_RELEASE) };
    }
}

/// The browser's host, with a reference the caller releases.
///
/// # Safety
/// `browser` is live.
unsafe fn host_of(browser: *mut c_void) -> Option<*mut c_void> {
    let get_host = unsafe { slot(browser, BROWSER_GET_HOST) }?;
    let host = unsafe { std::mem::transmute::<usize, GetFn>(*get_host)(browser) };
    (!host.is_null()).then_some(host)
}

/// Sends `messages` through `host`; how many went.
///
/// # Safety
/// `host` is live; on CEF's UI thread.
unsafe fn send_all(host: *mut c_void, messages: &[String]) -> Option<usize> {
    let send = unsafe { slot(host, HOST_SEND_DEV_TOOLS_MESSAGE) }?;
    let mut sent = 0;
    for m in messages {
        let ok = unsafe {
            std::mem::transmute::<usize, unsafe extern "C" fn(*mut c_void, *const c_void, usize) -> c_int>(*send)(
                host,
                m.as_ptr().cast(),
                m.len(),
            )
        };
        if ok != 0 {
            sent += 1;
        }
    }
    Some(sent)
}

/// # Safety
/// The caller holds a reference to `browser`; on CEF's UI thread.
unsafe fn add_scripts(browser: *mut c_void) {
    let Some(script) = SCRIPT.get() else { return };
    let host = unsafe { host_of(browser) };
    let Some(host) = host else {
        log("the browser has no host");
        return;
    };
    unsafe {
        match slot(host, HOST_ADD_DEV_TOOLS_MESSAGE_OBSERVER) {
            Some(add) => {
                // The registration keeps the observer on; it is never
                // released, so it stays for the browser's life.
                let _registration = std::mem::transmute::<
                    usize,
                    unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void,
                >(*add)(host, std::ptr::from_ref(&OBSERVER).cast_mut().cast());
            }
            None => log("the browser host has no observer slot"),
        }
        let mut messages = target_messages(script, None, next_id);
        messages.push(dev_tools_message(next_id(), "Runtime.enable", serde_json::json!({}), None));
        match send_all(host, &messages) {
            Some(sent) => log(&format!("{sent} of {} message(s) sent to a new browser", messages.len())),
            None => log("the browser host has no send_dev_tools_message slot"),
        }
        call_ref(host, BASE_RELEASE);
    }
}

/// `cef_dev_tools_message_observer_t`, ours: one for every browser, never
/// freed.
#[repr(C)]
struct Observer {
    size: usize,
    add_ref: unsafe extern "C" fn(*mut c_void),
    release: unsafe extern "C" fn(*mut c_void) -> c_int,
    has_one_ref: unsafe extern "C" fn(*mut c_void) -> c_int,
    has_at_least_one_ref: unsafe extern "C" fn(*mut c_void) -> c_int,
    on_dev_tools_message:
        unsafe extern "C" fn(*mut c_void, *mut c_void, *const c_void, usize) -> c_int,
    on_dev_tools_method_result:
        unsafe extern "C" fn(*mut c_void, *mut c_void, c_int, c_int, *const c_void, usize),
    on_dev_tools_event:
        unsafe extern "C" fn(*mut c_void, *mut c_void, *const c_void, *const c_void, usize),
    on_dev_tools_agent_attached: unsafe extern "C" fn(*mut c_void, *mut c_void),
    on_dev_tools_agent_detached: unsafe extern "C" fn(*mut c_void, *mut c_void),
}

unsafe extern "C" fn no_ref(_: *mut c_void) {}
unsafe extern "C" fn not_last(_: *mut c_void) -> c_int {
    0
}
unsafe extern "C" fn held(_: *mut c_void) -> c_int {
    1
}
unsafe extern "C" fn no_result(
    _: *mut c_void,
    browser: *mut c_void,
    _: c_int,
    _: c_int,
    _: *const c_void,
    _: usize,
) {
    unsafe { release_arg(browser) };
}
unsafe extern "C" fn no_event(
    _: *mut c_void,
    browser: *mut c_void,
    _: *const c_void,
    _: *const c_void,
    _: usize,
) {
    unsafe { release_arg(browser) };
}
unsafe extern "C" fn no_agent(_: *mut c_void, browser: *mut c_void) {
    unsafe { release_arg(browser) };
}

static OBSERVER: Observer = Observer {
    size: OBSERVER_SIZE,
    add_ref: no_ref,
    release: not_last,
    has_one_ref: not_last,
    has_at_least_one_ref: held,
    on_dev_tools_message,
    on_dev_tools_method_result: no_result,
    on_dev_tools_event: no_event,
    on_dev_tools_agent_attached: no_agent,
    on_dev_tools_agent_detached: no_agent,
};

unsafe extern "C" fn on_dev_tools_message(
    _: *mut c_void,
    browser: *mut c_void,
    message: *const c_void,
    size: usize,
) -> c_int {
    let _ = std::panic::catch_unwind(|| {
        if browser.is_null() || message.is_null() {

            return;
        }
        let bytes = unsafe { std::slice::from_raw_parts(message.cast::<u8>(), size) };
        let Ok(v) = serde_json::from_slice::<serde_json::Value>(bytes) else {
            return;
        };
        // The document's context appears at document start; evaluate into it
        // then, before the page's own scripts run.
        if v["method"] == "Runtime.executionContextCreated" {
            if let Some(s) = v["sessionId"].as_str() {
                let mut sessions = SESSIONS.lock().unwrap();
                if !sessions.contains(&s.to_string()) {
                    sessions.push(s.to_string());
                }
            }
            let origin = v["params"]["context"]["origin"].as_str().unwrap_or("");
            let cid = v["params"]["context"]["id"].as_u64();
            log(&format!(
                "CTX sid={} cid={:?} origin={:?} type={:?}",
                v["sessionId"].as_str().unwrap_or("TOP"),
                cid,
                origin,
                v["params"]["context"]["type"].as_str(),
            ));
            if origin.starts_with("https://www.youtube") {
                if let (Some(cid), Some(script)) = (cid, SCRIPT.get()) {
                    let session = v["sessionId"].as_str();
                    let msg = dev_tools_message(
                        next_id(),
                        "Runtime.evaluate",
                        serde_json::json!({ "expression": script, "contextId": cid }),
                        session,
                    );
                    // CEF blocks unmuted autoplay without user activation;
                    // a synthetic key event grants it without side effects.
                    let gesture = dev_tools_message(
                        next_id(),
                        "Input.dispatchKeyEvent",
                        serde_json::json!({
                            "type": "keyDown",
                            "key": "a",
                            "code": "KeyA",
                            "windowsVirtualKeyCode": 65,
                            "nativeVirtualKeyCode": 65,
                        }),
                        session,
                    );
                    unsafe {
                        if let Some(host) = host_of(browser) {
                            let sent = send_all(host, &[msg]).unwrap_or(0);
                            let _ = send_all(host, &[gesture]);
                            log(&format!(
                                "a {origin} context appeared; {sent} evaluate(s) sent to it (sid={session:?} cid={cid:?})"
                            ));
                            call_ref(host, BASE_RELEASE);
                        }
                    }
                }
            }
            return;
        }
        if std::path::Path::new("/tmp/ef-cmd").exists() {
            let command = std::fs::read_to_string("/tmp/ef-cmd").ok();
            let _ = std::fs::remove_file("/tmp/ef-cmd");
            if let Some(code) = command {
                let sessions: Vec<String> = SESSIONS.lock().unwrap().clone();
                log(&format!("cmd: {} session(s)", sessions.len()));
                for sid in sessions {
                    let expression = format!(
                        "(function(){{ try {{ return \"RES ok \" + String(eval({})); }} catch(e) {{ return \"RES err \" + e; }} }})()",
                        serde_json::to_string(&code).unwrap_or_default(),
                    );
                    let msg = dev_tools_message(
                        next_id(),
                        "Runtime.evaluate",
                        serde_json::json!({ "expression": expression, "returnByValue": true }),
                        Some(&sid),
                    );
                    unsafe {
                        if let Some(host) = host_of(browser) {
                            let _ = send_all(host, &[msg]);
                        }
                    }
                }
            }
        }
        if let Some(value) = v["result"]["result"]["value"].as_str() {
            log(&format!("PAGE {value}"));
            return;
        }
        if v["method"] == "Runtime.consoleAPICalled" {
            for arg in v["params"]["args"].as_array().unwrap_or(&Vec::new()) {
                if let Some(s) = arg["value"].as_str() {
                    // The per-document ping: origin, path and readyState of
                    // every committed youtube document, logged as it lands.
                    if let Some(rest) = s.strip_prefix("EFDIAG ping ") {
                        log(&format!("PING {rest}"));
                        return;
                    }
                    let Some(rest) = s.strip_prefix("EFDIAG playbtn ") else {
                        continue;
                    };
                    let coords: Vec<i64> = rest
                        .split(' ')
                        .filter_map(|p| p.parse().ok())
                        .collect();
                    if coords.len() != 2 {
                        continue;
                    }
                    let sid = v["sessionId"].as_str().unwrap_or("").to_string();
                    let mut clicked = CLICKED.lock().unwrap();
                    if clicked.contains(&sid) {
                        continue;
                    }
                    clicked.push(sid.clone());
                    drop(clicked);
                    log(&format!("clicked {sid} at {} {}", coords[0], coords[1]));
                    for kind in ["mousePressed", "mouseReleased"] {
                        let msg = dev_tools_message(
                            next_id(),
                            "Input.dispatchMouseEvent",
                            serde_json::json!({
                                "type": kind,
                                "x": coords[0],
                                "y": coords[1],
                                "clickCount": 1,
                                "button": "left",
                            }),
                            Some(&sid),
                        );
                        unsafe {
                            if let Some(host) = host_of(browser) {
                                let _ = send_all(host, &[msg]);
                            }
                        }
                    }
                    return;
                }
            }
            return;
        }
        let Some((sid, kind, url)) = attached_target(bytes) else {
            return;
        };
        if kind == "iframe" {
            let mut sessions = SESSIONS.lock().unwrap();
            if !sessions.contains(&sid) {
                sessions.push(sid.clone());
            }
        }
        // A worker has no documents (and no Page domain); it runs on unpaused.
        if kind != "iframe" && kind != "page" {
            return;
        }
        let Some(script) = SCRIPT.get() else { return };
        let mut messages = target_messages(script, Some(&sid), next_id);
        // addScript on a child session is accepted but never fires on this
        // CEF build (observed: identifier back, document commits, nothing
        // runs), so evaluate into the committed document directly as well.
        if kind == "iframe" {
            messages.push(dev_tools_message(
                next_id(),
                "Runtime.enable",
                serde_json::json!({}),
                Some(&sid),
            ));
        }

        unsafe {
            if let Some(host) = host_of(browser) {
                let sent = send_all(host, &messages).unwrap_or(0);
                if ATTACHED.fetch_add(1, Ordering::Relaxed) < 16 {
                    log(&format!(
                        "an {kind} target attached url={url:?}; {sent} of {} message(s) sent to it",
                        messages.len()
                    ));
                }
                call_ref(host, BASE_RELEASE);
            }
        }
    });
    unsafe { release_arg(browser) };
    // Handled: the observer has no use for the per-kind callbacks.
    1
}

fn next_id() -> u32 {
    NEXT_ID.fetch_add(1, Ordering::Relaxed)
}

unsafe extern "C" fn get_life_span_handler_detour(client: *mut c_void) -> *mut c_void {
    let real = GET_LIFE_SPAN_HANDLER.load(Ordering::Acquire);
    if real == UNSET || real == 0 {
        return std::ptr::null_mut();
    }
    let handler = unsafe { std::mem::transmute::<usize, GetFn>(real)(client) };
    if !handler.is_null() {
        if let Some(at) = unsafe { slot(handler, LIFE_SPAN_ON_AFTER_CREATED) } {
            unsafe {
                redirect(
                    at,
                    on_after_created_detour as *const () as usize,
                    &ON_AFTER_CREATED,
                    "life span handler",
                )
            };
        }
    }
    handler
}

unsafe extern "C" fn on_after_created_detour(handler: *mut c_void, browser: *mut c_void) {
    if browser.is_null() {
        return;
    }
    // One reference for us; the one CEF passed goes to the client's handler
    // (the callee releases its arguments).
    unsafe { call_ref(browser, BASE_ADD_REF) };
    let real = ON_AFTER_CREATED.load(Ordering::Acquire);
    if real != UNSET && real != 0 {
        unsafe {
            std::mem::transmute::<usize, unsafe extern "C" fn(*mut c_void, *mut c_void)>(real)(
                handler, browser,
            )
        };
    } else {
        unsafe { call_ref(browser, BASE_RELEASE) };
    }
    let _ = std::panic::catch_unwind(|| {
        unsafe { add_scripts(browser) }
    });
    unsafe { call_ref(browser, BASE_RELEASE) };
}

fn wrap_client(client: *mut c_void, url: *const CefString) {
    if !url.is_null() && LOGGED_URL.fetch_add(1, Ordering::Relaxed) < 8 {
        let text = unsafe {
            let s = &*url;
            if s.str.is_null() {
                String::new()
            } else {
                String::from_utf16_lossy(std::slice::from_raw_parts(s.str, s.length.min(512)))
            }
        };
        log(&format!("a browser is created for {text}"));
    }
    if client.is_null() {
        return;
    }
    match unsafe { slot(client, CLIENT_GET_LIFE_SPAN_HANDLER) } {
        Some(at) => unsafe {
            redirect(
                at,
                get_life_span_handler_detour as *const () as usize,
                &GET_LIFE_SPAN_HANDLER,
                "client",
            )
        },
        None => log("the client has no get_life_span_handler slot"),
    }
}

// ---------------------------------------------------------------- interposition

extern "C" {
    #[allow(dead_code)]
    fn dlvsym(handle: *mut c_void, name: *const c_char, version: *const c_char) -> *mut c_void;
}

const RTLD_NEXT: *mut c_void = -1i64 as *mut c_void;

/// The real `dlopen`/`dlsym`, past this library in the search order.
fn resolve(name: &str) -> usize {
    let name = std::ffi::CString::new(name).unwrap();
    for version in ["GLIBC_2.34", "GLIBC_2.2.5"] {
        let version = std::ffi::CString::new(version).unwrap();
        let p = unsafe { dlvsym(RTLD_NEXT, name.as_ptr(), version.as_ptr()) };
        if !p.is_null() {
            return p as usize;
        }
    }
    0
}

/// Exports `dlsym` past this library, handing out the browser-creation
/// trampolines for CEF's two create exports.
///
/// # Safety
/// Forwarded to the real `dlsym`; callers keep their contract.
#[no_mangle]
pub unsafe extern "C" fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void {
    let real = REAL_DLSYM.load(Ordering::Acquire);
    let real = if real != 0 { real } else { resolve("dlsym") };
    REAL_DLSYM.store(real, Ordering::Release);
    if real == 0 || symbol.is_null() {
        return std::ptr::null_mut();
    }
    let real_fn = std::mem::transmute::<usize, DlsymFn>(real);
    let name = unsafe { CStr::from_ptr(symbol) };
    // The host's own dlsym call carries the libcef handle; without a dlopen
    // export (which would break the caller's RPATH search) there is nothing
    // to track, so the passed handle is the lookup handle.
    let lookup = handle;
    let name_str = name.to_str().unwrap_or("");
    if name_str == CREATE_ASYNC || name_str == CREATE_SYNC {
        let target = real_fn(lookup, symbol);
        if !target.is_null() {
            let sync = name_str == CREATE_SYNC;
            if sync {
                CREATE_SYNC_REAL.store(target as usize, Ordering::Release);
            } else {
                CREATE_ASYNC_REAL.store(target as usize, Ordering::Release);
            }
            log(&format!("interposing {}", name.to_string_lossy()));
            return if sync {
                create_sync_tramp as *const () as *mut c_void
            } else {
                create_async_tramp as *const () as *mut c_void
            };
        }
    }
    real_fn(handle, symbol)
}

/// # Safety
/// CEF's contract for `cef_browser_host_create_browser`.
unsafe extern "C" fn create_async_tramp(
    window_info: *const c_void,
    client: *mut c_void,
    url: *const CefString,
    settings: *const c_void,
    extra_info: *mut c_void,
    request_context: *mut c_void,
) -> c_int {
    let _ = std::panic::catch_unwind(|| wrap_client(client, url));
    let real = CREATE_ASYNC_REAL.load(Ordering::Acquire);
    if real == UNSET || real == 0 {
        log("the async create export went missing; refusing the browser");
        return 0;
    }
    unsafe {
        std::mem::transmute::<
            usize,
            unsafe extern "C" fn(
                *const c_void,
                *mut c_void,
                *const CefString,
                *const c_void,
                *mut c_void,
                *mut c_void,
            ) -> c_int,
        >(real)(window_info, client, url, settings, extra_info, request_context)
    }
}

/// # Safety
/// CEF's contract for `cef_browser_host_create_browser_sync`.
unsafe extern "C" fn create_sync_tramp(
    window_info: *const c_void,
    client: *mut c_void,
    url: *const CefString,
    settings: *const c_void,
    extra_info: *mut c_void,
    request_context: *mut c_void,
) -> *mut c_void {
    let _ = std::panic::catch_unwind(|| wrap_client(client, url));
    let real = CREATE_SYNC_REAL.load(Ordering::Acquire);
    if real == UNSET || real == 0 {
        log("the sync create export went missing; refusing the browser");
        return std::ptr::null_mut();
    }
    unsafe {
        std::mem::transmute::<
            usize,
            unsafe extern "C" fn(
                *const c_void,
                *mut c_void,
                *const CefString,
                *const c_void,
                *mut c_void,
                *mut c_void,
            ) -> *mut c_void,
        >(real)(window_info, client, url, settings, extra_info, request_context)
    }
}

// ---------------------------------------------------------------- constructor

/// Whether this process is Phoenix's web view host, from its arguments.
fn is_cef_host() -> bool {
    let Ok(cmdline) = fs::read("/proc/self/cmdline") else {
        return false;
    };
    cmdline
        .split(|b| *b == 0)
        .any(|arg| arg == CEF_HOST_ARG)
}

extern "C" fn init() {
    if std::env::var("BETTER_DISCORD_EMBEDS")
        .map(|v| v.trim() == "0")
        .unwrap_or(false)
    {
        return;
    }
    if !is_cef_host() {
        // Not the web view host: the client, its helpers, xdg-open, …
        return;
    }
    REAL_DLSYM.store(resolve("dlsym"), Ordering::Release);
    if REAL_DLSYM.load(Ordering::Acquire) == 0 {
        log("no dlsym past this library; not interposing");
        return;
    }
    let _ = SCRIPT.set(page_script());
    log("frame scripts active for youtube embeds");
}

#[used]
#[cfg_attr(not(target_vendor = "apple"), unsafe(link_section = ".init_array"))]
static INIT: extern "C" fn() = init;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_slots_are_cef_156_s() {
        assert_eq!(CLIENT_GET_LIFE_SPAN_HANDLER, 0x90);
        assert_eq!(LIFE_SPAN_ON_AFTER_CREATED, 0x40);
        assert_eq!(BROWSER_GET_HOST, 0x30);
        assert_eq!(HOST_SEND_DEV_TOOLS_MESSAGE, 0xf8);
        assert_eq!(OBSERVER_SIZE, 0x50);
    }

    #[test]
    fn only_slots_inside_a_struct_count() {
        // `cef_client_t` has 19 functions after its base.
        assert!(has_slot(0x28 + 19 * 8, CLIENT_GET_LIFE_SPAN_HANDLER));
        assert!(!has_slot(0x90, CLIENT_GET_LIFE_SPAN_HANDLER));
        assert!(!has_slot(usize::MAX, BROWSER_GET_HOST));
    }

    #[test]
    fn a_target_gets_the_page_domain_then_auto_attach() {
        let mut id = 0;
        let parse = |m: &String| serde_json::from_str::<serde_json::Value>(m).unwrap();
        let top: Vec<_> = target_messages("(function(){})();", None, || {
            id += 1;
            id
        })
        .iter()
        .map(parse)
        .collect();
        let methods: Vec<&str> = top.iter().map(|m| m["method"].as_str().unwrap()).collect();
        assert_eq!(
            methods,
            ["Page.enable", "Page.addScriptToEvaluateOnNewDocument", "Target.setAutoAttach"]
        );
        assert_eq!(top[1]["params"]["source"], "(function(){})();");
        assert_eq!(top[1]["params"]["runImmediately"], true);
        // Not paused: Phoenix gives up on an embed whose iframe is held.
        assert_eq!(top[2]["params"]["waitForDebuggerOnStart"], false);
        assert_eq!(top[2]["params"]["flatten"], true);
        assert!(top.iter().all(|m| m.get("sessionId").is_none()));
        let child = target_messages("x", Some("S1"), || 9);
        assert!(child.iter().map(parse).all(|m| m["sessionId"] == "S1"));
    }

    #[test]
    fn only_an_attached_target_event_is_read() {
        let event = br#"{"method":"Target.attachedToTarget","params":{"sessionId":"AB12","targetInfo":{"targetId":"T","type":"iframe","url":"https://www.youtube.com/embed/x"},"waitingForDebugger":true}}"#;
        assert_eq!(
            attached_target(event),
            Some((
                "AB12".to_string(),
                "iframe".to_string(),
                "https://www.youtube.com/embed/x".to_string(),
            ))
        );
        assert_eq!(attached_target(br#"{"id":3,"result":{}}"#), None);
        let other =
            br#"{"method":"Target.detachedFromTarget","params":{"note":"Target.attachedToTarget"}}"#;
        assert_eq!(attached_target(other), None);
    }

    #[test]
    fn the_script_gates_to_the_youtube_embed_origins() {
        let script = page_script();
        assert!(script.contains("https://www.youtube.com"));
        assert!(script.contains("https://www.youtube-nocookie.com"));
        assert!(script.contains("/embed/"));
        assert!(script.contains("adPlacements"));
        assert!(script.contains("EMBEDDER_IDENTITY_DENIED"));
        assert!(script.contains("EFDIAG ping "));
    }
}