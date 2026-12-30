//! Engine behind Hotbar: the Mac's screen, brightness, the Dell's power and volume. Windows, games, stay awake and sound routing are in Swift.
mod ffi; mod rules;
#[cfg_attr(test, allow(dead_code))] mod audio;
#[cfg_attr(test, allow(dead_code))] mod ddc;
#[cfg_attr(test, allow(dead_code, unused_imports))] mod real;
#[cfg(test)] mod pretend;
#[cfg(test)] mod tests;
#[cfg(not(test))] use real as mac;
#[cfg(test)] use pretend as mac;
use ffi::*;
use mac::{builtin, find_mac_screen, lid_shut, set_enabled};
use rules::Act;
use std::collections::HashMap;
use std::ffi::{CStr, c_char, c_void};
use std::sync::{Mutex, MutexGuard, OnceLock, mpsc::{Receiver, RecvTimeoutError, Sender, channel}};
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::{panic::{AssertUnwindSafe, catch_unwind}, thread, time::{Duration, Instant}};

// ---- Shared with Swift; keep in step with app/core.h ----
#[repr(C)] #[derive(Clone, Copy, Default)]
pub struct DCDisplay { pub id: u32, pub builtin: bool, pub adjustable: bool, pub brightness: f32, pub nits: f32 }
#[repr(C)] #[derive(Clone, Copy)]
pub struct DCState {
    pub displays: [DCDisplay; 8], pub count: u32,
    pub only_external: bool, pub mac_screen_off: bool, pub has_external: bool, pub monitor_off: bool,
    pub volume_ready: bool, pub muted: bool, pub volume: f32, pub quietest: f32, pub loudest: f32, pub loudest_ready: bool, pub note: [c_char; 128],
}
pub type Callback = extern "C" fn(kind: u32, display: u32, value: f32, nits: f32);
const BRIGHTNESS: u32 = 1;
const VOLUME: u32 = 2;
const CHANGED: u32 = 3;

struct Inner { s: DCState, dell_note: String, sound_note: String }
const START: Inner = Inner {
    s: DCState { displays: [DCDisplay { id: 0, builtin: false, adjustable: false, brightness: 0.0, nits: 0.0 }; 8], count: 0, only_external: false, mac_screen_off: false, has_external: false, monitor_off: false, volume_ready: false, muted: false, volume: 0.5, quietest: 0.59, loudest: 15.0, loudest_ready: false, note: [0; 128] },
    dell_note: String::new(), sound_note: String::new() };
static STATE: Mutex<Inner> = Mutex::new(START);
fn state() -> MutexGuard<'static, Inner> { STATE.lock().unwrap_or_else(|e| e.into_inner()) }
static CALLBACK: OnceLock<Callback> = OnceLock::new();
fn tell(kind: u32, display: u32, value: f32, nits: f32) { if let Some(f) = CALLBACK.get() { f(kind, display, value, nits) } }

enum Screen { Refresh, Step(u32, f32), Set(u32, f32), Power(bool), OnlyExternal(bool), Quit(Sender<()>) }
enum Sound { Refresh, Rebuild, Restarted, Step(f32), Set(f32), Mute, Quietest(f32), Loudest(f32), Speaker, TakeOver(bool), Quit(Sender<()>) }
static SCREEN: OnceLock<Sender<Screen>> = OnceLock::new();
static SOUND: OnceLock<Sender<Sound>> = OnceLock::new();
fn screen(m: Screen) { if let Some(t) = SCREEN.get() { let _ = t.send(m); } }
#[cfg(test)] fn sound(m: Sound) { mac::pass_sound(m) }
#[cfg(not(test))] fn sound(m: Sound) { if let Some(t) = SOUND.get() { let _ = t.send(m); } }

// ---- Settings: one "name=value" per line ----
#[derive(Default)]
struct Settings { path: String, map: HashMap<String, String>, unsaved: bool }
static SETTINGS: OnceLock<Mutex<Settings>> = OnceLock::new();
fn settings() -> MutexGuard<'static, Settings> { SETTINGS.get_or_init(Default::default).lock().unwrap_or_else(|e| e.into_inner()) }
fn get<T: std::str::FromStr>(k: &str) -> Option<T> { settings().map.get(k)?.parse().ok() }
fn put(k: &str, v: impl ToString) {
    // On the pretend Mac only one thread runs at a time, so a lock that is taken is taken by this one.
    #[cfg(test)]
    assert!(!matches!(STATE.try_lock(), Err(std::sync::TryLockError::WouldBlock)), "saving {k} while the keys wait");
    let (mut s, v) = (settings(), v.to_string());
    if s.map.insert(k.into(), v.clone()) == Some(v) && !s.unsaved || s.path.is_empty() { return; }
    let mut lines: Vec<_> = s.map.iter().map(|(k, v)| format!("{k}={v}\n")).collect();
    lines.sort();
    let tmp = format!("{}.new", s.path);
    s.unsaved = std::fs::write(&tmp, lines.concat()).and_then(|_| std::fs::rename(&tmp, &s.path)).is_err();
    if s.unsaved { mac::log("could not save settings"); }
}

// ---- Screens ----
fn online() -> Vec<u32> {
    // Without this, unplugging the last monitor looks like nothing happened and the Mac's screen stays off.
    mac::listed().into_iter().filter(|d| rules::real_screen(builtin(*d), mac::maker(*d))).collect()
}
fn externals() -> usize { mac::listed().into_iter().filter(|d| mac::active(*d) && rules::counts(builtin(*d), mac::maker(*d), mac::has_place(*d))).count() }
fn showing() -> bool { online().iter().any(|d| builtin(*d)) }
/// Every request leaves a line, written afterwards so that it can never hold one up.
fn switch(d: u32, on: bool) -> Result<(), String> {
    let r = set_enabled(d, on);
    mac::log(&format!("asked for the Mac's screen {}: {}", if on { "on" } else { "off" }, r.as_ref().err().map_or("ok", |e| e)));
    r
}
/// Asks until the Mac's screen is really back. With the lid shut it cannot come back yet.
/// `layout_at` is when the saved layout was last tried.
fn bring_back(d: u32, layout_at: &mut Option<Instant>) -> bool {
    for _ in 0..5 {
        if lid_shut() { return online().contains(&d); }
        // Asks even if it still shows: a slow switch-off may be on its way. So only a request that was accepted counts.
        let asked = switch(d, true);
        mac::sleep(Duration::from_millis(400));
        if asked.is_ok() && online().contains(&d) { mac::log("the Mac's screen is on"); return true; }
    }
    if online().contains(&d) { return true; }
    // Last resort: the layout macOS saved. Nobody has seen it help yet, and it can rearrange the screens, so not too often.
    if lid_shut() || layout_at.is_some_and(|t| mac::now() - t < Duration::from_secs(30)) { return false; }
    *layout_at = Some(mac::now());
    mac::restore_layout();
    mac::log("asked for the saved screen layout");
    mac::sleep(Duration::from_millis(800));
    let back = online().contains(&d);
    mac::log(if back { "the Mac's screen is on" } else { "the Mac's screen is still off" });
    back
}

struct Known { id: u32, monitor: Option<mac::Monitor>, level: f32, max: u16, read_at: Instant }
#[derive(Default)]
struct Screens {
    known: Vec<Known>, mac: u32, limiter: rules::Limiter, guards: rules::Limiter,
    /// We asked for the Mac's screen to be off, and have not seen it back since.
    off: bool,
    /// Kept a little longer than `off` when a switch-off failed, because it may still happen.
    guard: Option<mac::Guard>,
    /// When it was last asked to stay on after such a failure, and still showed.
    back: Option<Instant>,
    layout_at: Option<Instant>,
}

impl Screens {
    fn nits(k: &Known) -> f32 {
        // 600 is macOS's own limit for the Mac's screen (BLNitsCap 39321600 / 65536, read with ioreg). The bar's number is near, not exact.
        if k.monitor.is_none() { mac::light(k.id) * 600.0 } else { rules::monitor_nits(k.level) }
    }
    fn publish(&self) {
        // Ask macOS first, then take the lock: the key thread needs it too, and typing would wait.
        let ext = externals();
        let rows: Vec<_> = self.known.iter().take(8).map(|k| DCDisplay { id: k.id, builtin: builtin(k.id), adjustable: k.monitor.is_some() || builtin(k.id), brightness: k.level, nits: Self::nits(k) }).collect();
        {
            let mut g = state();
            g.s.count = rows.len() as u32;
            g.s.displays[..rows.len()].copy_from_slice(&rows);
            g.s.mac_screen_off = self.off;
            g.s.has_external = ext > 0;
        }
        tell(CHANGED, 0, 0.0, 0.0);
    }
    fn read(k: &mut Known) {
        if let Some(m) = &k.monitor {
            if let Some((v, max)) = m.read(ddc::BRIGHTNESS) && max > 0 {
                k.max = max;
                k.level = rules::join(v as f32 / max as f32, get("dim"));
            }
        } else if builtin(k.id) && let Some(v) = mac::brightness(k.id) { k.level = v; }
        k.read_at = mac::now();
    }
    fn refresh(&mut self) {
        let ids = online();
        self.known.retain(|k| ids.contains(&k.id));
        if self.mac == 0 && !ids.iter().any(|d| builtin(*d)) {
            // Started while the screen was already off, for example after a crash.
            self.mac = find_mac_screen();
            // With the lid shut and nothing asked of us, it is simply closed.
            let want = state().s.only_external;
            self.off = self.mac != 0 && (want || !lid_shut());
        }
        for id in ids {
            if builtin(id) { self.mac = id; self.off = false; }
            match self.known.iter_mut().find(|k| k.id == id) {
                Some(k) => {
                    if k.monitor.is_none() && !builtin(id) {
                        k.monitor = mac::controls(id);
                        if k.monitor.is_some() { state().s.monitor_off = false; sound(Sound::Speaker); }   // it appeared before it could answer
                    }
                    Self::read(k);
                    if k.monitor.is_some() && k.level < 0.5 { Self::dim(k); } // macOS forgets this after sleep
                }
                None => {
                    let monitor = if builtin(id) { None } else { mac::controls(id) };
                    let mut k = Known { id, monitor, level: 1.0, max: 100, read_at: mac::now() };
                    Self::read(&mut k);
                    if k.monitor.is_some() {
                        state().s.monitor_off = false;      // a monitor that appears is on, whatever was asked before
                        if k.level < 0.5 { Self::dim(&k); }
                    }
                    self.known.push(k);
                }
            }
        }
        self.settle();
        self.publish();
    }
    /// Puts the Mac's screen where it should be.
    fn settle(&mut self) {
        let want = state().s.only_external;
        let showing = showing();
        match rules::screen(want, externals(), showing, self.ours(), lid_shut()) {
            Act::Leave => {
                if !showing && self.ours() {
                    // Off on purpose, or found already off after a crash: keep a guard on it.
                    self.off = true;
                    if let Err(e) = self.ensure_guard() { self.give_up(e); }
                } else if showing && self.guard.is_some() {
                    match self.back {
                        None => self.mac_on(),
                        Some(t) if mac::now() - t >= Duration::from_secs(12) => self.stop_guard(),
                        _ => {}
                    }
                }
            }
            Act::TurnOn if self.mac != 0 => { self.off = true; self.mac_on(); }
            Act::TurnOff if self.mac != 0 => {
                if !self.limiter.allow(mac::now()) { self.give_up("Something keeps turning the Mac screen on, so Hotbar stopped turning it off.".into()); }
                else if let Err(e) = self.mac_off() { self.give_up(e); }
            }
            _ => {}
        }
    }
    /// Leaves the Mac's screen on, and tells the user why.
    fn give_up(&mut self, why: String) {
        state().s.only_external = false;
        state().dell_note.clone_from(&why);
        self.mac_on();
        mac::log(&why);
    }
    fn guarded(&mut self) -> bool { self.guard.as_mut().is_some_and(mac::guard_alive) }
    fn ours(&self) -> bool { self.off || self.guard.is_some() }
    fn stop_guard(&mut self) { if let Some(g) = self.guard.take() { mac::stop_guard(g); } }
    fn ensure_guard(&mut self) -> Result<(), String> {
        // The guard must be running first. It brings the screen back if this app dies.
        if self.guarded() { return Ok(()); }
        let failed = "Safety guard did not start, so the screen stays on.";
        // One that keeps dying is no guard.
        if !self.guards.allow(mac::now()) { return Err(failed.into()); }
        let mut g = mac::start_guard(self.mac).map_err(|e| { mac::log(&format!("safety guard: {e}")); failed.to_string() })?;
        mac::sleep(Duration::from_millis(300));
        if !mac::guard_alive(&mut g) { return Err(failed.into()); }
        self.guard = Some(g);
        Ok(())
    }
    fn mac_off(&mut self) -> Result<(), String> {
        self.ensure_guard()?;
        // Before the call: it may report an error and still happen.
        (self.off, self.back) = (true, None);
        switch(self.mac, false)?;
        for _ in 0..10 {
            mac::sleep(Duration::from_millis(200));
            if !online().contains(&self.mac) {
                self.known.retain(|k| k.id != self.mac);
                state().dell_note.clear();
                return if externals() > 0 { Ok(()) } else { Err("The other screen went away.".into()) };
            }
        }
        Err("The Mac screen did not turn off.".into())
    }
    fn mac_on(&mut self) {
        if self.ours() {
            let gone = !online().contains(&self.mac);
            // With the lid shut it cannot come back yet, so keep the guard and try again on the next change.
            if !bring_back(self.mac, &mut self.layout_at) { return; }
            self.off = false;
            if gone { self.stop_guard(); } else { self.back = Some(mac::now()); }
        }
        let mac = self.mac;
        if mac != 0 && online().contains(&mac) && !self.known.iter().any(|k| k.id == mac) {
            let mut k = Known { id: mac, monitor: None, level: 1.0, max: 100, read_at: mac::now() };
            Self::read(&mut k);
            self.known.push(k);
        }
    }
    fn dim(k: &Known) {
        let f = rules::signal(rules::split(k.level).1);
        mac::dim(k.id, f);
    }
    fn change(&mut self, id: u32, show: bool, to: impl Fn(f32) -> f32) {
        let Some(k) = self.known.iter_mut().find(|k| k.id == id) else { return };
        if mac::now() - k.read_at > Duration::from_secs(10) { Self::read(k); }
        let old = rules::split(k.level);
        k.level = to(k.level);
        k.read_at = mac::now();
        if builtin(id) {
            mac::set_brightness(id, k.level);
        } else if k.monitor.is_none() { return; }
        if show { tell(BRIGHTNESS, id, k.level, Self::nits(k)); }
        if let Some(m) = &k.monitor {
            let new = rules::split(k.level);
            let whole = |light: f32| (light * k.max as f32).round() as u16;
            if whole(old.0) != whole(new.0) { m.write(ddc::BRIGHTNESS, whole(new.0)); }
            if old.1 != new.1 {
                if new.1 >= 1.0 { mac::undim() } else { Self::dim(k) }
            }
            put("dim", k.level.min(0.5));       // above that, the monitor itself remembers
        }
        self.publish();
    }
    fn power(&mut self, on: bool) {
        let mut all = true;
        let mut any = false;
        for m in self.known.iter().filter_map(|k| k.monitor.as_ref()) { any = true; all &= m.power(on); }
        let mut g = state();
        g.dell_note = if !any { "No monitor to control.".into() } else if all { String::new() } else { format!("The monitor did not confirm it turned {}.", if on { "on" } else { "off" }) };
        if any && all { g.s.monitor_off = !on; }
        drop(g);
        tell(CHANGED, 0, 0.0, 0.0);
    }
    fn run(mut self, rx: Receiver<Screen>) {
        let mut due = Some(mac::now());
        // While the screen is off on purpose, a look only checks that the guard still lives. A full one also talks to the monitor.
        let mut quiet = false;
        // Looks spent on a screen without a place in the hardware since the last change.
        let mut late = 0;
        let mut held: Option<Screen> = None;
        loop {
            let msg = match held.take() { Some(m) => Ok(m), None => mac::wait(&rx, due) };
            match msg {
                Err(RecvTimeoutError::Timeout) => {
                    if !quiet || !self.guarded() { self.refresh(); }
                    let want = state().s.only_external;
                    let others = externals();
                    quiet = want && others > 0;
                    // Not quiet: still waiting for the lid to open, or for a switch-off that failed.
                    let wait = if quiet { self.off.then_some(10) } else if self.ours() || (others == 0 && !showing()) { Some(2) }
                        // A monitor's place may be known late, and macOS does not say when. A virtual screen never gets one, so only a few times.
                        else if want && late < 3 && online().iter().any(|d| !builtin(*d) && !mac::has_place(*d)) { late += 1; Some(5) } else { None };
                    due = wait.map(|s| mac::now() + Duration::from_secs(s));
                }
                Err(RecvTimeoutError::Disconnected) => { self.mac_on(); return; }
                Ok(Screen::Refresh) => {
                    // A monitor that comes back loud cannot wait for that: macOS may play on it within a second.
                    sound(Sound::Speaker);
                    // Losing the last monitor is urgent. Everything else waits for the screens to settle.
                    if self.off && externals() == 0 { self.mac_on(); self.publish(); }
                    (due, quiet, late) = (Some(mac::now() + Duration::from_millis(1500)), false, 0);
                }
                Ok(Screen::Step(id, by)) => {
                    // Join up quick presses so a slow monitor never lags behind the keys.
                    let mut n = 1;
                    while let Ok(m) = rx.try_recv() {
                        match m { Screen::Step(i, b) if i == id && b.signum() == by.signum() && b.abs() == by.abs() => n += 1, other => { held = Some(other); break; } }
                    }
                    self.change(id, true, |l| (0..n).fold(l, |l, _| rules::step(l, by)));
                }
                Ok(Screen::Set(id, mut v)) => {
                    while let Ok(m) = rx.try_recv() {
                        match m { Screen::Set(i, x) if i == id => v = x, other => { held = Some(other); break; } }
                    }
                    self.change(id, false, |_| v.clamp(0.0, 1.0));
                }
                Ok(Screen::Power(on)) => self.power(on),
                Ok(Screen::OnlyExternal(on)) => {
                    state().s.only_external = on;
                    state().dell_note.clear();
                    self.limiter.reset();
                    self.guards.reset();
                    // The user's own choice: whoever turned it off, from now on it is ours to watch, or to turn on.
                    if self.mac != 0 && !showing() { self.off = true; }
                    // "On" is saved first: if turning on hangs or ends the app, the next start must not turn it off again.
                    // Saved at the press too, but an "off" just before it has saved itself since.
                    if !on { put("only_external", false); }
                    self.settle();
                    (due, quiet, late) = (Some(mac::now() + Duration::from_millis(1500)), false, 0);
                    // Not on one line: the lock would be held while the file is written.
                    let only = state().s.only_external;
                    put("only_external", only);
                    self.publish();
                }
                Ok(Screen::Quit(done)) => {
                    self.mac_on();
                    if self.known.iter().any(|k| k.level < 0.5 && k.monitor.is_some()) { mac::undim() }
                    let _ = done.send(());
                    return;
                }
            }
        }
    }
}

/// Without the screen worker nobody looks after the Mac's screen, and nothing would show it. So if a mistake in the
/// code ends it, the whole app ends and starts afresh, with the screen left on or it would blink for ever.
fn run_screens(rx: Receiver<Screen>) {
    if catch_unwind(AssertUnwindSafe(|| Screens::default().run(rx))).is_ok() { return; }
    put("only_external", false);
    let mac = find_mac_screen();
    if mac != 0 { bring_back(mac, &mut None); }
    mac::log("a mistake ended the screen worker, so the app ends too");
    mac::end_app();
}

// ---- Sound ----
extern "C" fn sound_restarted(_: u32, _: u32, _: *const PropertyAddress, _: *mut c_void) -> i32 { sound(Sound::Restarted); 0 }
extern "C" fn sound_changed(_: u32, _: u32, _: *const PropertyAddress, _: *mut c_void) -> i32 { sound(Sound::Refresh); 0 }

/// The monitor's own volume while Hotbar is not turning the sound down: then all of it would come out.
const SAFE: f32 = 5.0;
/// Whether macOS may be told to play on a monitor: false while one that was left loud still has to be turned down.
static CALM: AtomicBool = AtomicBool::new(true);
/// The speaker of the monitor that plays the sound, or that we once turned up.
struct Speaker { monitor: mac::Monitor, max: u16 }
impl Speaker {
    /// The one screen a sound device belongs to: its name begins with the maker and model, 4 hex digits each. With two alike nobody knows which.
    fn screen(uid: &str) -> Option<u32> {
        let name = uid.get(..8)?;
        let mut like = online().into_iter().filter(|d| !builtin(*d) && name == format!("{:04X}{:04X}", mac::maker(*d), (mac::model(*d) as u16).swap_bytes()));
        like.next().filter(|_| like.next().is_none())
    }
    /// Also says how loud it is now, 0 to 100.
    fn open(d: u32) -> Option<(Speaker, f32)> {
        let monitor = mac::controls(d)?;
        let (now, max) = monitor.read(ddc::VOLUME).filter(|v| v.1 > 0)?;
        Some((Speaker { monitor, max }, now as f32 * 100.0 / max as f32))
    }
    /// True once the monitor says so itself.
    fn set(&self, to: f32) -> bool {
        let want = (to * self.max as f32 / 100.0).round() as u16;
        (0..3).any(|_| { self.monitor.write(ddc::VOLUME, want); self.monitor.read(ddc::VOLUME).is_some_and(|v| v.0 == want) })
    }
}
/// How far to turn the sound down while the monitor itself may be as loud as `top`. Never more than was asked for comes out.
fn level(top: f32) -> f32 {
    let s = state().s;
    audio::gain(s.volume, s.muted, audio::curve(s.quietest, s.loudest)) * (s.loudest / top.max(s.loudest))
}

fn run_sound(rx: Receiver<Sound>) {
    let mut speaker: Option<Speaker> = None;
    // The loudest it may be set to at this moment, 0 to 100.
    let mut top = 0.0;
    // How often its volume was tried without an answer, plus one. 0: nothing to do. A crash may have left it loud, so there is at the start.
    let mut waiting = 1;
    let mut session: Option<(u32, Option<f64>, mac::Session)> = None;
    let mut playing = String::new();
    // This monitor never answered about its volume, so it is left alone until the sound starts anew.
    let mut cannot = false;
    let mut enabled = false;
    mac::listen(1, audio::DEFAULT_OUTPUT, sound_changed, true);
    mac::listen(1, audio::SERVICE_RESTARTED, sound_restarted, true);
    // A failed start is tried again, or the monitor would play at full level: ten times quickly, then every 30 s.
    let mut failed = 0;
    let watch = |dev: u32, on: bool| mac::listen(dev, audio::SAMPLE_RATE, sound_changed, on);
    let mut held = Some(Sound::Speaker);
    loop {
        let mut again = false;
        let m = if let Some(m) = held.take() { m } else {
            let next = (failed > 0 || waiting > 0).then(|| mac::now() + Duration::from_secs(if failed.max(waiting) <= 10 { 2 } else { 30 }));
            match mac::wait(&rx, next) {
                Err(RecvTimeoutError::Timeout) if failed == 0 => Sound::Speaker,
                Err(RecvTimeoutError::Timeout) => { again = true; Sound::Rebuild }
                Err(_) => return,
                Ok(m) => m,
            }
        };
        let mut show = false;
        let mut rebuild = false;
        let mut lost = false;
        // A slow monitor is only asked for its own sake, never at a volume key.
        let its_turn = matches!(m, Sound::Speaker | Sound::Loudest(_));
        let news = matches!(m, Sound::Loudest(_)) || session.is_none() || speaker.is_none() && !cannot;
        match m {
            Sound::Refresh => {
                mac::sleep(Duration::from_millis(250));
                while let Ok(m) = rx.try_recv() { if !matches!(m, Sound::Refresh) { held = Some(m); break; } }
                rebuild = match (&session, mac::target()) {
                    (Some((dev, rate, _)), Some((now, _))) => *dev != now || *rate != mac::rate(now),
                    (None, None) => false,
                    _ => true,
                };
            }
            Sound::Rebuild => rebuild = true,
            // macOS threw everything away, so there is nothing to hold on to.
            Sound::Restarted => { rebuild = true; lost = true; }
            Sound::TakeOver(on) => { rebuild = enabled != on || session.is_none(); enabled = on; }
            Sound::Step(by) => { let mut g = state(); g.s.volume = rules::step(g.s.volume, by); if by > 0.0 { g.s.muted = false; } show = true; }
            Sound::Set(v) => { let mut g = state(); g.s.volume = v.clamp(0.0, 1.0); g.s.muted = false; }
            Sound::Mute => { let mut g = state(); g.s.muted = !g.s.muted; show = true; }
            Sound::Quietest(v) => { state().s.quietest = v.clamp(0.0, 1.0); put("quietest", v.clamp(0.0, 1.0)); }
            Sound::Loudest(v) => {
                // A dragged slider sends many. The monitor needs a moment for each, so only the last one counts.
                let mut last = v;
                while let Ok(m) = rx.try_recv() { if let Sound::Loudest(v) = m { last = v } else { held = Some(m); break; } }
                state().s.loudest = last.clamp(SAFE, 100.0);
                put("loudest", last.clamp(SAFE, 100.0));
            }
            // A monitor appeared, or did not answer the last time.
            Sound::Speaker => {}
            Sound::Quit(done) => { if let Some(s) = &speaker { s.set(SAFE); } drop(session.take()); let _ = done.send(()); return; }
        }
        if its_turn && news { waiting = waiting.max(1); }
        if rebuild {
            let count = if again { failed + 1 } else { 1 };
            failed = 0;
            // First the monitor, then our own hand off the sound: in between all of it would come out.
            let quiet = match speaker.take() { Some(s) => s.set(SAFE), None => waiting == 0 };
            waiting = 1;
            cannot = false;
            let to = if enabled { mac::target() } else { None };
            // A monitor that would not turn down: the old session stays until the new one has taken over.
            let mut old = session.take();
            let let_go = quiet || lost || old.as_ref().map(|o| o.0) != to.as_ref().map(|t| t.0);
            if let_go && let Some((dev, _, s)) = old.take() { watch(dev, false); drop(s); }
            let mut note = String::new();
            if let Some((dev, uid)) = to {
                match mac::Session::start(&uid, level(top)) {
                    Ok(s) => { if old.take().is_some() { watch(dev, false); } watch(dev, true); session = Some((dev, mac::rate(dev), s)); playing = uid; }
                    Err(e) => {
                        if e != "needs permission." { failed = count; }
                        if old.is_none() { note = format!("Monitor volume: {e}"); }
                        session = old;
                    }
                }
            }
            let mut g = state();
            g.s.volume_ready = session.is_some();
            g.sound_note = note;
        } else {
            let (volume, muted) = { let g = state(); (g.s.volume, g.s.muted) };
            put("volume", volume);
            put("muted", muted);
        }
        if waiting > 0 && (rebuild || its_turn) {
            let ours: String = get("monitor").unwrap_or_default();
            let uid = if session.is_some() { &playing } else { &ours };
            let Some(d) = Speaker::screen(uid) else { waiting = 0; speaker = None; top = 0.0; finish(&session, top, waiting, false, show); continue; };
            if speaker.is_none() && let Some((s, now)) = Speaker::open(d) {
                if session.is_some() && get::<f32>("loudest").is_none() {
                    // The first time: stay as loud as this monitor already is.
                    let (loudest, quietest) = (now.clamp(SAFE, 100.0), audio::usual_quietest(now.clamp(SAFE, 100.0)));
                    { let mut g = state(); g.s.loudest = loudest; g.s.quietest = quietest; }
                    put("loudest", loudest);
                    put("quietest", quietest);
                }
                top = now;
                speaker = Some(s);
            }
            waiting += 1;
            if let Some(s) = &speaker {
                let want = if session.is_some() { state().s.loudest } else { top.min(SAFE) };
                if let Some((_, _, on)) = &session {
                    put("monitor", &uid[..8]);      // before it is loud, so that it is never forgotten
                    if want > top {
                        // Our side first, and time for the sound thread to get there.
                        top = want;
                        on.set(level(top));
                        mac::sleep(Duration::from_millis(60));
                    }
                }
                if s.set(want) { top = want; waiting = 0; }
            } else if waiting > 10 && (ours.is_empty() || !uid.starts_with(&ours)) { waiting = 0; cannot = true; }
        }
        if session.is_none() && waiting == 0 { speaker = None; }
        finish(&session, top, waiting, speaker.is_some(), show);
    }
}
/// The end of every round of the sound worker: the level, and what the app should know.
fn finish(session: &Option<(u32, Option<f64>, mac::Session)>, top: f32, waiting: i32, found: bool, show: bool) {
    if let Some((_, _, s)) = session { s.set(level(top)); }
    CALM.store(session.is_some() || waiting == 0, SeqCst);
    state().s.loudest_ready = session.is_some() && found && waiting <= 3;
    let (volume, muted) = { let g = state(); (g.s.volume, g.s.muted) };
    if show { tell(VOLUME, 0, if muted { 0.0 } else { volume }, 0.0); }
    tell(CHANGED, 0, 0.0, 0.0);
}

// ---- Called from Swift ----
/// # Safety
/// `folder` must be a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dc_start(folder: *const c_char, cb: Callback) {
    if CALLBACK.set(cb).is_err() { return; }
    let folder = CStr::from_ptr(folder).to_string_lossy().into_owned();
    let _ = std::fs::create_dir_all(&folder);
    {
        let mut s = settings();
        s.path = format!("{folder}/settings.txt");
        s.map = std::fs::read_to_string(&s.path).unwrap_or_default().lines().filter_map(|l| l.split_once('=')).map(|(k, v)| (k.into(), v.into())).collect();
    }
    let (only, volume, muted) = (get("only_external"), get::<f32>("volume"), get("muted"));
    let (quietest, loudest) = (get::<f32>("quietest").filter(|v| v.is_finite()), get::<f32>("loudest").filter(|v| v.is_finite()));
    {
        let mut g = state();
        g.s.only_external = only.unwrap_or(false);
        g.s.volume = volume.filter(|v| v.is_finite()).unwrap_or(0.25).clamp(0.0, 1.0);
        g.s.muted = muted.unwrap_or(false);
        if let Some(v) = quietest { g.s.quietest = v.clamp(0.0, 1.0); }
        if let Some(v) = loudest { g.s.loudest = v.clamp(SAFE, 100.0); }
    }
    let gone = missing();
    if !gone.is_empty() { mac::log(&format!("this macOS no longer offers: {}", gone.join(", "))); }
    let (t, r) = channel();
    let _ = SCREEN.set(t);
    thread::spawn(move || run_screens(r));
    let (t, r) = channel();
    let _ = SOUND.set(t);
    thread::spawn(move || run_sound(r));
}
#[unsafe(no_mangle)]
pub extern "C" fn dc_state() -> DCState {
    let g = state();
    let mut s = g.s;
    let note = if g.dell_note.is_empty() { &g.sound_note } else { &g.dell_note };
    let mut end = note.len().min(127);
    while !note.is_char_boundary(end) { end -= 1; }
    s.note = [0; 128];
    for (o, b) in s.note.iter_mut().zip(note.as_bytes()[..end].iter()) { *o = *b as c_char; }
    s
}
#[unsafe(no_mangle)] pub extern "C" fn dc_displays_changed() { screen(Screen::Refresh); }
#[unsafe(no_mangle)] pub extern "C" fn dc_woke() { sound(Sound::Rebuild); }
#[unsafe(no_mangle)] pub extern "C" fn dc_set_only_external(on: bool) {
    // "On" is saved at the press: the engine may be busy, and the app may end before it is read.
    if !on { put("only_external", false); }
    screen(Screen::OnlyExternal(on));
}
#[unsafe(no_mangle)] pub extern "C" fn dc_set_brightness(d: u32, v: f32) { screen(Screen::Set(d, v)); }
#[unsafe(no_mangle)] pub extern "C" fn dc_monitor_power(on: bool) { screen(Screen::Power(on)); }
#[unsafe(no_mangle)] pub extern "C" fn dc_set_volume(v: f32) { sound(Sound::Set(v)); }
#[unsafe(no_mangle)] pub extern "C" fn dc_set_quietest(v: f32) { sound(Sound::Quietest(v)); }
#[unsafe(no_mangle)] pub extern "C" fn dc_set_loudest(v: f32) { sound(Sound::Loudest(v)); }
#[unsafe(no_mangle)] pub extern "C" fn dc_toggle_mute() { sound(Sound::Mute); }
#[unsafe(no_mangle)] pub extern "C" fn dc_take_over(on: bool) { sound(Sound::TakeOver(on)); }
#[unsafe(no_mangle)] pub extern "C" fn dc_sound_calm() -> bool { CALM.load(SeqCst) }
#[unsafe(no_mangle)] pub extern "C" fn dc_sound_allowed() -> bool { audio::allowed() }

/// A brightness key. Returns false when macOS should handle the key itself.
#[unsafe(no_mangle)]
pub extern "C" fn dc_brightness_key(display: u32, by: f32) -> bool {
    let g = state();
    let ours = g.s.displays[..g.s.count as usize].iter().any(|d| d.id == display && d.adjustable);
    drop(g);
    if ours { screen(Screen::Step(display, by)); }
    ours
}
/// A volume key; 0 means mute. Returns false when macOS should handle the key itself.
#[unsafe(no_mangle)]
pub extern "C" fn dc_volume_key(by: f32) -> bool {
    let ours = state().s.volume_ready;
    if ours { sound(if by == 0.0 { Sound::Mute } else { Sound::Step(by) }); }
    ours
}
/// Puts everything back before the app closes.
#[unsafe(no_mangle)]
pub extern "C" fn dc_stop() {
    let (t, r) = channel();
    screen(Screen::Quit(t.clone()));
    sound(Sound::Quit(t));
    for _ in 0..2 { let _ = r.recv_timeout(Duration::from_secs(4)); }
}

/// Separate small process: brings the Mac's screen back if the app dies or the last monitor goes.
#[unsafe(no_mangle)]
pub extern "C" fn dc_guard(parent: i32, mac: u32) {
    mac::watch_screens();
    let (mut alone, mut layout_at) = (0, None);
    loop {
        mac::guard_round();
        if mac::parent() != parent {
            while !bring_back(mac, &mut layout_at) { mac::sleep(Duration::from_secs(2)); }
            mac::log("guard: the app ended, the screen is back");
            return;
        }
        if externals() == 0 { alone += 1 } else { alone = 0 }
        // The app acts first; this only matters if it is stuck.
        if alone >= 6 && !online().contains(&mac) {
            if bring_back(mac, &mut layout_at) { mac::log("guard: no other screen was left, the screen is back"); }
            alone = 0;
        }
    }
}
/// Read-only check of the monitor's controls: brightness, power and its own volume.
#[unsafe(no_mangle)]
pub extern "C" fn dc_print_status() {
    for d in online() {
        let m = if builtin(d) { None } else { ddc::Monitor::open(d) };
        println!("display {d} builtin={} control={} brightness={:?} power={:?} volume={:?}", builtin(d), m.is_some(), m.as_ref().and_then(|m| m.read(ddc::BRIGHTNESS)), m.as_ref().and_then(|m| m.read(ddc::POWER)), m.as_ref().and_then(|m| m.read(ddc::VOLUME)));
    }
    println!("sound target={:?} allowed={}", audio::target(), audio::allowed());
}

#[cfg(test)]
mod live {
    use super::*;
    /// Run by hand: nudges the monitor's backlight, checks the monitor agrees, puts it back.
    #[test] #[ignore]
    fn monitor_brightness_round_trip() {
        let d = real::listed().into_iter().find(|d| !real::builtin(*d)).expect("no monitor");
        let m = ddc::Monitor::open(d).expect("no control channel");
        let (was, _) = m.read(ddc::BRIGHTNESS).expect("no answer");
        let test = if was > 50 { was - 6 } else { was + 6 };
        m.write(ddc::BRIGHTNESS, test);
        let seen = m.read(ddc::BRIGHTNESS);
        m.write(ddc::BRIGHTNESS, was);
        let back = m.read(ddc::BRIGHTNESS);
        println!("{was} -> {seen:?} -> {back:?}");
        assert_eq!(seen.map(|v| v.0), Some(test));
        assert_eq!(back.map(|v| v.0), Some(was));
    }
}
