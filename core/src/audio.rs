//! Volume for monitors that have none: takes the sound meant for the monitor, turns it down, passes it on.
use crate::ffi::*;
use std::ffi::c_void;
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

const fn four(s: &[u8; 4]) -> u32 { u32::from_be_bytes(*s) }
const GLOBAL: u32 = four(b"glob");
const OUTPUT: u32 = four(b"outp");
pub const DEFAULT_OUTPUT: u32 = four(b"dOut");
pub const SERVICE_RESTARTED: u32 = four(b"srst");
pub const SAMPLE_RATE: u32 = four(b"nsrt");
/// The keys go up in 16 steps.
const STEPS: f32 = 16.0;
/// Loudness of the first step, in units of the monitor's own volume, at both ends of the "quietest" slider.
const FIRST: (f32, f32) = (0.03, 0.6);
/// Tuned by ear: at 1 the first step was too loud, at 3 nobody heard it.
const USUAL: f32 = 1.6;

pub fn addr(selector: u32, scope: u32) -> PropertyAddress { PropertyAddress { selector, scope, element: 0 } }
pub fn global(selector: u32) -> PropertyAddress { addr(selector, GLOBAL) }

fn number(id: u32, a: PropertyAddress) -> Option<u32> {
    let (mut v, mut n) = (0u32, 4u32);
    (unsafe { AudioObjectGetPropertyData(id, &a, 0, std::ptr::null(), &mut n, (&raw mut v).cast()) } == 0).then_some(v)
}
fn string(id: u32, selector: u32) -> Option<String> {
    let (mut v, mut n): (CFRef, u32) = (std::ptr::null(), 8);
    if unsafe { AudioObjectGetPropertyData(id, &global(selector), 0, std::ptr::null(), &mut n, (&raw mut v).cast()) } != 0 { return None; }
    Cf::own(v).and_then(|c| text(c.raw()))
}

pub fn rate(dev: u32) -> Option<f64> {
    let (mut v, mut n) = (0f64, 8u32);
    (unsafe { AudioObjectGetPropertyData(dev, &global(SAMPLE_RATE), 0, std::ptr::null(), &mut n, (&raw mut v).cast()) } == 0).then_some(v)
}

/// The current output, if it is a monitor whose volume macOS cannot change.
pub fn target() -> Option<(u32, String)> {
    let dev = number(1, global(DEFAULT_OUTPUT)).filter(|d| *d != 0)?;
    let transport = number(dev, global(four(b"tran")))?;
    if transport != four(b"hdmi") && transport != four(b"dprt") { return None; }
    let vol = addr(four(b"volm"), OUTPUT);
    let mut settable = 0u8;
    let native = unsafe { AudioObjectHasProperty(dev, &vol) != 0 && AudioObjectIsPropertySettable(dev, &vol, &mut settable) == 0 } && settable != 0;
    if native { return None; }
    Some((dev, string(dev, four(b"uid "))?))
}

pub fn allowed() -> bool {
    tcc_preflight().is_some_and(|f| unsafe { f(Cf::str("kTCCServiceAudioCapture").raw(), std::ptr::null()) } == 0)
}

pub fn gain(volume: f32, muted: bool, curve: f32) -> f32 {
    if muted || !volume.is_finite() { 0.0 } else { volume.clamp(0.0, 1.0).powf(curve) }
}
/// The curve on which the first step is as loud as "quietest" (0 to 1) asks, whatever the monitor's own volume is.
pub fn curve(quietest: f32, loudest: f32) -> f32 {
    let first = FIRST.0 * (FIRST.1 / FIRST.0).powf(quietest.clamp(0.0, 1.0));
    (loudest / first).ln() / STEPS.ln()
}
/// Where the "quietest" slider starts, so that this monitor begins on the usual curve.
pub fn usual_quietest(loudest: f32) -> f32 { ((loudest / STEPS.powf(USUAL) / FIRST.0).ln() / (FIRST.1 / FIRST.0).ln()).clamp(0.0, 1.0) }

/// Two may live side by side for a moment, and macOS wants a name for each.
static STARTED: AtomicU32 = AtomicU32::new(0);
/// Shared with the sound thread. No locks and no memory requests happen there.
struct Shared { target: AtomicU32, now: AtomicU32 }

pub struct Session { tap: u32, device: u32, io: *mut c_void, shared: &'static Shared }
unsafe impl Send for Session {}

fn esc(s: &str) -> String { s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;") }

/// What the menu says. `step` tells a programmer which call in `start` it was, `r` what macOS answered.
fn failed(step: u32, r: i32) -> String { format!("did not start, trying again. ({step}, {r})") }

impl Session {
    pub fn start(uid: &str, volume: f32) -> Result<Session, String> {
        if !allowed() { return Err("needs permission.".into()); }
        // Never given back: macOS does not promise that its sound thread is done with it. 8 bytes each time.
        let shared = Box::leak(Box::new(Shared { target: AtomicU32::new(volume.to_bits()), now: AtomicU32::new(0) }));
        let mut s = Session { tap: 0, device: 0, io: std::ptr::null_mut(), shared };
        unsafe {
            // Leave our own sound out, or it would be fed back into itself.
            let (pid, mut me, mut n) = (std::process::id() as i32, 0u32, 4u32);
            let r = AudioObjectGetPropertyData(1, &global(four(b"id2p")), 4, (&raw const pid).cast(), &mut n, (&raw mut me).cast());
            if r != 0 || me == 0 { return Err(failed(1, r)); }
            let num = Cf::own(CFNumberCreate(std::ptr::null(), 3, (&raw const me).cast())).ok_or_else(|| failed(2, 0))?;
            let list = Cf::own(CFArrayCreate(std::ptr::null(), &num.raw(), 1, &raw const kCFTypeArrayCallBacks)).ok_or_else(|| failed(3, 0))?;
            let class = objc_getClass(c"CATapDescription".as_ptr());
            if class.is_null() { return Err("this version of macOS no longer allows it.".into()); }
            let send = objc_msgSend as *const ();
            let msg: extern "C" fn(CFRef, CFRef) -> CFRef = std::mem::transmute(send);
            let init: extern "C" fn(CFRef, CFRef, CFRef, CFRef, isize) -> CFRef = std::mem::transmute(send);
            let set: extern "C" fn(CFRef, CFRef, isize) = std::mem::transmute(send);
            let device_uid = Cf::str(uid);
            let desc = Cf::own(init(msg(class, sel_registerName(c"alloc".as_ptr())), sel_registerName(c"initExcludingProcesses:andDeviceUID:withStream:".as_ptr()), list.raw(), device_uid.raw(), 0)).ok_or_else(|| failed(4, 0))?;
            set(desc.raw(), sel_registerName(c"setMuteBehavior:".as_ptr()), 1); // always silence the original
            set(desc.raw(), sel_registerName(c"setPrivate:".as_ptr()), 1);
            let r = AudioHardwareCreateProcessTap(desc.raw(), &mut s.tap);
            if r != 0 { return Err(failed(5, r)); }
            let tap_uid = string(s.tap, four(b"tuid")).ok_or_else(|| failed(6, 0))?;
            let plist = format!("<plist version=\"1.0\"><dict><key>uid</key><string>io.github.aoe-234.hotbar.{}.{}</string><key>name</key><string>Hotbar</string><key>private</key><integer>1</integer><key>stacked</key><integer>0</integer><key>tapautostart</key><integer>1</integer><key>master</key><string>{u}</string><key>subdevices</key><array><dict><key>uid</key><string>{u}</string></dict></array><key>taps</key><array><dict><key>uid</key><string>{}</string><key>drift</key><integer>1</integer></dict></array></dict></plist>", std::process::id(), STARTED.fetch_add(1, Relaxed), esc(&tap_uid), u = esc(uid));
            let data = Cf::own(CFDataCreate(std::ptr::null(), plist.as_ptr(), plist.len() as isize)).ok_or_else(|| failed(7, 0))?;
            let dict = Cf::own(CFPropertyListCreateWithData(std::ptr::null(), data.raw(), 0, std::ptr::null_mut(), std::ptr::null_mut())).ok_or_else(|| failed(8, 0))?;
            let r = AudioHardwareCreateAggregateDevice(dict.raw(), &mut s.device);
            if r != 0 { return Err(failed(9, r)); }
            let ctx = (&raw const *shared).cast_mut().cast();
            let r = AudioDeviceCreateIOProcID(s.device, render, ctx, &mut s.io);
            if r != 0 { return Err(failed(10, r)); }
            let r = AudioDeviceStart(s.device, s.io);
            if r != 0 { return Err(failed(11, r)); }
        }
        Ok(s)
    }
    pub fn set(&self, g: f32) { self.shared.target.store(g.to_bits(), Relaxed); }
}
impl Drop for Session {
    fn drop(&mut self) {
        unsafe {
            if !self.io.is_null() { AudioDeviceStop(self.device, self.io); AudioDeviceDestroyIOProcID(self.device, self.io); }
            if self.device != 0 { AudioHardwareDestroyAggregateDevice(self.device); }
            if self.tap != 0 { AudioHardwareDestroyProcessTap(self.tap); }
        }
    }
}

extern "C" fn render(_: u32, _: *const c_void, input: *const AudioBufferList, _: *const c_void, output: *mut AudioBufferList, _: *const c_void, ctx: *mut c_void) -> i32 {
    unsafe {
        let shared = &*ctx.cast::<Shared>();
        let view = |b: &AudioBuffer| (b.data.cast::<f32>(), b.bytes as usize / 4, (b.channels as usize).max(1));
        let outs = if output.is_null() { &[][..] } else { std::slice::from_raw_parts((&raw const (*output).buffers).cast::<AudioBuffer>(), (*output).count as usize) };
        for o in outs { if !o.data.is_null() { std::ptr::write_bytes(o.data.cast::<u8>(), 0, o.bytes as usize); } }
        if input.is_null() || (*input).count == 0 || outs.is_empty() { return 0; }
        // The tap is the last input; a monitor has no microphone, so normally the only one.
        let i = &*(&raw const (*input).buffers).cast::<AudioBuffer>().add((*input).count as usize - 1);
        let (ip, il, ic) = view(i);
        let (op, ol, oc) = view(&outs[0]);
        if ip.is_null() || op.is_null() { return 0; }
        let from = f32::from_bits(shared.now.load(Relaxed));
        let to = f32::from_bits(shared.target.load(Relaxed));
        scale(std::slice::from_raw_parts(ip, il), ic, std::slice::from_raw_parts_mut(op, ol), oc, from, to);
        shared.now.store(to.to_bits(), Relaxed);
    }
    0
}

/// Copies sound across with the level sliding from `from` to `to`, so changes never click.
fn scale(input: &[f32], ic: usize, out: &mut [f32], oc: usize, from: f32, to: f32) {
    let frames = (input.len() / ic).min(out.len() / oc);
    let step = if frames > 0 { (to - from) / frames as f32 } else { 0.0 };
    for (f, (o, i)) in out.chunks_exact_mut(oc).zip(input.chunks_exact(ic)).enumerate() {
        let g = from + step * (f + 1) as f32;
        for (a, b) in o.iter_mut().zip(i) { *a = b * g; }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn loudness_curve_matches_the_tuned_one() {
        let usual = curve(usual_quietest(15.0), 15.0);
        assert_eq!(gain(0.0, false, usual), 0.0);
        assert_eq!(gain(1.0, false, usual), 1.0);
        assert_eq!(gain(0.7, true, usual), 0.0);
        assert_eq!(gain(f32::NAN, false, usual), 0.0);
        assert_eq!(gain(9.0, false, usual), 1.0);
        assert!((gain(0.0625, false, usual) - 0.0118).abs() < 0.0002);
    }
    #[test]
    fn each_slider_moves_only_its_own_end() {
        let first = |q, l| l * gain(1.0 / STEPS, false, curve(q, l));
        for q in [0.0, 0.3, 0.6, 1.0] {
            for l in [5.0, 15.0, 40.0, 100.0] {
                assert!((first(q, l) / first(q, 5.0) - 1.0).abs() < 0.01, "the loudest slider moved the first step");
                let c = curve(q, l);
                for i in 0..16 { assert!(gain((i + 1) as f32 / 16.0, false, c) > gain(i as f32 / 16.0, false, c), "step {i} is not louder"); }
            }
        }
        assert!(first(1.0, 15.0) > 15.0 * first(0.0, 15.0));
    }
    #[test]
    fn scaling_slides_and_keeps_channels() {
        let mut o = [9.0; 8];
        scale(&[1.0, -1.0, 1.0, -1.0], 2, &mut o, 4, 0.0, 1.0);
        assert_eq!(o, [0.5, -0.5, 9.0, 9.0, 1.0, -1.0, 9.0, 9.0]);
        let mut short = [0.0; 2];
        scale(&[1.0; 64], 2, &mut short, 2, 0.5, 0.5);
        assert_eq!(short, [0.5, 0.5]);
        scale(&[], 2, &mut short, 2, 0.0, 1.0);
        assert_eq!(short, [0.5, 0.5]);
    }
}
