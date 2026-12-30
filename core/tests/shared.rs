//! Things written down twice, in the engine and in the app or the booster, must say the same.
use std::{collections::BTreeMap, fs};

fn read(path: &str) -> String { fs::read_to_string(format!("{}/../{path}", env!("CARGO_MANIFEST_DIR"))).unwrap_or_else(|e| panic!("{path}: {e}")) }
/// All of the engine, without comments, on one line.
fn engine() -> String {
    let mut files: Vec<_> = fs::read_dir(concat!(env!("CARGO_MANIFEST_DIR"), "/src")).unwrap().map(|f| f.unwrap().path()).collect();
    files.sort();
    files.iter().map(|f| flat(&fs::read_to_string(f).unwrap())).collect()
}
fn flat(s: &str) -> String { s.lines().map(|l| l.split("//").next().unwrap()).flat_map(str::split_whitespace).collect::<Vec<_>>().join(" ") }
/// The text between `a` and the next `b`, for every `a`.
fn between<'a>(s: &'a str, a: &'a str, b: &'a str) -> impl Iterator<Item = &'a str> { s.split(a).skip(1).map(move |r| r.split(b).next().unwrap()) }

/// "uint32_t displays[8]" in C becomes ("displays", "[u32; 8]"), as Rust writes it.
fn from_c(s: &str) -> (String, String) {
    let s = s.replace('*', " * ");
    let mut words: Vec<_> = s.split_whitespace().collect();
    let name = words.pop().unwrap();
    let kind = match words.join(" ").as_str() {
        "uint32_t" => "u32", "int32_t" => "i32", "float" => "f32", "char" => "c_char", "const char *" => "*const c_char", "DCCallback" => "Callback", "void" => "()",
        k @ ("bool" | "DCState" | "DCDisplay") => k,
        k => panic!("core.h uses \"{k}\", which this check does not know"),
    }.to_string();
    match name.split_once('[') { Some((n, size)) => (n.into(), format!("[{kind}; {}]", size.trim_end_matches(']'))), None => (name.into(), kind) }
}
fn from_rust(s: &str) -> (String, String) {
    let (name, kind) = s.trim().trim_start_matches("pub ").split_once(':').unwrap_or_else(|| panic!("not understood: {s}"));
    (name.into(), kind.trim().into())
}
fn list(s: &str, by: char, one: fn(&str) -> (String, String)) -> Vec<(String, String)> { s.split(by).filter(|p| !matches!(p.trim(), "" | "void")).map(one).collect() }
/// Only the kinds: a function may call its inputs what it likes.
fn kinds(v: Vec<(String, String)>) -> Vec<String> { v.into_iter().map(|p| p.1).collect() }

#[test]
fn the_app_and_the_engine_agree_on_every_call() {
    // These live in ColorMode.m and Signals.c; build.zsh has the C compiler compare them.
    let mut header = flat(&read("app/core.h"));
    for theirs in ["int dc_best_color(bool status_only);", "int dc_signals(void);", "bool dc_obeys(DCSignal s);", "bool dc_must_end(void);"] { header = header.replace(theirs, ""); }
    assert!(flat(&read("app/main.swift")).contains(" Ending.listen() "), "the app does not listen for signals");
    let mut c = BTreeMap::new();
    for s in header.split(';').map(str::trim).filter(|s| s.contains(" dc_") && s.ends_with(')')) {
        let (head, inputs) = s.trim_end_matches(')').split_once('(').unwrap();
        let (name, back) = from_c(head);
        c.insert(name, (kinds(list(inputs, ',', from_c)), back));
    }
    let engine = engine();
    let mut rust = BTreeMap::new();
    for s in between(&engine, "extern \"C\" fn dc_", "{") {
        let (name, rest) = s.split_once('(').unwrap();
        let (inputs, back) = rest.rsplit_once(')').unwrap();
        let back = back.trim().trim_start_matches("->").trim();
        rust.insert(format!("dc_{name}"), (kinds(list(inputs, ',', from_rust)), if back.is_empty() { "()" } else { back }.to_string()));
    }
    assert!(c.len() > 10, "core.h was not understood");
    assert_eq!(c, rust, "\ncore.h (left) and the engine (right) differ");

    let c = kinds(list(between(&header, "(*DCCallback)(", ")").next().unwrap(), ',', from_c));
    let rust = kinds(list(between(&engine, "type Callback = extern \"C\" fn(", ")").next().unwrap(), ',', from_rust));
    assert_eq!(c, rust, "\nthe callback");
}
#[test]
fn the_app_and_the_engine_agree_on_what_they_share() {
    let (header, engine) = (flat(&read("app/core.h")), engine());
    for name in ["DCDisplay", "DCState"] {
        let c = header.split(&format!("}} {name};")).next().unwrap().rsplit("typedef struct {").next().unwrap();
        let (before, rust) = engine.split_once(&format!("pub struct {name} {{")).unwrap();
        assert!(before.rsplit(['}', ';']).next().unwrap().contains("#[repr(C)]"), "{name} must keep the order C expects");
        assert_eq!(list(c, ';', from_c), list(rust.split('}').next().unwrap(), ',', from_rust), "\n{name} in core.h (left) and in the engine (right)");
    }
    let mut seen = 0;
    for s in between(&header, "static const uint32_t DC_", ";") {
        assert!(engine.contains(&format!("const {}: u32 = {};", s.split_once(" = ").unwrap().0, s.split_once(" = ").unwrap().1)), "DC_{s} is something else in the engine");
        seen += 1;
    }
    assert_eq!(seen, 3);
}
/// Both threads get their time to put things back before macOS ends the app. Its own limit is 5 seconds.
#[test]
fn macos_waits_for_the_engine_to_stop() {
    let (engine, setup) = (engine(), read("app/Setup.swift"));
    let stop = between(&engine, "fn dc_stop()", "#[unsafe(no_mangle)]").next().unwrap();
    let number = |s: &str, a, b| -> u32 { between(s, a, b).next().and_then(|n| n.trim().parse().ok()).unwrap_or_else(|| panic!("no number after {a}")) };
    let (ours, macos) = (number(stop, "in 0..", "{") * number(stop, "from_secs(", ")"), number(&setup, "\"ExitTimeOut\":", ","));
    assert!(macos > ours, "macOS ends Hotbar after {macos} s, but the engine may need {ours} s");
}
/// The menu hides one note while the permission row already says it, and knows it by how it begins.
#[test]
fn the_app_knows_the_sound_note() {
    let app = read("app/Views.swift");
    let known = between(&app, "note.hasPrefix(\"", "\"").next().expect("the menu no longer looks for a note");
    assert!(engine().contains(&format!("note = format!(\"{known}")), "the engine has no note that begins with \"{known}\"");
}
/// The app reads the booster's state from the words in its log.
#[test]
fn the_app_understands_what_the_booster_writes() {
    let (app, booster) = (read("app/Booster.swift"), read("booster/booster.swift"));
    let known: Vec<_> = between(&app, "line.contains(\"", "\"").collect();
    let written: Vec<_> = between(&booster, "note(\"", "\")").collect();
    assert!(known.len() > 3 && written.len() > 10);
    for k in &known { assert!(written.iter().any(|w| w.starts_with(k) || w.contains(k)), "the booster never writes \"{k}\""); }
    for w in written.iter().filter(|w| ["SHAPER", "GAMING TURBO", "GamingNetGuard"].iter().any(|s| w.starts_with(s))) {
        assert!(known.iter().any(|k| w.contains(k)), "the app does not know \"{w}\"");
    }
}
/// During a window move every key press waited for the main thread, where the menu and the bar are drawn.
#[test]
fn no_key_listener_runs_on_the_main_thread() {
    let mut listeners = 0;
    for f in ["app/Keys.swift", "app/Windows.swift"] {
        let s = flat(&read(f));
        listeners += s.matches("CGEvent.tapCreate(").count();
        for main in ["CFRunLoopGetMain", "RunLoop.main"] { assert!(!s.contains(main), "{f} uses {main}"); }
    }
    assert_eq!(listeners, 2, "a key listener came, went or moved to another file");
}
/// With a damaged copy the user typed their password first and was told afterwards.
#[test]
fn a_damaged_copy_is_found_before_the_password() {
    let app = flat(&read("app/Booster.swift"));
    let install = app.split("static func install(").nth(1).expect("no installer");
    let at = |word| install.find(word).unwrap_or_else(|| panic!("the installer no longer has {word}"));
    assert!(at("guard isWhole") < at("osascript"));
}
