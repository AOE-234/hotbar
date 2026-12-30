//! Talks to a monitor's own controls over the video cable.
use crate::ffi::*;
use std::{ffi::CStr, sync::{Mutex, MutexGuard}, thread::sleep, time::Duration};

pub const BRIGHTNESS: u8 = 0x10;
pub const POWER: u8 = 0xD6;
pub const VOLUME: u8 = 0x62;
/// The screen worker and the sound worker share one cable. A question and its answer must not be split by the other's.
static CABLE: Mutex<()> = Mutex::new(());
fn cable() -> MutexGuard<'static, ()> { CABLE.lock().unwrap_or_else(|e| e.into_inner()) }

pub struct Monitor(Cf);

pub fn read_request(code: u8) -> [u8; 4] {
    let q = [0x82, 0x01, code];
    [q[0], q[1], q[2], q.iter().fold(0x6E ^ 0x51, |a, b| a ^ b)]
}
pub fn write_request(code: u8, v: u16) -> [u8; 6] {
    let q = [0x84, 0x03, code, (v >> 8) as u8, v as u8];
    [q[0], q[1], q[2], q[3], q[4], q.iter().fold(0x6E ^ 0x51, |a, b| a ^ b)]
}
/// Returns (current, maximum) only for a complete, matching, undamaged reply.
pub fn parse_reply(b: &[u8; 12], code: u8) -> Option<(u16, u16)> {
    let sum = b[..10].iter().fold(0x50, |a, x| a ^ x);
    (b[2] == 2 && b[3] == 0 && b[4] == code && sum == b[10])
        .then(|| (u16::from_be_bytes([b[8], b[9]]), u16::from_be_bytes([b[6], b[7]])))
}

/// Where this display hangs in the hardware tree. A screen without a cable has no place there.
pub fn place(display: DisplayId) -> Option<String> {
    let info = Cf::own(unsafe { display_info()?(display) })?;
    text(unsafe { CFDictionaryGetValue(info.raw(), Cf::str("IODisplayLocation").raw()) })
}

impl Monitor {
    /// Finds the control channel that belongs to this display, by its place in the hardware tree.
    pub fn open(display: DisplayId) -> Option<Monitor> {
        let want = place(display)?;
        let create = av_create()?;
        let plane = c"IOService";
        let mut it = 0;
        if unsafe { IORegistryEntryCreateIterator(IORegistryGetRootEntry(0), plane.as_ptr(), 1, &mut it) } != 0 { return None; }
        let (mut ours, mut found) = (false, None);
        loop {
            let e = unsafe { IOIteratorNext(it) };
            if e == 0 { break; }
            let mut name = [0; 128];
            unsafe { IORegistryEntryGetName(e, name.as_mut_ptr()) };
            let name = unsafe { CStr::from_ptr(name.as_ptr()) }.to_bytes();
            if name == b"AppleCLCD2" || name == b"IOMobileFramebufferShim" {
                let path = Cf::own(unsafe { IORegistryEntryCopyPath(e, plane.as_ptr()) }).and_then(|p| text(p.raw()));
                ours = path.as_deref() == Some(&want);
            } else if ours && name == b"DCPAVServiceProxy" {
                let loc = Cf::own(unsafe { IORegistryEntryCreateCFProperty(e, Cf::str("Location").raw(), std::ptr::null(), 0) }).and_then(|p| text(p.raw()));
                if loc.as_deref() == Some("External") { found = Cf::own(unsafe { create(std::ptr::null(), e) }).map(Monitor); }
            }
            unsafe { IOObjectRelease(e) };
            if found.is_some() { break; }
        }
        unsafe { IOObjectRelease(it) };
        found
    }
    pub fn read(&self, code: u8) -> Option<(u16, u16)> {
        let (r, w) = (av_read()?, av_write()?);
        for _ in 0..4 {
            let _ours = cable();
            let q = read_request(code);
            let sent = unsafe { w(self.0.raw(), 0x37, 0x51, q.as_ptr(), 4) };
            sleep(Duration::from_millis(50));
            let mut b = [0u8; 12];
            let got = unsafe { r(self.0.raw(), 0x37, 0x51, b.as_mut_ptr(), 12) };
            if sent == 0 && got == 0 && let Some(v) = parse_reply(&b, code) { return Some(v); }
            sleep(Duration::from_millis(40));
        }
        None
    }
    pub fn write(&self, code: u8, v: u16) -> bool {
        let Some(w) = av_write() else { return false };
        let q = write_request(code, v);
        let _ours = cable();
        let ok = unsafe { w(self.0.raw(), 0x37, 0x51, q.as_ptr(), 6) } == 0;
        sleep(Duration::from_millis(30));
        ok
    }
    /// Off is 4, on is 1. Checks the monitor's own answer; never repeats "off" to a monitor that stopped answering.
    pub fn power(&self, on: bool) -> bool {
        let want = if on { 1 } else { 4 };
        self.write(POWER, want);
        for _ in 0..3 {
            sleep(Duration::from_millis(350));
            match self.read(POWER) {
                Some((v, _)) if v == want => return true,
                None if !on => {}
                _ => { self.write(POWER, want); }
            }
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn packets_match_the_standard() {
        assert_eq!(read_request(0x10), [0x82, 0x01, 0x10, 0xAC]);
        assert_eq!(write_request(0x10, 50), [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A]);
    }
    #[test]
    fn damaged_or_wrong_replies_are_refused() {
        let mut b = [0x6E, 0x88, 2, 0, 0x10, 0, 0, 100, 0, 88, 0, 0];
        b[10] = b[..10].iter().fold(0x50, |a, x| a ^ x);
        assert_eq!(parse_reply(&b, 0x10), Some((88, 100)));
        assert_eq!(parse_reply(&b, 0x62), None);
        b[9] = 12;
        assert_eq!(parse_reply(&b, 0x10), None);
        assert_eq!(parse_reply(&[0; 12], 0x10), None);
    }
}
