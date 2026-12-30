//! Decisions with no hardware in them, so they can be tested.
use std::{collections::VecDeque, time::{Duration, Instant}};

pub const SOFT_FLOOR: f32 = 0.12;

/// Full brightness of the Dell S2725QS as measured by MonitorNerds (its box says 350).
const MONITOR_FULL: f32 = 338.0;
/// Backlight at its lowest setting. No published measurement was found; typical for a screen like this.
const MONITOR_LOW: f32 = 40.0;
/// Estimated light from the monitor. The backlight never goes fully dark, even at its lowest setting.
pub fn monitor_nits(level: f32) -> f32 {
    let (hw, soft) = split(level);
    (MONITOR_LOW + (MONITOR_FULL - MONITOR_LOW) * hw) * soft
}
/// Screens answer picture values on a 2.2 curve, so a share of light needs a larger share of signal.
pub fn signal(light: f32) -> f32 { light.clamp(0.0, 1.0).powf(1.0 / 2.2) }

/// One 0-1 brightness scale for a monitor: the top half is its own backlight, the bottom half dims the picture.
pub fn split(level: f32) -> (f32, f32) {
    let l = if level.is_finite() { level.clamp(0.0, 1.0) } else { 1.0 };
    if l >= 0.5 { ((l - 0.5) * 2.0, 1.0) } else { (0.0, SOFT_FLOOR + (1.0 - SOFT_FLOOR) * l * 2.0) }
}
pub fn join(backlight: f32, saved: Option<f32>) -> f32 {
    match saved { Some(s) if s < 0.5 && backlight <= 0.005 => s.max(0.0), _ => 0.5 + backlight.clamp(0.0, 1.0) / 2.0 }
}
/// This close to a mark counts as on it. Monitors round their level, and a press must always do something visible.
const NEAR: f32 = 0.25;
/// Moves by whole steps, landing on the marks as the Mac's own keys do.
pub fn step(level: f32, by: f32) -> f32 {
    let unit = by.abs();
    if unit <= 0.0 { return level; }
    let at = level / unit;
    let next = if by > 0.0 { (at + NEAR).floor() + 1.0 } else { (at - NEAR).ceil() - 1.0 };
    (next * unit).clamp(0.0, 1.0)
}

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Act { Leave, TurnOff, TurnOn }

/// With no screen left, macOS makes an invisible stand-in with the maker "unkn" and calls it active. Nobody can see it.
pub fn real_screen(builtin: bool, maker: u32) -> bool { builtin || maker != u32::from_be_bytes(*b"unkn") }
/// Only a monitor on a cable may replace the Mac's screen. Virtual screens and AirPlay have no place in the hardware.
pub fn counts(builtin: bool, maker: u32, has_place: bool) -> bool { !builtin && has_place && real_screen(builtin, maker) }

/// Should the Mac's own screen change? Without another working screen the answer is never "off".
pub fn screen(want_only_external: bool, externals: usize, mac_showing: bool, we_turned_it_off: bool, lid_shut: bool) -> Act {
    if want_only_external && externals > 0 {
        if mac_showing { Act::TurnOff } else { Act::Leave }
    } else if mac_showing { Act::Leave }
    // Nothing to look at and the lid open: turn it on, whoever turned it off.
    else if we_turned_it_off || (externals == 0 && !lid_shut) { Act::TurnOn } else { Act::Leave }
}

/// Stops a tug-of-war if something else keeps turning the screen back on.
#[derive(Default)]
pub struct Limiter(VecDeque<Instant>);
impl Limiter {
    pub fn allow(&mut self, now: Instant) -> bool {
        while self.0.front().is_some_and(|t| now.duration_since(*t) > Duration::from_secs(60)) { self.0.pop_front(); }
        if self.0.len() >= 4 { return false; }
        self.0.push_back(now);
        true
    }
    pub fn reset(&mut self) { self.0.clear(); }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn never_leaves_you_without_a_screen() {
        for want in [false, true] { for ours in [false, true] {
            for lid in [false, true] { assert_eq!(screen(want, 0, true, ours, lid), Act::Leave); }
            assert_eq!(screen(want, 0, false, ours, false), Act::TurnOn);
            assert_eq!(screen(want, 0, false, ours, true), if ours { Act::TurnOn } else { Act::Leave });
        } }
        for lid in [false, true] {
            assert_eq!(screen(false, 1, false, true, lid), Act::TurnOn);
            assert_eq!(screen(true, 1, true, false, lid), Act::TurnOff);
            assert_eq!(screen(true, 1, false, true, lid), Act::Leave);
            assert_eq!(screen(false, 1, false, false, lid), Act::Leave); // lid shut or another app: not ours to touch
        }
    }
    #[test]
    fn the_invisible_stand_in_is_not_a_monitor() {
        assert!(!real_screen(false, 0x756e6b6e)); // seen when the Dell was unplugged
        assert!(real_screen(false, 0x10ac)); // Dell
        assert!(real_screen(true, 0x756e6b6e));
    }
    #[test]
    fn only_a_monitor_on_a_cable_counts() {
        assert!(counts(false, 0x10ac, true)); // Dell
        assert!(!counts(true, 0x610, true)); // the Mac's own
        assert!(!counts(false, 0xF0F0, false)); // a virtual screen made by an app
        assert!(!counts(false, 0x6170706c, false)); // AirPlay
        assert!(!counts(false, 0x756e6b6e, true)); // the stand-in, whatever else macOS says of it
    }
    #[test]
    fn brightness_scale_matches_the_old_app() {
        assert_eq!(split(0.9375), (0.875, 1.0));
        assert_eq!(split(0.5), (0.0, 1.0));
        assert_eq!(split(0.0), (0.0, SOFT_FLOOR));
        assert_eq!(split(f32::NAN), (1.0, 1.0));
        assert_eq!(join(0.875, None), 0.9375);
        assert_eq!(join(0.0, Some(0.25)), 0.25);
        assert_eq!(join(0.4, Some(0.25)), 0.7); // changed on the monitor itself
    }
    #[test]
    fn nits_never_read_zero_and_always_rise() {
        assert_eq!(monitor_nits(1.0), 338.0);
        assert_eq!(monitor_nits(0.5), 40.0);
        assert!(monitor_nits(0.0) > 4.0);
        for i in 0..16 { assert!(monitor_nits((i + 1) as f32 / 16.0) > monitor_nits(i as f32 / 16.0)); }
        assert_eq!(signal(1.0), 1.0);
        assert!((signal(0.5).powf(2.2) - 0.5).abs() < 0.001);
    }
    #[test]
    fn steps_land_on_marks() {
        let s = 1.0 / 16.0;
        assert_eq!(step(0.9375, s), 1.0);
        assert_eq!(step(1.0, s), 1.0);
        assert_eq!(step(0.94, -s), 0.875); // 88 of 100 read back from the Dell
        assert_eq!(step(0.94, s), 1.0);
        assert_eq!(step(0.03, -s), 0.0);
        assert_eq!(step(0.0, -s), 0.0);
    }
    #[test]
    fn gives_up_a_tug_of_war() {
        let (mut l, t) = (Limiter::default(), Instant::now());
        for _ in 0..4 { assert!(l.allow(t)); }
        assert!(!l.allow(t));
        assert!(l.allow(t + Duration::from_secs(61)));
    }
}
