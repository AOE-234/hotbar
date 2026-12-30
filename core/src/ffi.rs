//! Raw macOS calls. Private functions are looked up at run time so a missing one is an error, not a launch failure.
#![allow(non_upper_case_globals)]
use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::OnceLock;

pub type CFRef = *const c_void;
pub type DisplayId = u32;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct PropertyAddress { pub selector: u32, pub scope: u32, pub element: u32 }
#[repr(C)]
pub struct AudioBuffer { pub channels: u32, pub bytes: u32, pub data: *mut c_void }
#[repr(C)]
pub struct AudioBufferList { pub count: u32, pub buffers: [AudioBuffer; 1] }
pub type IoProc = extern "C" fn(u32, *const c_void, *const AudioBufferList, *const c_void, *mut AudioBufferList, *const c_void, *mut c_void) -> i32;
pub type AudioListener = extern "C" fn(u32, u32, *const PropertyAddress, *mut c_void) -> i32;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    pub fn CFRelease(r: CFRef);
    pub fn CFGetTypeID(r: CFRef) -> usize;
    pub fn CFStringGetTypeID() -> usize;
    pub fn CFStringCreateWithCString(a: CFRef, s: *const c_char, enc: u32) -> CFRef;
    pub fn CFStringGetCString(s: CFRef, buf: *mut c_char, len: isize, enc: u32) -> u8;
    pub fn CFDictionaryGetValue(d: CFRef, k: CFRef) -> CFRef;
    pub fn CFDataCreate(a: CFRef, p: *const u8, n: isize) -> CFRef;
    pub fn CFPropertyListCreateWithData(a: CFRef, data: CFRef, opts: usize, fmt: *mut isize, err: *mut CFRef) -> CFRef;
    pub fn CFArrayCreate(a: CFRef, v: *const CFRef, n: isize, cb: *const c_void) -> CFRef;
    pub static kCFTypeArrayCallBacks: c_void;
    pub static kCFRunLoopDefaultMode: CFRef;
    pub fn CFRunLoopRunInMode(mode: CFRef, secs: f64, one: u8) -> i32;
    pub static kCFBooleanTrue: CFRef;
    pub fn CFNumberCreate(a: CFRef, kind: isize, v: *const c_void) -> CFRef;
}
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    pub fn CGGetOnlineDisplayList(max: u32, ids: *mut DisplayId, n: *mut u32) -> i32;
    pub fn CGDisplayIsBuiltin(d: DisplayId) -> u32;
    pub fn CGDisplayIsActive(d: DisplayId) -> u32;
    pub fn CGDisplayVendorNumber(d: DisplayId) -> u32;
    pub fn CGDisplayModelNumber(d: DisplayId) -> u32;
    pub fn CGRestorePermanentDisplayConfiguration();
    pub fn CGBeginDisplayConfiguration(c: *mut CFRef) -> i32;
    pub fn CGCancelDisplayConfiguration(c: CFRef) -> i32;
    pub fn CGCompleteDisplayConfiguration(c: CFRef, option: u32) -> i32;
    pub fn CGSetDisplayTransferByFormula(d: DisplayId, r0: f32, r1: f32, rg: f32, g0: f32, g1: f32, gg: f32, b0: f32, b1: f32, bg: f32) -> i32;
    pub fn CGDisplayRestoreColorSyncSettings();
    pub fn CGDisplayRegisterReconfigurationCallback(cb: extern "C" fn(DisplayId, u32, *mut c_void), ctx: *mut c_void) -> i32;
}
#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    pub fn IORegistryGetRootEntry(port: u32) -> u32;
    pub fn IORegistryEntryCreateIterator(e: u32, plane: *const c_char, opts: u32, it: *mut u32) -> i32;
    pub fn IOServiceMatching(n: *const c_char) -> CFRef;
    pub fn IOServiceGetMatchingService(port: u32, m: CFRef) -> u32;
    pub fn IOIteratorNext(it: u32) -> u32;
    pub fn IOObjectRelease(o: u32) -> i32;
    pub fn IORegistryEntryGetName(e: u32, name: *mut c_char) -> i32;
    pub fn IORegistryEntryCopyPath(e: u32, plane: *const c_char) -> CFRef;
    pub fn IORegistryEntryCreateCFProperty(e: u32, key: CFRef, a: CFRef, opts: u32) -> CFRef;
}
#[link(name = "CoreAudio", kind = "framework")]
unsafe extern "C" {
    pub fn AudioObjectGetPropertyData(id: u32, a: *const PropertyAddress, qn: u32, q: *const c_void, size: *mut u32, out: *mut c_void) -> i32;
    pub fn AudioObjectHasProperty(id: u32, a: *const PropertyAddress) -> u8;
    pub fn AudioObjectIsPropertySettable(id: u32, a: *const PropertyAddress, out: *mut u8) -> i32;
    pub fn AudioObjectAddPropertyListener(id: u32, a: *const PropertyAddress, f: AudioListener, ctx: *mut c_void) -> i32;
    pub fn AudioObjectRemovePropertyListener(id: u32, a: *const PropertyAddress, f: AudioListener, ctx: *mut c_void) -> i32;
    pub fn AudioHardwareCreateProcessTap(desc: CFRef, out: *mut u32) -> i32;
    pub fn AudioHardwareDestroyProcessTap(id: u32) -> i32;
    pub fn AudioHardwareCreateAggregateDevice(desc: CFRef, out: *mut u32) -> i32;
    pub fn AudioHardwareDestroyAggregateDevice(id: u32) -> i32;
    pub fn AudioDeviceCreateIOProcID(id: u32, f: IoProc, ctx: *mut c_void, out: *mut *mut c_void) -> i32;
    pub fn AudioDeviceDestroyIOProcID(id: u32, p: *mut c_void) -> i32;
    pub fn AudioDeviceStart(id: u32, p: *mut c_void) -> i32;
    pub fn AudioDeviceStop(id: u32, p: *mut c_void) -> i32;
}
#[link(name = "objc")]
unsafe extern "C" {
    pub fn objc_getClass(n: *const c_char) -> CFRef;
    pub fn sel_registerName(n: *const c_char) -> CFRef;
    pub fn objc_msgSend();
    pub fn dlopen(p: *const c_char, mode: i32) -> *mut c_void;
    pub fn dlsym(h: *mut c_void, n: *const c_char) -> *mut c_void;
}

/// Owned Core Foundation object.
pub struct Cf(CFRef);
unsafe impl Send for Cf {}
impl Cf {
    pub fn own(r: CFRef) -> Option<Cf> { (!r.is_null()).then_some(Cf(r)) }
    pub fn raw(&self) -> CFRef { self.0 }
    pub fn str(s: &str) -> Cf {
        let c = CString::new(s.replace('\0', "")).unwrap_or_default();
        Cf(unsafe { CFStringCreateWithCString(std::ptr::null(), c.as_ptr(), 0x0800_0100) })
    }
}
impl Drop for Cf { fn drop(&mut self) { unsafe { CFRelease(self.0) } } }

pub fn text(r: CFRef) -> Option<String> {
    if r.is_null() || unsafe { CFGetTypeID(r) != CFStringGetTypeID() } { return None; }
    let mut b = [0 as c_char; 2048];
    (unsafe { CFStringGetCString(r, b.as_mut_ptr(), b.len() as isize, 0x0800_0100) } != 0)
        .then(|| unsafe { CStr::from_ptr(b.as_ptr()) }.to_string_lossy().into_owned())
}

fn find(path: &CStr, names: &[&CStr]) -> usize {
    unsafe {
        let h = dlopen(path.as_ptr(), 2);
        if h.is_null() { return 0; }
        names.iter().map(|n| dlsym(h, n.as_ptr()) as usize).find(|p| *p != 0).unwrap_or(0)
    }
}
macro_rules! private {
    ($($name:ident, $path:literal, [$first:literal $(, $sym:literal)*], fn($($a:ty),*) -> $r:ty;)+) => {
        $(pub fn $name() -> Option<unsafe extern "C" fn($($a),*) -> $r> {
            static P: OnceLock<usize> = OnceLock::new();
            let p = *P.get_or_init(|| find($path, &[$first $(, $sym)*]));
            (p != 0).then(|| unsafe { std::mem::transmute::<usize, unsafe extern "C" fn($($a),*) -> $r>(p) })
        })+
        /// Those that this macOS does not have.
        pub fn missing() -> Vec<String> { [$(($first, $name().is_none())),+].iter().filter(|c| c.1).map(|c| c.0.to_string_lossy().into_owned()).collect() }
    };
}
private! {
    display_enable, c"/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", [c"SLSConfigureDisplayEnabled", c"CGSConfigureDisplayEnabled"], fn(CFRef, DisplayId, bool) -> i32;
    all_displays, c"/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", [c"SLSGetDisplayList"], fn(u32, *mut DisplayId, *mut u32) -> i32;
    get_brightness, c"/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", [c"DisplayServicesGetBrightness"], fn(DisplayId, *mut f32) -> i32;
    get_linear_brightness, c"/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", [c"DisplayServicesGetLinearBrightness"], fn(DisplayId, *mut f32) -> i32;
    set_brightness, c"/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", [c"DisplayServicesSetBrightness"], fn(DisplayId, f32) -> i32;
    display_info, c"/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", [c"CoreDisplay_DisplayCreateInfoDictionary"], fn(DisplayId) -> CFRef;
    av_create, c"/System/Library/Frameworks/IOKit.framework/IOKit", [c"IOAVServiceCreateWithService"], fn(CFRef, u32) -> CFRef;
    av_read, c"/System/Library/Frameworks/IOKit.framework/IOKit", [c"IOAVServiceReadI2C"], fn(CFRef, u32, u32, *mut u8, u32) -> i32;
    av_write, c"/System/Library/Frameworks/IOKit.framework/IOKit", [c"IOAVServiceWriteI2C"], fn(CFRef, u32, u32, *const u8, u32) -> i32;
    tcc_preflight, c"/System/Library/PrivateFrameworks/TCC.framework/TCC", [c"TCCAccessPreflight"], fn(CFRef, CFRef) -> i32;
}

#[cfg(test)]
mod tests {
    #[test]
    fn this_macos_has_every_private_call() { assert_eq!(super::missing(), [""; 0]); }
}
