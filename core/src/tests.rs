//! Stories played on the pretend Mac, with the real screen worker and the real guard.
use crate::{Screen, Sound, audio::gain, get, pretend::*, state};

/// At the desk: only the Dell wanted, so the Mac's screen is off and a guard watches it.
fn desk() -> Mac {
    let m = Mac::new(&[DELL]);
    m.open_app(true);
    m.pass(10.0);
    assert!(!m.mac_screen() && m.guards() == 1, "the Mac's screen should be off, with one guard\n{}", m.story());
    m
}
/// What the menu says must be so.
#[track_caller]
fn menu_is_right(m: &Mac) { assert_eq!(state().s.mac_screen_off, !m.mac_screen(), "the menu is wrong about the Mac's screen\n{}", m.story()); }
#[track_caller]
fn stays_on(m: &Mac) { m.pass(60.0); assert!(m.mac_screen(), "the Mac's screen went off again\n{}", m.story()); }

#[test]
fn unplug_then_lid_closed_and_wake() {
    for app in ["fine", "stuck", "dead"] {
        let m = desk();
        m.unplug(DELL);
        match app { "stuck" => m.freeze_app(), "dead" => m.kill_app(), _ => {} }
        m.pass(1.7);
        if app == "fine" { m.mac_screen_within(0.0); }
        // The lid closes and opens again; the clocks stand still in sleep.
        m.lid(true);
        m.pass(2.0);
        m.lid(false);
        m.wakes();
        m.mac_screen_within(6.0);
        stays_on(&m);
    }
}
#[test]
fn off_and_on_at_the_desk() {
    let m = desk();
    menu_is_right(&m);
    m.pass(600.0);
    assert!(!m.mac_screen() && m.set(|w| w.asked_on.is_empty()), "it must stay off for as long as the user wants\n{}", m.story());
    m.only_external(false);
    m.mac_screen_within(1.0);
    m.pass(5.0);
    assert_eq!(m.guards(), 0);
    menu_is_right(&m);
    m.only_external(true);
    m.pass(5.0);
    assert!(!m.mac_screen() && m.guards() == 1);
    menu_is_right(&m);
}
/// The app ends while the choice is still being carried out, and the login item starts it again.
#[test]
fn a_choice_cut_short_ends_with_the_screen_on() {
    for on_first in [true, false] {
        let m = Mac::new(&[DELL]);
        m.open_app(on_first);
        m.pass(10.0);
        m.only_external(!on_first);
        // "Off" has just been asked for, and "on" not yet seen.
        m.pass(0.35);
        m.kill_app();
        m.pass(1.0);
        m.open_app(get("only_external").unwrap());
        m.pass(5.0);
        stays_on(&m);
    }
}
/// The user's "on" waits while the engine is busy, and the app ends before it is read.
#[test]
fn on_is_kept_even_if_nobody_reads_it() {
    // Pressed just after a start, while the old choice is being carried out.
    let m = Mac::new(&[DELL]);
    m.open_app(true);
    m.pass(0.2);
    m.only_external(false);
    m.pass(0.2);
    m.kill_app();
    m.pass(1.0);
    m.open_app(get("only_external").unwrap());
    m.pass(5.0);
    stays_on(&m);
}
/// "Off", and "on" right behind it: "off" saves itself last, over the "on" that waits. The app may end at any moment after.
#[test]
fn on_right_behind_off_is_kept() {
    for twentieths in 1..60 {
        let m = Mac::new(&[DELL]);
        m.open_app(false);
        m.pass(5.0);
        m.only_external(true);
        m.pass(0.2);
        m.only_external(false);
        m.pass(twentieths as f64 / 20.0);
        m.kill_app();
        m.pass(1.0);
        m.open_app(get("only_external").unwrap());
        m.pass(5.0);
        stays_on(&m);
    }
}
#[test]
fn quitting_brings_it_back() {
    let m = desk();
    let (done, _heard) = std::sync::mpsc::channel();
    m.send(Screen::Quit(done));
    m.mac_screen_within(1.0);
    m.kill_app();
    stays_on(&m);
    assert_eq!(m.guards(), 0);
}
#[test]
fn a_loose_cable_ends_with_the_screen_on() {
    let m = desk();
    for _ in 0..6 { m.unplug(DELL); m.pass(1.0); m.plug(DELL); m.pass(4.0); }
    assert!(m.dark() < 1.0, "{}", m.story());
    stays_on(&m);
    assert!(!state().s.only_external);
}
#[test]
fn no_guard_no_switching_off() {
    let m = Mac::new(&[DELL]);
    m.set(|w| w.guard_cannot_start = true);
    m.open_app(true);
    stays_on(&m);
    assert!(!state().s.only_external && !state().dell_note.is_empty());
}

#[test]
fn a_virtual_screen_or_tv_never_turns_the_only_screen_off() {
    for other in [VIRTUAL, AIRPLAY] {
        let m = Mac::new(&[]);
        m.open_app(true);
        m.pass(5.0);
        m.plug(other);
        stays_on(&m);
        assert_eq!(m.dark(), 0.0);
    }
}
#[test]
fn the_dells_place_is_known_late() {
    let m = Mac::new(&[]);
    m.open_app(true);
    m.pass(5.0);
    m.set(|w| w.dell_place_at = secs(9.0));
    m.plug(DELL);
    m.pass(3.9);
    assert!(m.mac_screen());
    m.pass(5.0);
    assert!(!m.mac_screen() && m.guards() == 1, "nothing looked again\n{}", m.story());
    menu_is_right(&m);
}
#[test]
fn a_screen_that_never_gets_a_place_is_not_looked_at_for_ever() {
    let m = Mac::new(&[]);
    m.open_app(true);
    m.pass(5.0);
    m.plug(VIRTUAL);
    m.pass(60.0);
    let looks = m.set(|w| w.monitor_asked);
    assert!((2..=5).contains(&looks), "{looks} looks");
    m.pass(600.0);
    assert!(m.mac_screen() && m.set(|w| w.monitor_asked) == looks);
}
#[test]
fn unplugging_with_a_virtual_screen_left() {
    for stuck in [false, true] {
        let m = Mac::new(&[DELL, VIRTUAL]);
        m.open_app(true);
        m.pass(10.0);
        assert!(!m.mac_screen());
        if stuck { m.freeze_app(); }
        m.unplug(DELL);
        m.mac_screen_within(6.0);
        stays_on(&m);
    }
}

/// Switching off goes wrong in some way; later the user unplugs, presses "on", or the app dies too.
fn after_a_bad_switch_off(takes: f64, trouble: impl Fn(&mut World)) {
    for then in ["nothing", "unplug", "press", "unplug at once", "die at once"] {
        let m = Mac::new(&[DELL]);
        m.set(|w| { w.off_takes = secs(takes); trouble(w); });
        m.open_app(false);
        m.pass(5.0);
        m.only_external(true);
        m.pass(if then.ends_with("at once") { 2.7 } else { takes + 10.0 });
        match then {
            "press" => m.only_external(false),
            "nothing" => {}
            _ => { if then == "die at once" { m.kill_app(); } m.unplug(DELL); }
        }
        // The slow switch-off may still be on its way.
        m.pass(takes);
        m.mac_screen_within(6.0);
        stays_on(&m);
        if then != "die at once" { menu_is_right(&m); assert_eq!(m.guards(), 0, "{}", m.story()); }
    }
}
#[test] fn switching_off_reports_an_error_but_happens() { for takes in [0.3, 5.0] { after_a_bad_switch_off(takes, |w| w.off_says_error = true); } }
#[test] fn switching_off_takes_2_seconds() { after_a_bad_switch_off(2.1, |_| ()); }
#[test] fn switching_off_takes_5_seconds() { after_a_bad_switch_off(5.0, |_| ()); }
#[test] fn switching_off_takes_10_seconds() { after_a_bad_switch_off(10.0, |_| ()); }
#[test] fn switching_off_is_slow_and_the_first_on_is_refused() { after_a_bad_switch_off(8.0, |w| w.on_fails = 1); }
#[test]
fn switching_off_is_slow_and_the_first_on_is_ignored() {
    // All inside the 12 s that the guard stays on.
    for takes in [3.0, 4.2, 12.0] { after_a_bad_switch_off(takes, |w| { w.on_fails = 1; w.on_fails_silently = true; }); }
}
#[test]
fn the_lid_shuts_during_a_slow_switch_off() {
    let m = Mac::new(&[DELL]);
    m.set(|w| w.off_takes = secs(12.0));
    m.open_app(false);
    m.pass(5.0);
    m.only_external(true);
    m.pass(1.0);
    m.lid(true);
    m.pass(3.0);
    m.lid(false);
    m.pass(15.0);
    stays_on(&m);
    menu_is_right(&m);
}

#[test]
fn off_is_chosen_again_just_as_a_slow_switch_off_lands() {
    let m = Mac::new(&[DELL]);
    m.set(|w| { w.off_takes = secs(3.0); w.on_fails = 1; w.on_fails_silently = true; });
    m.open_app(false);
    m.pass(5.0);
    m.only_external(true);
    m.pass(3.5);
    assert!(!m.mac_screen(), "the slow switch-off should have landed\n{}", m.story());
    m.only_external(true);
    m.pass(10.0);
    assert!(!m.mac_screen(), "{}", m.story());
    menu_is_right(&m);
    m.kill_guard();
    m.pass(12.0);
    assert_eq!(m.guards(), 1, "nobody watches the screen\n{}", m.story());
}

#[test]
fn off_is_chosen_while_the_screen_is_dark_already() {
    // Dark before the app started, so not known as ours.
    let m = Mac::new(&[DELL]);
    m.lid(true);
    m.already_off();
    m.open_app(false);
    m.pass(5.0);
    m.lid(false);
    m.pass(5.0);
    m.only_external(true);
    m.pass(5.0);
    menu_is_right(&m);
    assert_eq!(m.guards(), 1, "nobody watches the screen\n{}", m.story());
    m.kill_app();
    m.unplug(DELL);
    m.mac_screen_within(6.0);
}

#[test]
fn a_second_bad_switch_off_with_the_lid_shut_in_the_middle() {
    let m = Mac::new(&[DELL]);
    m.set(|w| w.off_takes = secs(5.0));
    m.open_app(false);
    m.pass(5.0);
    m.only_external(true);
    m.pass(40.0);
    m.set(|w| { w.off_takes = secs(12.0); w.on_fails = 1; });
    m.only_external(true);
    // The first "on" has just been refused.
    m.pass(2.5);
    m.lid(true);
    m.pass(1.0);
    m.lid(false);
    m.pass(20.0);
    stays_on(&m);
    menu_is_right(&m);
}

#[test]
fn started_with_the_lid_shut_and_the_screen_missing() {
    for (others, press) in [(&[][..], "no"), (&[], "shut"), (&[], "open"), (&[DELL], "shut"), (&[DELL], "open")] {
        let m = Mac::new(others);
        m.lid(true);
        m.already_off();
        m.open_app(false);
        m.pass(5.0);
        if press == "shut" { m.only_external(false); m.pass(5.0); }
        m.lid(false);
        if press == "open" { m.pass(0.5); m.only_external(false); }
        println!("{} others, press: {press}", others.len());
        m.mac_screen_within(6.0);
        stays_on(&m);
        menu_is_right(&m);
    }
}

#[test]
fn a_dead_guard_is_replaced() {
    let m = desk();
    let asked = m.set(|w| w.monitor_asked);
    m.pass(300.0);
    assert_eq!(m.set(|w| w.monitor_asked), asked, "a quiet look must not talk to the monitor");
    m.kill_guard();
    m.pass(12.0);
    assert_eq!(m.guards(), 1, "nobody watches the screen\n{}", m.story());
    m.kill_app();
    m.unplug(DELL);
    m.mac_screen_within(6.0);
}
#[test]
fn a_guard_that_keeps_dying_turns_the_screen_on() {
    let m = desk();
    for _ in 0..8 { m.kill_guard(); m.pass(11.0); }
    assert!(m.mac_screen() && !state().s.only_external, "{}", m.story());
}

/// The app dies at its first, second, third ... question to macOS, and the user unplugs then or later.
fn dying_at_every_step(from: bool, off_takes: f64) {
    for unplug_after in [0.0, 5.0] {
        for step in 1.. {
            let m = Mac::new(&[DELL]);
            m.open_app(from);
            m.pass(10.0);
            m.set(|w| w.off_takes = secs(off_takes));
            m.kill_app_at(step);
            m.only_external(!from);
            for _ in 0..80 { if !m.app_gone() { m.pass(0.1); } }
            if !m.app_gone() { assert!(step > 20, "only {step} steps"); break; }
            m.pass(unplug_after);
            m.unplug(DELL);
            m.pass(off_takes);
            m.mac_screen_within(6.0);
            m.pass(20.0);
            assert!(m.mac_screen(), "died at step {step}\n{}", m.story());
        }
    }
}
#[test] fn the_app_dies_while_switching_off() { dying_at_every_step(false, 0.3); }
#[test] fn the_app_dies_while_switching_off_slowly() { dying_at_every_step(false, 1.5); }
#[test] fn the_app_dies_while_switching_on() { dying_at_every_step(true, 0.3); }

#[test]
fn turning_on_fails_a_few_times() {
    for silent in [false, true] { for stuck in [false, true] { for (fails, limit) in [(1, 6.0), (5, 11.0), (20, 30.0)] {
        let m = desk();
        m.set(|w| { w.on_fails = fails; w.on_fails_silently = silent; });
        if stuck { m.freeze_app(); }
        m.unplug(DELL);
        m.mac_screen_within(limit);
        stays_on(&m);
    } } }
}
#[test]
fn every_request_leaves_a_line_but_only_afterwards() {
    let m = desk();
    m.set(|w| w.on_fails = 1);
    m.unplug(DELL);
    m.mac_screen_within(2.0);
    m.pass(1.0);
    let story = m.story();
    let mut then = story.lines().skip_while(|l| !l.ends_with("screens now [9]")).skip(1);
    assert!(then.next().is_some_and(|l| l.ends_with("asks for Mac screen on")), "{story}");
    assert!(then.next().is_some_and(|l| l.ends_with("asked for the Mac's screen on: pretend refusal")), "{story}");
    assert!(then.any(|l| l.ends_with("writes: the Mac's screen is on")), "{story}");
}
/// Printing ends the program when nobody can hear it, for example after its Terminal window was closed.
#[test]
fn the_engine_never_prints_errors() {
    for code in [include_str!("lib.rs"), include_str!("real.rs"), include_str!("rules.rs"), include_str!("audio.rs"), include_str!("ddc.rs"), include_str!("ffi.rs")] { assert!(!code.contains("eprint")); }
}

#[test]
fn the_saved_layout_is_a_rare_last_resort() {
    let m = desk();
    m.freeze_app();
    m.set(|w| w.on_fails = 200);
    m.unplug(DELL);
    m.pass(100.0);
    let at = m.set(|w| w.layout_restored.clone());
    assert!(at.len() >= 3 && at.windows(2).all(|t| t[1] - t[0] >= secs(30.0)), "saved layout asked for at {at:?}");
}
#[test]
fn the_lid_shuts_while_turning_on() {
    for tenths in 1..30 {
        let m = desk();
        m.set(|w| w.on_fails = 4);
        m.unplug(DELL);
        m.pass(tenths as f64 / 10.0);
        m.lid(true);
        m.set(|w| w.asked_on.clear());
        m.pass(20.0);
        assert!(m.set(|w| w.layout_restored.is_empty() && w.asked_on.is_empty()), "asked although the lid was shut\n{}", m.story());
        m.lid(false);
        m.wakes();
        m.mac_screen_within(6.0);
        stays_on(&m);
    }
}

#[test]
fn macos_is_never_asked_while_the_keys_wait() {
    let m = desk();
    m.only_external(false);
    m.pass(5.0);
    m.unplug(DELL);
    m.pass(5.0);
    assert_eq!(m.set(|w| w.asked_under_lock), 0);
}
#[test]
fn a_mistake_in_the_screen_worker() {
    let m = desk();
    m.break_app();
    m.send(Screen::Refresh);
    m.mac_screen_within(6.0);
    m.pass(1.0);
    assert!(m.app_gone(), "the app must end, or nobody restarts it\n{}", m.story());
    // The login item starts it again, and it must not blink off and on for ever.
    m.open_app(get("only_external").unwrap());
    stays_on(&m);
}

#[test]
fn the_last_volume_wins() {
    let m = Mac::new(&[DELL]);
    m.open_sound();
    m.sound(Sound::TakeOver(true));
    m.pass(1.0);
    for s in [Sound::Refresh, Sound::Set(0.2), Sound::Set(0.8)] { m.sound(s); }
    m.pass(2.0);
    assert_eq!(state().s.volume, 0.8);
    let s = state().s;
    assert_eq!(m.set(|w| w.level), Some(gain(0.8, false, crate::audio::curve(s.quietest, s.loudest))));
}
/// The Dell's own volume was 5 of 100 and Hotbar only turns down, so 100% was quiet too.
#[test]
fn the_monitor_is_only_loud_while_we_turn_it_down() {
    let m = Mac::new(&[DELL]);
    m.set(|w| w.speaker = 15);
    m.open_sound();
    m.sound(Sound::TakeOver(true));
    m.pass(1.0);
    let loudest = || state().s.loudest;
    assert_eq!((loudest(), m.set(|w| w.speaker)), (15.0, 15), "the first time it stays as it is");
    assert!(state().s.loudest_ready);
    m.set(|w| w.blasts = 0);
    for v in [20.0, 30.0, 400.0, 40.0] { m.sound(Sound::Loudest(v)); }
    m.pass(1.0);
    assert_eq!((loudest(), m.set(|w| w.speaker), get("loudest")), (40.0, 40, Some(40.0)));
    m.sound(Sound::Rebuild);
    m.pass(1.0);
    assert_eq!(m.set(|w| w.speaker), 40, "back after a new start of the sound");
    m.sound(Sound::TakeOver(false));
    m.pass(1.0);
    assert_eq!(m.set(|w| w.speaker), 5);
    // It wakes slowly: tried until it answers.
    m.set(|w| w.speaker_silent_for(7.0));
    m.sound(Sound::TakeOver(true));
    m.pass(12.0);
    assert_eq!(m.set(|w| w.speaker), 40);
    let (tx, _rx) = std::sync::mpsc::channel();
    m.sound(Sound::Quit(tx));
    m.pass(1.0);
    assert_eq!((m.set(|w| w.speaker), m.set(|w| w.blasts), get("loudest")), (5, 0, Some(40.0)), "\n{}", m.story());
}
#[test]
fn sound_that_will_not_start_is_tried_for_as_long_as_the_dell_is_there() {
    let m = Mac::new(&[DELL]);
    m.set(|w| w.sound_fails = u32::MAX);
    m.open_sound();
    m.sound(Sound::TakeOver(true));
    m.pass(25.0);
    assert_eq!(m.set(|w| w.sound_starts.len()), 11, "ten quick tries after the first");
    m.pass(300.0);
    let starts = m.set(|w| w.sound_starts.clone());
    assert!(starts.len() >= 20 && starts[11..].windows(2).all(|t| t[1] - t[0] >= secs(30.0)), "{starts:?}");
    m.set(|w| w.sound_fails = 0);
    m.pass(31.0);
    assert!(m.set(|w| w.level.is_some()) && state().s.volume_ready);
    // Gone: nothing left to try.
    m.set(|w| { w.sound_fails = u32::MAX; w.dell_has_sound = false; });
    m.sound(Sound::Refresh);
    m.pass(1.0);
    let tried = m.set(|w| w.sound_starts.len());
    m.pass(300.0);
    assert_eq!(m.set(|w| w.sound_starts.len()), tried);
}

#[test]
fn the_loudest_slider_never_lets_more_out_than_asked() {
    for volume in [1.0 / 16.0, 0.5, 1.0] {
        let m = Mac::new(&[DELL]);
        m.open_sound();
        m.sound(Sound::TakeOver(true));
        m.sound(Sound::Set(volume));
        m.pass(1.0);
        let asked = |loudest: f32| loudest * gain(volume, false, crate::audio::curve(state().s.quietest, loudest)) * 1.02;
        for (from, to) in [(5.0, 100.0), (100.0, 5.0), (5.0, 40.0)] {
            m.set(|w| w.peak = 0.0);
            m.sound(Sound::Loudest(to));
            m.pass(1.0);
            let peak = m.set(|w| w.peak);
            assert!(peak <= asked(from).max(asked(to)), "volume {volume}, {from} to {to}: {peak}\n{}", m.story());
        }
        // The monitor stays loud whatever it is told.
        m.set(|w| w.speaker_stuck = true);
        m.sound(Sound::Loudest(5.0));
        m.pass(3.0);
        let out = m.set(|w| w.level.unwrap() * w.speaker as f32);
        assert!(out <= asked(5.0), "volume {volume}: {out}");
        m.set(|w| w.speaker_stuck = false);
        m.pass(60.0);
        assert_eq!(m.set(|w| w.speaker), 5, "tried until it works");
    }
}
/// Unplugged while it is loud, it comes back loud. It must be turned down before sound goes there, also when ours cannot start.
#[test]
fn a_monitor_that_returns_loud_is_turned_down_first() {
    for (slow, broken) in [(0.0, false), (5.0, false), (0.0, true), (5.0, true)] {
        let m = Mac::new(&[DELL]);
        m.open_app(false);
        m.open_sound();
        m.sound(Sound::TakeOver(true));
        m.sound(Sound::Loudest(40.0));
        m.pass(2.0);
        assert_eq!(m.set(|w| w.speaker), 40);
        m.set(|w| w.dell_has_sound = false);
        m.unplug(DELL);
        m.sound(Sound::Refresh);
        m.pass(5.0);
        m.set(|w| { w.speaker = 40; w.speaker_silent_for(slow); if broken { w.sound_fails = u32::MAX; } });
        m.plug(DELL);
        m.pass(0.7);
        assert_eq!(crate::dc_sound_calm(), slow == 0.0, "slow {slow}\n{}", m.story());
        m.pass(slow + 3.0);
        assert!(crate::dc_sound_calm() && m.set(|w| w.speaker) == 5, "\n{}", m.story());
        m.set(|w| w.dell_has_sound = true);
        m.sound(Sound::Refresh);
        m.pass(3.0);
        assert_eq!(m.set(|w| w.speaker), if broken { 5 } else { 40 }, "\n{}", m.story());
    }
}

/// It answers, but stays loud whatever it is told.
#[test]
fn a_monitor_that_will_not_turn_down_never_plays_loud_without_us() {
    let m = Mac::new(&[DELL]);
    m.open_sound();
    m.sound(Sound::TakeOver(true));
    m.sound(Sound::Loudest(100.0));
    m.pass(2.0);
    m.set(|w| { w.speaker_stuck = true; w.blasts = 0; });
    m.sound(Sound::Rebuild);
    m.pass(5.0);
    // The new session cannot start either: the old one goes on.
    m.set(|w| w.sound_fails = 3);
    m.sound(Sound::Rebuild);
    m.pass(1.0);
    assert!(state().s.volume_ready && m.set(|w| w.level.is_some()));
    m.pass(20.0);
    assert_eq!((m.set(|w| w.blasts), m.set(|w| w.sound_fails)), (0, 0));
    // No sound may be sent to it for as long as nobody turns it down.
    m.set(|w| w.dell_has_sound = false);
    m.sound(Sound::Refresh);
    m.pass(300.0);
    assert!(!crate::dc_sound_calm());
    m.set(|w| w.speaker_stuck = false);
    m.pass(31.0);
    assert!(crate::dc_sound_calm() && m.set(|w| w.speaker) == 5);
}

/// Anything may happen, in any order. Afterwards an open Mac shows a picture, and the user's own "on" and an unplug both work.
#[test]
fn two_hundred_muddled_days() {
    // Not many more: programs that ended keep their threads, and the Mac allows a process about 12,000.
    for seed in 1..=200u64 {
        let mut x = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15);
        let mut roll = |n: u64| { x ^= x << 13; x ^= x >> 7; x ^= x << 17; x % n };
        let (mut dell, mut lid, mut tv) = (roll(4) > 0, false, false);
        let m = Mac::new(if dell { &[DELL] } else { &[] });
        m.set(|w| { w.off_takes = secs([0.3, 0.3, 1.9, 2.1, 5.0][roll(5) as usize]); w.off_says_error = roll(8) == 0; });
        m.open_app(roll(4) > 0);
        for _ in 0..12 {
            m.pass([0.05, 0.3, 1.0, 2.5, 12.0][roll(5) as usize]);
            match roll(10) {
                0 | 1 => { dell = !dell; if dell { m.plug(DELL) } else { m.unplug(DELL) } }
                2 => { tv = !tv; if tv { m.plug(AIRPLAY) } else { m.unplug(AIRPLAY) } }
                3 | 4 => { lid = !lid; m.lid(lid); m.wakes(); }
                5 | 6 => m.only_external(roll(2) == 0),
                7 => m.kill_guard(),
                8 => m.set(|w| { w.on_fails = roll(8) as u32; w.on_fails_silently = roll(2) == 0; }),
                // The login item starts it again.
                _ => { m.kill_app(); m.pass(1.0); m.open_app(get("only_external").unwrap()); }
            }
        }
        m.lid(false);
        m.wakes();
        m.pass(40.0);
        assert!(m.picture(), "seed {seed}: no picture\n{}", m.story());
        println!("seed {seed}");
        if roll(2) == 0 { m.only_external(false) } else { m.unplug(DELL) }
        m.mac_screen_within(20.0);
        stays_on(&m);
    }
}

/// Started with the lid shut, it asked the Dell something every 2 seconds for as long as the lid stayed shut.
#[test]
fn started_with_the_lid_shut_it_comes_to_rest() {
    let m = Mac::new(&[DELL]);
    m.lid(true);
    m.open_app(false);
    m.pass(10.0);
    let asked = m.set(|w| w.monitor_asked);
    m.pass(300.0);
    assert_eq!(m.set(|w| w.monitor_asked), asked, "{}", m.story());
}

/// Turned off from the menu and plugged in again, the Dell was on but the menu still offered to turn it on.
#[test]
fn a_monitor_that_appears_is_on() {
    let m = Mac::new(&[DELL]);
    m.open_app(false);
    m.pass(5.0);
    m.send(Screen::Power(false));
    m.pass(5.0);
    assert!(crate::state().s.monitor_off, "The user just turned it off");
    m.unplug(DELL);
    m.pass(5.0);
    m.plug(DELL);
    m.pass(5.0);
    assert!(!crate::state().s.monitor_off, "{}", m.story());
    // It may show before it answers over its cable. Opening the menu looks again.
    m.send(Screen::Power(false));
    m.unplug(DELL);
    m.pass(5.0);
    m.set(|w| w.dell_answers_at = secs(30.0));
    m.plug(DELL);
    m.pass(30.0);
    m.send(Screen::Refresh);
    m.pass(5.0);
    assert!(!crate::state().s.monitor_off, "{}", m.story());
}

/// A value that could not be saved was never tried again, because the app already knew it. After a crash the Mac's screen would go off again.
#[test]
fn a_failed_save_is_tried_again() {
    let _m = Mac::new(&[DELL]);
    let file = std::env::temp_dir().join(format!("hotbar-save-{}", std::process::id()));
    crate::settings().path = "/no such folder/settings.txt".into();
    crate::put("only_external", false);
    crate::settings().path = file.to_string_lossy().into_owned();
    crate::put("only_external", false);
    crate::settings().path.clear();
    assert_eq!(std::fs::read_to_string(&file).unwrap_or_default(), "only_external=false\n");
    std::fs::remove_file(&file).unwrap();
}

/// A slider sent the Dell the level it already had, 30 ms each, and saved the settings at every bit of the way.
#[test]
fn a_slider_sends_and_saves_only_what_changed() {
    let m = Mac::new(&[DELL]);
    m.open_app(false);
    m.pass(5.0);
    let file = std::env::temp_dir().join(format!("hotbar-slider-{}", std::process::id()));
    crate::settings().path = file.to_string_lossy().into_owned();
    let mut saves = 0;
    for i in 0..=400 {
        m.send(Screen::Set(DELL.id, 0.5 + i as f32 / 800.0));
        m.pass(0.1);
        saves += std::fs::remove_file(&file).is_ok() as u32;
    }
    crate::settings().path.clear();
    // From 88 down to 0 at once, then up through its hundred levels.
    assert_eq!(m.set(|w| (w.backlight, w.monitor_told, saves)), (100, 101, 1), "level, messages to the Dell, times saved");
}

/// Below half, only a darkened picture makes the Dell darker, and macOS forgets that.
#[test]
fn a_very_low_brightness_comes_back() {
    let m = Mac::new(&[DELL]);
    m.open_app(false);
    m.pass(5.0);
    m.send(Screen::Set(DELL.id, 0.3));
    m.pass(1.0);
    let low = m.set(|w| w.dimmed);
    assert!(low.is_some_and(|f| f < 1.0) && m.set(|w| w.backlight) == 0);
    for after in ["sleep", "a restart"] {
        if after == "sleep" { m.wakes(); } else { m.kill_app(); m.open_app(false); }
        m.set(|w| w.dimmed = None);
        m.pass(5.0);
        assert_eq!(m.set(|w| w.dimmed), low, "after {after}");
    }
    m.send(Screen::Set(DELL.id, 0.8));
    m.pass(1.0);
    assert_eq!(m.set(|w| (w.backlight, w.dimmed)), (60, None));
}
