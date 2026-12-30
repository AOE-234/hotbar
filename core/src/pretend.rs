//! A pretend Mac with pretend time. Tests run the real screen worker and the real guard against it, each as its own
//! "program" on its own thread. Only one runs at a time, and the clock moves only when all of them wait.
use crate::{Screen, Sound};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, mpsc::{Receiver, RecvTimeoutError, Sender, TryRecvError, channel}};
use std::{cell::RefCell, panic::{AssertUnwindSafe, catch_unwind}, thread, time::{Duration, Instant}};

pub const MAC: u32 = 1;
pub const DELL: Other = Other { id: 4, maker: 0x10ac };
/// A virtual screen made by an app, and an AirPlay TV.
pub const VIRTUAL: Other = Other { id: 7, maker: 0xF0F0 };
pub const AIRPLAY: Other = Other { id: 8, maker: 0x6170706c };
/// What macOS made up when no screen was left.
const STAND_IN: Other = Other { id: 9, maker: 0x756e6b6e };
#[derive(Clone, Copy, PartialEq)] pub struct Other { pub id: u32, maker: u32 }

pub fn secs(s: f64) -> Duration { Duration::from_secs_f64(s) }

#[derive(Default)]
struct Program { parent: usize, wake: Option<Duration>, listening: bool, gone: bool, stuck: bool, steps: u32, dies_at: Option<u32>, breaks: bool }

pub struct World {
    now: Duration, turn: usize, programs: Vec<Program>,
    app: Option<(usize, Sender<Screen>)>, news: Option<Duration>, seen: Vec<u32>,
    on: bool, lid: bool, others: Vec<Other>, landing: Vec<(Duration, bool)>,
    dark_since: Option<Duration>, pub longest_dark: Duration,
    /// How long macOS takes to switch the Mac's screen.
    pub off_takes: Duration, pub on_takes: Duration,
    /// Switching off reports an error although it happens.
    pub off_says_error: bool,
    /// So many requests for "on" do nothing; with an error, or without a word.
    pub on_fails: u32, pub on_fails_silently: bool,
    pub guard_cannot_start: bool,
    /// From when on macOS knows the Dell's place in the hardware. It tells nobody.
    pub dell_place_at: Duration,
    /// From when on the Dell answers over its cable.
    pub dell_answers_at: Duration,
    /// The sound worker, whether sound goes to the Dell, how many starts will fail, and the level now. None means full.
    sound: Option<(usize, Sender<Sound>)>, pub dell_has_sound: bool, pub sound_fails: u32, pub sound_starts: Vec<Duration>, pub level: Option<f32>,
    pub asked_on: Vec<Duration>, pub layout_restored: Vec<Duration>,
    /// Full looks, each of which also asks the monitor something over its slow cable.
    /// The monitor's own volume, from when on it answers about it, and how often all of the sound came out.
    pub speaker: u16, pub speaker_answers_at: Duration, pub blasts: u32, pub speaker_stuck: bool, sessions: u32,
    /// The loudest that came out while we turned it down.
    pub peak: f32,
    pub monitor_asked: u32, pub monitor_told: u32,
    /// The Dell's own level, and how far its picture is darkened. macOS forgets the second in sleep and when an app ends.
    pub backlight: u16, pub dimmed: Option<f32>,
    /// Questions asked of macOS while the lock was held that the key thread needs.
    pub asked_under_lock: u32,
    story: Vec<String>,
}

pub struct Inside { w: Mutex<World>, turn: Condvar, start: Instant }
thread_local! { static ME: RefCell<Option<(Arc<Inside>, usize)>> = const { RefCell::new(None) } }
fn me() -> (Arc<Inside>, usize) { ME.with_borrow(|m| m.clone()).expect("not on a pretend Mac") }

impl World {
    fn listed(&self) -> Vec<Other> {
        let mut l = self.others.clone();
        if self.on && !self.lid { l.insert(0, Other { id: MAC, maker: 0x610 }); }
        if l.is_empty() { l.push(STAND_IN); }
        l
    }
    pub fn speaker_silent_for(&mut self, s: f64) { self.speaker_answers_at = self.now + secs(s); }
    /// Nobody turns the sound down while the monitor itself is set loud.
    fn check_blast(&mut self) {
        self.peak = self.peak.max(self.level.unwrap_or(0.0) * self.speaker as f32);
        if self.level.is_none() && self.speaker > 5 { self.blasts += 1; self.note("the monitor plays at full level"); } }
    fn picture(&self) -> bool { (self.on && !self.lid) || self.others.contains(&DELL) }
    fn note(&mut self, what: impl Into<String>) { let t = self.now.as_secs_f64(); let what = what.into(); self.story.push(format!("{t:9.2} s  {what}")); }
    /// After anything that can change the screens: the app hears of it a moment later, as on the real Mac.
    fn changed(&mut self) {
        let ids: Vec<u32> = self.listed().iter().map(|o| o.id).collect();
        if ids != self.seen {
            self.note(format!("screens now {ids:?}"));
            self.seen = ids;
            self.news = self.news.or(Some(self.now + Duration::from_millis(70)));
        }
        if self.lid || self.picture() { self.longest_dark = self.longest_dark.max(self.dark()); self.dark_since = None; }
        else if self.dark_since.is_none() { self.dark_since = Some(self.now); }
    }
    /// How long an open Mac has shown nothing at all.
    fn dark(&self) -> Duration { self.dark_since.map_or(Duration::ZERO, |t| self.now - t) }
    fn send(&mut self, m: Screen) { if let Some((id, tx)) = &self.app { let _ = tx.send(m); self.nudge(*id); } }
    fn nudge(&mut self, id: usize) { let p = &mut self.programs[id]; if p.listening { p.wake = Some(self.now); } }
    /// Moves the clock to whatever comes next and says whose turn it is.
    fn next(&mut self) {
        loop {
            let (t, p) = self.programs.iter().enumerate().filter(|(_, p)| !p.gone && !p.stuck).filter_map(|(i, p)| Some((p.wake?, i))).min().expect("everyone waits forever");
            let land = self.landing.first().map(|l| l.0).filter(|l| *l <= t);
            let news = self.news.filter(|n| *n <= t);
            if let Some(at) = land && news.is_none_or(|n| at <= n) {
                self.now = self.now.max(at);
                self.on = self.landing.remove(0).1;
                self.changed();
            } else if let Some(at) = news {
                self.now = self.now.max(at);
                self.news = None;
                self.send(Screen::Refresh);
            } else {
                self.now = self.now.max(t);
                self.turn = p;
                return;
            }
        }
    }
}

impl Inside {
    fn lock(&self) -> MutexGuard<'_, World> { self.w.lock().unwrap_or_else(|e| e.into_inner()) }
    /// Lets the others run until it is this program's turn again. A program that is gone never gets one.
    fn pass<'a>(&'a self, mut w: MutexGuard<'a, World>, id: usize) -> MutexGuard<'a, World> {
        w.next();
        self.turn.notify_all();
        while w.turn != id || w.programs[id].gone {
            let (back, late) = self.turn.wait_timeout(w, secs(60.0)).unwrap_or_else(|e| e.into_inner());
            // A real minute without a turn: something never lets go, and the test must fail instead of waiting for ever.
            assert!(id != 0 || !late.timed_out(), "the pretend Mac hangs");
            w = back;
        }
        w
    }
    fn launch(self: &Arc<Self>, w: &mut World, parent: usize, job: impl FnOnce() + Send + 'static) -> usize {
        let id = w.programs.len();
        w.programs.push(Program { parent, wake: Some(w.now), ..Default::default() });
        let inside = self.clone();
        thread::spawn(move || {
            { let mut w = inside.lock(); while w.turn != id { w = inside.turn.wait(w).unwrap_or_else(|e| e.into_inner()); } }
            ME.set(Some((inside.clone(), id)));
            let _ = catch_unwind(AssertUnwindSafe(job));
            let mut w = inside.lock();
            // The guard is all there is to its program. The app lives on without its screen worker.
            w.programs[id].gone = parent != 0;
            w.programs[id].wake = None;
            w.next();
            inside.turn.notify_all();
        });
        id
    }
}

/// One question or request to macOS. A program can be made to die at any of them.
fn ask<R>(f: impl FnOnce(&mut World, usize) -> R) -> R {
    let (inside, id) = me();
    let mut w = inside.lock();
    let locked = matches!(crate::STATE.try_lock(), Err(std::sync::TryLockError::WouldBlock));
    if locked { w.asked_under_lock += 1; }
    let p = &mut w.programs[id];
    p.steps += 1;
    assert!(p.steps < 1_000_000, "runs without ever waiting");
    // Its locks would die with a real program, so here it first lets go of them.
    if p.dies_at.is_some_and(|n| n <= p.steps) && !locked {
        p.gone = true;
        w.note(format!("program {id} dies"));
        w = inside.pass(w, id);
    } else if std::mem::take(&mut p.breaks) {
        w.note(format!("program {id} breaks"));
        drop(w);
        std::panic::resume_unwind(Box::new("a pretend mistake in the code"));
    }
    f(&mut w, id)
}

// ---- The same questions as in real.rs ----
pub fn listed() -> Vec<u32> { ask(|w, _| w.listed().iter().map(|o| o.id).collect()) }
pub fn builtin(d: u32) -> bool { ask(|_, _| d == MAC) }
pub fn active(_: u32) -> bool { ask(|_, _| true) }
pub fn maker(d: u32) -> u32 { ask(|w, _| w.listed().iter().find(|o| o.id == d).map_or(0, |o| o.maker)) }
pub fn model(_: u32) -> u32 { 0xA276 }
pub fn pass_sound(m: Sound) { ask(|w, _| if let Some((id, tx)) = &w.sound { let _ = tx.send(m); w.nudge(*id); }) }
pub fn has_place(d: u32) -> bool { ask(|w, _| d == MAC || (d == DELL.id && w.now >= w.dell_place_at)) }
pub fn find_mac_screen() -> u32 { ask(|_, _| MAC) }
pub fn set_enabled(d: u32, on: bool) -> Result<(), String> {
    ask(|w, id| {
        assert_eq!(d, MAC, "asked to switch the wrong screen");
        w.note(format!("program {id} asks for Mac screen {}", if on { "on" } else { "off" }));
        if on {
            w.asked_on.push(w.now);
            // A shut lid keeps it dark whatever is asked.
            if w.lid { return Ok(()); }
            if w.on_fails > 0 { w.on_fails -= 1; return if w.on_fails_silently { Ok(()) } else { Err("pretend refusal".into()) }; }
        }
        // macOS finishes one change before it starts the next.
        let at = w.landing.last().map_or(w.now, |l| l.0) + if on { w.on_takes } else { w.off_takes };
        w.landing.push((at, on));
        if !on && w.off_says_error { Err("pretend error".into()) } else { Ok(()) }
    })
}
pub fn restore_layout() { ask(|w, _| { w.note("saved layout asked for"); w.layout_restored.push(w.now); }) }
pub fn lid_shut() -> bool { ask(|w, _| w.lid) }
/// The Dell's own controls. It answers at once, which the real one does not.
pub struct Monitor;
pub fn controls(d: u32) -> Option<Monitor> { ask(|w, _| { w.monitor_asked += 1; (d == DELL.id && w.now >= w.dell_answers_at).then_some(Monitor) }) }
impl Monitor {
    pub fn read(&self, code: u8) -> Option<(u16, u16)> { ask(|w, _| { if code == crate::ddc::VOLUME { return (w.now >= w.speaker_answers_at).then_some((w.speaker, 100)); } w.monitor_asked += 1; Some((w.backlight, 100)) }) }
    pub fn write(&self, code: u8, v: u16) -> bool { ask(|w, _| { if code == crate::ddc::VOLUME { if w.now >= w.speaker_answers_at && !w.speaker_stuck { w.speaker = v; w.check_blast(); } return true; } w.backlight = v; w.monitor_told += 1; true }) }
    pub fn power(&self, _: bool) -> bool { true }
}
pub fn dim(_: u32, f: f32) { ask(|w, _| w.dimmed = Some(f)) }
pub fn undim() { ask(|w, _| w.dimmed = None) }
pub fn brightness(_: u32) -> Option<f32> { ask(|_, _| Some(0.5)) }
pub fn set_brightness(_: u32, _: f32) { ask(|_, _| ()) }
pub fn light(_: u32) -> f32 { ask(|_, _| 0.5) }

pub fn log(what: &str) { ask(|w, id| w.note(format!("program {id} writes: {what}"))) }
pub fn now() -> Instant { let (inside, _) = me(); let t = inside.lock().now; inside.start + t }
pub fn sleep(d: Duration) {
    ask(|_, _| ());
    let (inside, id) = me();
    let mut w = inside.lock();
    w.programs[id].wake = Some(w.now + d);
    drop(inside.pass(w, id));
}
pub fn wait<T>(rx: &Receiver<T>, until: Option<Instant>) -> Result<T, RecvTimeoutError> {
    ask(|_, _| ());
    let (inside, id) = me();
    let until = until.map(|t| t.saturating_duration_since(inside.start));
    let mut w = inside.lock();
    loop {
        match rx.try_recv() { Ok(m) => return Ok(m), Err(TryRecvError::Disconnected) => return Err(RecvTimeoutError::Disconnected), Err(TryRecvError::Empty) => {} }
        if until.is_some_and(|t| t <= w.now) { return Err(RecvTimeoutError::Timeout); }
        w.programs[id].wake = until;
        w.programs[id].listening = true;
        w = inside.pass(w, id);
        w.programs[id].listening = false;
    }
}

pub fn target() -> Option<(u32, String)> { ask(|w, _| w.dell_has_sound.then(|| (50, "10AC76A2-Dell".into()))) }
pub fn rate(_: u32) -> Option<f64> { ask(|_, _| Some(48000.0)) }
pub fn listen(_: u32, _: u32, _: crate::AudioListener, _: bool) {}
pub struct Session;
impl Session {
    pub fn start(_: &str, level: f32) -> Result<Session, String> {
        ask(|w, _| {
            w.sound_starts.push(w.now);
            if w.sound_fails > 0 { w.sound_fails -= 1; return Err("pretend sound trouble".into()); }
            w.level = Some(level);
            w.sessions += 1;
            w.check_blast();
            Ok(Session)
        })
    }
    pub fn set(&self, level: f32) { ask(|w, _| { w.level = Some(level); w.check_blast(); }) }
}
impl Drop for Session { fn drop(&mut self) { ask(|w, _| { w.sessions -= 1; if w.sessions == 0 { w.level = None; } w.check_blast(); }) } }

pub struct Guard(usize);
pub fn start_guard(d: u32) -> Result<Guard, String> {
    ask(|w, id| {
        let guard = me().0.launch(w, id, move || crate::dc_guard(id as i32, d));
        w.note(format!("program {id} starts guard {guard}"));
        w.programs[guard].gone = w.guard_cannot_start;
        Ok(Guard(guard))
    })
}
pub fn guard_alive(g: &mut Guard) -> bool { ask(|w, _| !w.programs[g.0].gone) }
pub fn stop_guard(g: Guard) { ask(|w, _| { w.note(format!("guard {} sent home", g.0)); w.programs[g.0].gone = true; }) }
pub fn end_app() -> ! {
    let (inside, id) = me();
    let mut w = inside.lock();
    w.note("the app ends itself with an error");
    w.programs[id].gone = true;
    drop(inside.pass(w, id));
    unreachable!()
}
pub fn parent() -> i32 { ask(|w, id| { let p = w.programs[id].parent; if w.programs[p].gone { -1 } else { p as i32 } }) }
pub fn watch_screens() {}
pub fn guard_round() { sleep(Duration::from_millis(600)); }

// ---- What tests do to it ----
static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());
/// The test itself is program 0: it does something to the Mac, then lets time pass.
pub struct Mac { inside: Arc<Inside>, _alone: MutexGuard<'static, ()> }
impl Mac {
    /// An open Mac with its own screen on, and these others attached. Nothing of ours is running yet.
    pub fn new(others: &[Other]) -> Mac {
        let alone = ONE_AT_A_TIME.lock().unwrap_or_else(|e| e.into_inner());
        crate::settings().map.clear();
        *crate::state() = crate::START;
        let w = World {
            now: Duration::ZERO, turn: 0, programs: vec![Program::default()], app: None, news: None, seen: vec![],
            on: true, lid: false, others: others.to_vec(), landing: vec![], dark_since: None, longest_dark: Duration::ZERO,
            off_takes: secs(0.3), on_takes: secs(0.3), off_says_error: false, on_fails: 0, on_fails_silently: false, guard_cannot_start: false, dell_place_at: Duration::ZERO, dell_answers_at: Duration::ZERO, sound: None, dell_has_sound: true, sound_fails: 0, sound_starts: vec![], level: None,
            asked_on: vec![], layout_restored: vec![], monitor_asked: 0, monitor_told: 0, backlight: 88, speaker: 5, speaker_answers_at: Duration::ZERO, blasts: 0, speaker_stuck: false, sessions: 0, peak: 0.0, dimmed: None, asked_under_lock: 0, story: vec![],
        };
        let inside = Arc::new(Inside { w: Mutex::new(w), turn: Condvar::new(), start: Instant::now() });
        ME.set(Some((inside.clone(), 0)));
        let mac = Mac { inside, _alone: alone };
        mac.set(|w| { w.changed(); w.news = None; });
        mac
    }
    pub fn set<R>(&self, f: impl FnOnce(&mut World) -> R) -> R { f(&mut self.inside.lock()) }
    /// Starts Hotbar's screen worker, with the choice it had saved.
    pub fn open_app(&self, only_external: bool) {
        *crate::state() = crate::START;
        crate::state().s.only_external = only_external;
        crate::put("only_external", only_external);
        let (tx, rx) = channel();
        let mut w = self.inside.lock();
        w.note(format!("app starts, only the monitor: {only_external}"));
        let id = self.inside.launch(&mut w, 0, move || crate::run_screens(rx));
        w.app = Some((id, tx));
    }
    pub fn open_sound(&self) {
        let (tx, rx) = channel();
        let mut w = self.inside.lock();
        let id = self.inside.launch(&mut w, 0, move || crate::run_sound(rx));
        w.sound = Some((id, tx));
    }
    pub fn sound(&self, m: Sound) { self.set(|w| if let Some((id, tx)) = &w.sound { let _ = tx.send(m); w.nudge(*id); }) }
    pub fn send(&self, m: Screen) { self.set(|w| w.send(m)); }
    /// The user's switch: Control-Option-Command-M or the menu.
    pub fn only_external(&self, on: bool) {
        self.set(|w| w.note(format!("The user chooses only the monitor: {on}")));
        // The real way in, for what it saves. Its message goes nowhere in a test, so this one does.
        if !self.app_gone() { crate::dc_set_only_external(on); }
        self.send(Screen::OnlyExternal(on));
    }
    pub fn plug(&self, o: Other) { self.set(|w| { w.others.push(o); w.changed(); }) }
    pub fn unplug(&self, o: Other) { self.set(|w| { w.others.retain(|x| *x != o); w.changed(); }) }
    pub fn lid(&self, shut: bool) { self.set(|w| { w.lid = shut; w.note(if shut { "lid shut" } else { "lid open" }); w.changed(); }) }
    /// The Mac woke up. Its clocks stood still meanwhile.
    pub fn wakes(&self) { self.send(Screen::Refresh); }
    pub fn kill_app(&self) { self.set(|w| { let id = w.app.take().expect("no app").0; w.programs[id].gone = true; w.note("app dies"); }) }
    /// Its screen worker hangs for good, but the app itself lives.
    pub fn freeze_app(&self) { self.set(|w| { let id = w.app.as_ref().expect("no app").0; w.programs[id].stuck = true; w.note("app hangs"); }) }
    /// A mistake in the code ends the screen worker at its next question.
    pub fn break_app(&self) { self.set(|w| { let id = w.app.as_ref().expect("no app").0; w.programs[id].breaks = true; }) }
    pub fn kill_guard(&self) { self.set(|w| { for p in w.programs.iter_mut().filter(|p| p.parent != 0) { p.gone = true; } w.note("guard dies"); }) }
    /// The app will die at its nth question from now.
    pub fn kill_app_at(&self, n: u32) { self.set(|w| { let id = w.app.as_ref().expect("no app").0; let p = &mut w.programs[id]; p.dies_at = Some(p.steps + n); }) }
    pub fn app_gone(&self) -> bool { self.set(|w| w.app.as_ref().is_none_or(|a| w.programs[a.0].gone)) }
    pub fn guards(&self) -> usize { self.set(|w| w.programs.iter().filter(|p| p.parent != 0 && !p.gone).count()) }
    pub fn pass(&self, s: f64) { sleep(secs(s)); }
    /// The Mac's screen was switched off before our app started.
    pub fn already_off(&self) { self.set(|w| { w.on = false; w.changed(); w.news = None; }) }
    pub fn mac_screen(&self) -> bool { self.set(|w| w.on && !w.lid) }
    /// Runs until the Mac's screen shows, and says how long that took.
    #[track_caller]
    pub fn mac_screen_within(&self, limit: f64) -> f64 {
        let mut took = 0.0;
        while !self.mac_screen() {
            assert!(took < limit, "no picture on the Mac's screen after {limit} s\n{}", self.story());
            self.pass(0.1);
            took += 0.1;
        }
        took
    }
    pub fn picture(&self) -> bool { self.set(|w| w.picture()) }
    pub fn dark(&self) -> f64 { self.set(|w| w.longest_dark.max(w.dark()).as_secs_f64()) }
    pub fn story(&self) -> String { self.set(|w| w.story.join("\n")) }
}
