// Runs as a short separate process of this app.
// Put the Dell S2725QS into RGB full range, then exit.
// macOS's own preferred mode for this monitor over HDMI is YCbCr 4:4:4 limited
// range, and EDID changes do not stop that on Apple Silicon. This picks the
// best RGB mode macOS already offers (native resolution, highest fixed refresh,
// RGB, full range, most bits per color) and asks Core Animation to use it.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

@protocol CAMode <NSObject>
- (NSUInteger)width; - (NSUInteger)height; - (double)refreshRate; - (BOOL)isVRR;
- (BOOL)colorModeIsYCbCr; - (NSUInteger)bitDepth; - (NSString *)hdrMode;
@end
@protocol CADisp <NSObject>
+ (NSArray *)displays; - (NSArray *)availableModes; - (id<CAMode>)currentMode;
- (void)setCurrentMode:(id<CAMode>)mode; - (NSString *)productName;
@end

static NSString *const kProduct = @"DELL S2725QS";

static void say(NSString *s) {
    printf("%s\n", s.UTF8String); fflush(stdout);
}
static BOOL fullRange(id<CAMode> m) { return [m.description containsString:@"range:full"]; }
static BOOL isSDR(id<CAMode> m) { NSString *h = m.hdrMode; return h.length == 0 || [h.lowercaseString containsString:@"sdr"]; }
static BOOL isGood(id<CAMode> m) { return !m.colorModeIsYCbCr && fullRange(m) && isSDR(m); }

// These methods are private, so a macOS update may take one away. Using it then would crash.
static BOOL hasAll(id thing, NSArray<NSString *> *names) {
    for (NSString *n in names) if (![thing respondsToSelector:NSSelectorFromString(n)]) {
        say([NSString stringWithFormat:@"this macOS no longer offers %@; left as is", n]);
        return NO;
    }
    return YES;
}

// After an unplug macOS can still list the Dell, but without any modes.
static id<CADisp> findDell(void) {
    for (id<CADisp> d in [(id)NSClassFromString(@"CADisplay") displays])
        if ([d respondsToSelector:@selector(productName)] && [d.productName isEqualToString:kProduct]
            && (![d respondsToSelector:@selector(availableModes)] || d.availableModes.count > 0)) return d;
    return nil;
}

static id<CAMode> bestRGB(id<CADisp> d) {
    NSUInteger maxW = 0, maxH = 0;
    for (id<CAMode> m in d.availableModes) if (m.width * m.height > maxW * maxH) { maxW = m.width; maxH = m.height; }
    id<CAMode> best = nil;
    for (id<CAMode> m in d.availableModes) {
        if (m.width != maxW || m.height != maxH || m.isVRR || !isGood(m)) continue;
        if (!best || m.refreshRate > best.refreshRate + 0.01 ||
            (fabs(m.refreshRate - best.refreshRate) <= 0.01 && m.bitDepth > best.bitDepth)) best = m;
    }
    return best;
}

int dc_best_color(bool statusOnly) { @autoreleasepool {
    [NSApplication sharedApplication];   // connects to the window server so CADisplay is populated

    if (!hasAll(NSClassFromString(@"CADisplay"), @[@"displays"])) return 1;
    id<CADisp> d = nil;
    for (int i = 0; i < 20 && !(d = findDell()); i++) [NSThread sleepForTimeInterval:0.5];  // display may still be coming up
    if (!d) { if (statusOnly) say(@"Dell not connected"); return 0; }

    if (!hasAll(d, @[@"availableModes", @"currentMode", @"setCurrentMode:"])) return 1;
    if (!hasAll(d.availableModes.firstObject, @[@"width", @"height", @"refreshRate", @"isVRR", @"colorModeIsYCbCr", @"bitDepth", @"hdrMode"])) return 1;
    id<CAMode> cur = d.currentMode;
    if (statusOnly) { say([NSString stringWithFormat:@"current: %@ %.2fHz vrr=%d", cur, cur.refreshRate, cur.isVRR]); return 0; }

    id<CAMode> want = bestRGB(d);
    if (!want) { say(@"no RGB full-range mode offered; left as is"); return 0; }
    if (isGood(cur) && cur.width == want.width && fabs(cur.refreshRate - want.refreshRate) <= 0.01 && cur.bitDepth >= want.bitDepth) return 0;  // already right, stay quiet

    [d setCurrentMode:want];
    for (int i = 0; i < 10; i++) {
        [NSThread sleepForTimeInterval:0.5];
        cur = findDell().currentMode;
        if (isGood(cur)) { say([NSString stringWithFormat:@"switched to %@ %.2fHz", cur, cur.refreshRate]); return 0; }
    }
    say([NSString stringWithFormat:@"asked for %@ but display reports %@", want, cur]);
    return 1;
}}
