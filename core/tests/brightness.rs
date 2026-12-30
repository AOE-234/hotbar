//! The Dell rounds its level, so a key press landed on the level it already had and did nothing.
//! Here every level a monitor can report gets every key press. The Dell counts to 100. (To 50, small steps would still get lost.)
#[allow(dead_code)]
#[path = "../src/rules.rs"]
mod rules;
use rules::{join, monitor_nits, split, step};

/// What the user sees: the backlight, a whole number to the monitor, and how much the picture is dimmed.
fn seen(level: f32, max: u16) -> (u16, f32) { let (light, dim) = split(level); ((light * max as f32).round() as u16, dim) }

#[test]
fn every_press_changes_the_screen() {
    for max in [80, 100, 255] { for by in [1.0 / 16.0, 1.0 / 64.0, -1.0 / 16.0, -1.0 / 64.0] { for start in 0..=max {
        let mut level = join(start as f32 / max as f32, None);
        let end = if by > 0.0 { 1.0 } else { 0.0 };
        let mut presses = 0;
        while seen(level, max) != seen(end, max) {
            let next = step(level, by);
            let (was, now) = (seen(level, max), seen(next, max));
            let says = format!("{start} of {max}, press {presses} by {by}: {was:?} to {now:?}");
            assert!(if by > 0.0 { now > was && monitor_nits(next) > monitor_nits(level) } else { now < was && monitor_nits(next) < monitor_nits(level) }, "{says}");
            // The monitor answers with its whole number; the app remembers only how far it dimmed.
            level = join(now.0 as f32 / max as f32, Some(next));
            presses += 1;
            assert!(presses as f32 <= 1.0 / by.abs() + 1.0, "{says}: never arrives");
        }
    } } }
}
