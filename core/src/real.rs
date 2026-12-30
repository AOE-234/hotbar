//! What the screen worker, the sound worker and the guard ask of the real Mac. No decisions here: tests swap this file for `pretend`.
use crate::{audio, ddc, ffi::*};
use std::sync::{atomic::{AtomicBool, Ordering::SeqCst}, mpsc::{Receiver, RecvTimeoutError}};
use std::{ffi::c_void, io::Write, os::unix::process::CommandExt, path::Path, process::{Child, Command}, thread, time::{Duration, Instant}};

pub fn listed() -> Vec<u32> {
    let (mut a, mut n) = ([0u32; 16], 0);
    if unsafe { CGGetOnlineDisplayList(16, a.as_mut_ptr(), &mut n) } != 0 { return vec![]; }
    a[..(n as usize).min(16)].to_vec()
}
pub fn builtin(d: u32) -> bool { unsafe { CGDisplayIsBuiltin(d) != 0 } }
pub fn active(d: u32) -> bool { unsafe { CGDisplayIsActive(d) != 0 } }
pub fn maker(d: u32) -> u32 { unsafe { CGDisplayVendorNumber(d) } }
pub fn model(d: u32) -> u32 { unsafe { CGDisplayModelNumber(d) } }
pub fn has_place(d: u32) -> bool { ddc::place(d).is_some_and(|p| !p.is_empty()) }
/// The Mac's own screen, even while it is turned off.
pub fn find_mac_screen() -> u32 {
    let (mut a, mut n) = ([0u32; 16], 0);
    if let Some(f) = all_displays() && unsafe { f(16, a.as_mut_ptr(), &mut n) } == 0 {
        return a[..(n as usize).min(16)].iter().copied().find(|d| builtin(*d)).unwrap_or(0);
    }
    0
}
pub fn set_enabled(d: u32, on: bool) -> Result<(), String> {
    let to = if on { "on" } else { "off" };
    let f = display_enable().ok_or_else(|| format!("This version of macOS no longer lets Hotbar turn the Mac's screen {to}."))?;
    unsafe {
        let mut c = std::ptr::null();
        let r = CGBeginDisplayConfiguration(&mut c);
        if r != 0 { return Err(format!("macOS refused to turn the Mac's screen {to}. ({r})")); }
        let r = f(c, d, on);
        if r != 0 { CGCancelDisplayConfiguration(c); return Err(format!("macOS refused to turn the Mac's screen {to}. ({r})")); }
        match CGCompleteDisplayConfiguration(c, 1) { 0 => Ok(()), r => Err(format!("macOS could not turn the Mac's screen {to}. ({r})")) }
    }
}
pub fn restore_layout() { unsafe { CGRestorePermanentDisplayConfiguration() } }
pub fn lid_shut() -> bool {
    unsafe {
        let e = IOServiceGetMatchingService(0, IOServiceMatching(c"IOPMrootDomain".as_ptr()));
        if e == 0 { return false; }
        let v = Cf::own(IORegistryEntryCreateCFProperty(e, Cf::str("AppleClamshellState").raw(), std::ptr::null(), 0));
        IOObjectRelease(e);
        v.is_some_and(|v| v.raw() == kCFBooleanTrue)
    }
}

pub use crate::ddc::Monitor;
pub fn controls(d: u32) -> Option<Monitor> { Monitor::open(d) }
/// Darkens the picture itself: `f` is the signal for white, 0 to 1.
pub fn dim(d: u32, f: f32) { unsafe { CGSetDisplayTransferByFormula(d, 0.0, f, 1.0, 0.0, f, 1.0, 0.0, f, 1.0) }; }
pub fn undim() { unsafe { CGDisplayRestoreColorSyncSettings() } }
pub fn brightness(d: u32) -> Option<f32> {
    let mut v = -1f32;
    (unsafe { get_brightness()?(d, &mut v) } == 0 && v >= 0.0).then_some(v)
}
pub fn set_brightness(d: u32, v: f32) { if let Some(f) = crate::ffi::set_brightness() { unsafe { f(d, v) }; } }
/// Light of the Mac's own screen, 0 to 1.
pub fn light(d: u32) -> f32 {
    let mut v = 0f32;
    if let Some(f) = get_linear_brightness() { unsafe { f(d, &mut v) }; }
    v
}

/// A line in "Hotbar screens.log", so that a rescue that fails leaves a reason. Trouble with the file is ignored: nothing here may stop a rescue.
pub fn log(what: &str) {
    if let Some(home) = std::env::var_os("HOME") { add_line(&Path::new(&home).join("Library/Logs/Hotbar screens.log"), what); }
}
fn add_line(file: &Path, what: &str) {
    // The app and the guard both write here, so each line goes to the end in one piece. One older file is kept.
    if std::fs::metadata(file).is_ok_and(|m| m.len() > 1_000_000) { let _ = std::fs::rename(file, file.with_extension("old.log")); }
    let line = format!("{} [{}] {what}\n", clock(), std::process::id());
    let _ = std::fs::OpenOptions::new().create(true).append(true).open(file).and_then(|mut f| f.write_all(line.as_bytes()));
}
unsafe extern "C" {
    fn localtime_r(t: *const i64, out: *mut [u64; 7]) -> *mut c_void;
    fn strftime(out: *mut u8, max: usize, how: *const std::ffi::c_char, t: *const [u64; 7]) -> usize;
}
fn clock() -> String {
    let now = std::time::UNIX_EPOCH.elapsed().unwrap_or_default();
    let (mut t, mut b) = ([0u64; 7], [0u8; 32]);
    let n = unsafe { localtime_r(&(now.as_secs() as i64), &mut t); strftime(b.as_mut_ptr(), b.len(), c"%Y-%m-%d %H:%M:%S".as_ptr(), &t) };
    format!("{}.{:03}", String::from_utf8_lossy(&b[..n]), now.subsec_millis())
}

pub fn now() -> Instant { Instant::now() }
pub fn sleep(d: Duration) { thread::sleep(d); }
/// The next message, or a timeout once `until` has come.
pub fn wait<T>(rx: &Receiver<T>, until: Option<Instant>) -> Result<T, RecvTimeoutError> {
    match until {
        Some(t) => rx.recv_timeout(t.saturating_duration_since(now())),
        None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
    }
}

pub use crate::audio::{Session, rate, target};
/// Calls `f` whenever this about a sound device changes, until told to stop.
pub fn listen(dev: u32, what: u32, f: AudioListener, on: bool) {
    let a = audio::global(what);
    unsafe { if on { AudioObjectAddPropertyListener(dev, &a, f, std::ptr::null_mut()) } else { AudioObjectRemovePropertyListener(dev, &a, f, std::ptr::null_mut()) } };
}

pub type Guard = Child;
pub fn start_guard(d: u32) -> Result<Guard, String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    spawn_deaf(&mut guard_command(&exe, d)).map_err(|e| e.to_string())
}
/// In a group of its own, or whatever ends the app would end the guard with it.
fn guard_command(exe: &Path, d: u32) -> Command {
    let mut c = Command::new(exe);
    c.arg("--guard").arg(std::process::id().to_string()).arg(d.to_string()).process_group(0);
    c
}
/// A program that ends all of the user's other programs must not end the guard either: SIGHUP, SIGINT and SIGTERM never reach it, from its first moment.
/// A new program keeps what is blocked in the thread that starts it. Nothing may run between copying this program and starting the new one
/// (`pre_exec`): macOS then ended the copy now and then, because other threads were busy.
fn spawn_deaf(c: &mut Command) -> std::io::Result<Child> {
    let (deaf, mut was) = ([1, 2, 15].iter().fold(0u32, |m, s| m | 1 << (s - 1)), 0u32);
    unsafe { pthread_sigmask(1, &deaf, &mut was) };      // 1: block these too
    let child = c.spawn();
    unsafe { pthread_sigmask(3, &was, std::ptr::null_mut()) };      // 3: as it was
    child
}
pub fn guard_alive(g: &mut Guard) -> bool { matches!(g.try_wait(), Ok(None)) }
pub fn stop_guard(mut g: Guard) { let _ = g.kill(); let _ = g.wait(); }

unsafe extern "C" { fn getppid() -> i32; fn _exit(code: i32) -> !; fn pthread_sigmask(how: i32, new: *const u32, old: *mut u32) -> i32; }
/// Ends the app at once with an error, so the login item starts it again. The usual way out is only safe on the main thread.
pub fn end_app() -> ! { unsafe { _exit(1) } }
pub fn parent() -> i32 { unsafe { getppid() } }
static MOVED: AtomicBool = AtomicBool::new(false);
extern "C" fn moved(_: u32, _: u32, _: *mut c_void) { MOVED.store(true, SeqCst); }
pub fn watch_screens() { unsafe { CGDisplayRegisterReconfigurationCallback(moved, std::ptr::null_mut()) }; }
/// One round of the guard. No screen news was ever seen to arrive here; it works by asking again.
pub fn guard_round() {
    unsafe { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, 0) };
    sleep(Duration::from_millis(100));
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Copying this busy program first is what macOS sometimes ended. The direct way copies nothing, so nobody is told of a copy.
    #[test]
    fn the_guard_starts_without_a_copy_of_the_app() {
        unsafe extern "C" { fn pthread_atfork(before: Option<extern "C" fn()>, parent: Option<extern "C" fn()>, child: Option<extern "C" fn()>) -> i32; }
        static COPIED: AtomicBool = AtomicBool::new(false);
        extern "C" fn copied() { COPIED.store(true, SeqCst); }
        assert_eq!(unsafe { pthread_atfork(Some(copied), None, None) }, 0);
        stop_guard(spawn_deaf(guard_command(Path::new("/usr/bin/yes"), 1).stdout(std::process::Stdio::null())).unwrap());
        assert!(!COPIED.load(SeqCst));
    }
    #[test]
    fn the_guard_does_not_end_together_with_the_app() {
        unsafe extern "C" { fn getpgid(pid: i32) -> i32; }
        // "yes" takes any words and runs until it is stopped.
        let mut c = spawn_deaf(guard_command(Path::new("/usr/bin/yes"), 1).stdout(std::process::Stdio::null())).unwrap();
        let group = unsafe { getpgid(c.id() as i32) };
        let _ = c.kill();
        let _ = c.wait();
        assert_eq!(group, c.id() as i32);
    }
    #[test]
    fn the_guard_outlives_signals_from_its_first_moment() {
        unsafe extern "C" { fn kill(pid: i32, number: i32) -> i32; }
        for s in [1, 2, 15] {
            let mut c = spawn_deaf(guard_command(Path::new("/usr/bin/yes"), 1).stdout(std::process::Stdio::null())).unwrap();
            assert_eq!(unsafe { kill(c.id() as i32, s) }, 0);
            sleep(Duration::from_millis(100));
            let alive = guard_alive(&mut c);
            stop_guard(c);
            assert!(alive, "signal {s} ended the guard");
        }
    }
    #[test]
    fn the_log_adds_lines_and_never_grows_without_end() {
        let dir = std::env::temp_dir().join(format!("hotbar-log-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("Hotbar screens.log");
        add_line(&file, "one");
        add_line(&file, "two");
        let text = std::fs::read_to_string(&file).unwrap();
        assert!(text.lines().count() == 2 && text.starts_with("20") && text.ends_with("] two\n"), "{text}");
        std::fs::write(&file, vec![b'x'; 1_000_001]).unwrap();
        for _ in 0..3 { add_line(&file, "after"); }
        assert_eq!(std::fs::read_to_string(&file).unwrap().lines().count(), 3);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);
        add_line(&dir.join("no such folder/x.log"), "nobody hears this");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
