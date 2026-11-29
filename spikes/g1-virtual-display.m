// Gate G1 spike: create, inspect, place and destroy a HiDPI virtual display.
#import <Cocoa/Cocoa.h>

@interface CGVirtualDisplayMode : NSObject
@property(readonly, nonatomic) CGFloat refreshRate;
@property(readonly, nonatomic) NSUInteger width;
@property(readonly, nonatomic) NSUInteger height;
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(CGFloat)refreshRate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@property(nonatomic) unsigned int hiDPI;
@end
@class CGVirtualDisplay;
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) dispatch_queue_t queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int vendorID;
@property(copy, nonatomic) void (^terminationHandler)(id, CGVirtualDisplay *);
@end
@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

static double now(void) { return CFAbsoluteTimeGetCurrent(); }
static void pump(double s) {
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:s];
  while ([until timeIntervalSinceNow] > 0) {
    @autoreleasepool {
      NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05] inMode:NSDefaultRunLoopMode dequeue:YES];
      if (ev) [NSApp sendEvent:ev];
    }
  }
}
static NSDictionary<NSNumber *, NSValue *> *windowBounds(void) {
  NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  for (NSDictionary *w in list) {
    CGRect r = CGRectZero; CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r);
    d[w[(id)kCGWindowNumber]] = [NSValue valueWithRect:NSRectFromCGRect(r)];
  }
  return d;
}
static int movedCount(NSDictionary *a, NSDictionary *b) {
  int moved = 0; for (NSNumber *k in a) { NSValue *v = b[k]; if (v && !NSEqualRects(v.rectValue, [a[k] rectValue])) moved++; } return moved;
}

int main(void) {
  @autoreleasepool {
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; [NSApp finishLaunching];
    CGDirectDisplayID mainID = CGMainDisplayID();
    NSScreen *ms = NSScreen.screens.firstObject;
    NSRect f = ms.frame, vf = ms.visibleFrame;
    double z = 1.25;
    NSUInteger wv = (NSUInteger)llround(vf.size.width / z), hv = (NSUInteger)llround(vf.size.height / z);
    NSUInteger menuGuess = 25, W = wv, H = hv + menuGuess;
    printf("REAL frame=%.0fx%.0f usable=%.0fx%.0f backing=%.1f\n", f.size.width, f.size.height, vf.size.width, vf.size.height, ms.backingScaleFactor);
    printf("REQUEST z=%.2f logical=%lux%lu (usable %lux%lu + menu guess %lu) hiDPI=1\n", z, (unsigned long)W, (unsigned long)H, (unsigned long)wv, (unsigned long)hv, (unsigned long)menuGuess);

    NSDictionary *before = windowBounds();
    CGPoint cursorBefore = CGEventGetLocation(CGEventCreate(NULL));
    double t0 = now();
    CGVirtualDisplayDescriptor *desc = [[CGVirtualDisplayDescriptor alloc] init];
    desc.queue = dispatch_get_main_queue();
    desc.name = @"multi-scale G1";
    desc.maxPixelsWide = (unsigned int)(W * 2); desc.maxPixelsHigh = (unsigned int)(H * 2);
    desc.sizeInMillimeters = CGSizeMake(W * 25.4 / 127.0, H * 25.4 / 127.0);
    desc.vendorID = 0x4D53; desc.productID = 0x0001; desc.serialNum = 0x0001;
    __block BOOL terminated = NO;
    desc.terminationHandler = ^(id a, CGVirtualDisplay *b) { terminated = YES; };
    CGVirtualDisplay *vd = [[CGVirtualDisplay alloc] initWithDescriptor:desc];
    if (!vd) { printf("CREATE_FAILED\n"); return 1; }
    CGVirtualDisplaySettings *settings = [[CGVirtualDisplaySettings alloc] init];
    settings.hiDPI = 1;
    settings.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:W height:H refreshRate:60]];
    BOOL ok = [vd applySettings:settings];
    CGDirectDisplayID vid = vd.displayID;
    printf("CREATED ok=%d displayID=%u in %.0f ms\n", ok, vid, (now() - t0) * 1000);
    pump(1.5);

    NSDictionary *opts = @{(id)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(vid, (__bridge CFDictionaryRef)opts));
    for (id m in modes) { CGDisplayModeRef mode = (__bridge CGDisplayModeRef)m;
      printf("  MODE %zux%zu pt, %zux%zu px, %.0f Hz\n", CGDisplayModeGetWidth(mode), CGDisplayModeGetHeight(mode), CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode), CGDisplayModeGetRefreshRate(mode)); }
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(vid);
    if (cur) { printf("CURRENT %zux%zu pt, %zux%zu px\n", CGDisplayModeGetWidth(cur), CGDisplayModeGetHeight(cur), CGDisplayModeGetPixelWidth(cur), CGDisplayModeGetPixelHeight(cur)); CGDisplayModeRelease(cur); }
    CGRect b = CGDisplayBounds(vid);
    printf("BOUNDS(after create) origin=(%.0f,%.0f) size=%.0fx%.0f\n", b.origin.x, b.origin.y, b.size.width, b.size.height);
    for (NSScreen *s in NSScreen.screens) { NSNumber *n = s.deviceDescription[@"NSScreenNumber"];
      if (n.unsignedIntValue == vid) { NSRect sf = s.frame, svf = s.visibleFrame;
        printf("NSSCREEN frame=%.0fx%.0f visible=%.0fx%.0f topInset=%.0f bottomInset=%.0f backing=%.1f\n", sf.size.width, sf.size.height, svf.size.width, svf.size.height, NSMaxY(sf) - NSMaxY(svf), NSMinY(svf) - NSMinY(sf), s.backingScaleFactor); } }
    printf("WINDOWS_MOVED_BY_CREATE: %d of %lu\n", movedCount(before, windowBounds()), (unsigned long)before.count);
    CGDisplayModeRef cur2 = CGDisplayCopyDisplayMode(vid);
    printf("MODE_QUERY: %s\n", cur2 ? "ok" : "null");
    if (cur2) { printf("CURRENT2 %zux%zu pt, %zux%zu px\n", CGDisplayModeGetWidth(cur2), CGDisplayModeGetHeight(cur2), CGDisplayModeGetPixelWidth(cur2), CGDisplayModeGetPixelHeight(cur2)); CGDisplayModeRelease(cur2); }
    printf("CG pixels wide/high: %zux%zu\n", CGDisplayPixelsWide(vid), CGDisplayPixelsHigh(vid));
    printf("MAIN_STILL_MAIN: %d\n", CGMainDisplayID() == mainID);

    CGRect mb = CGDisplayBounds(mainID);
    CGDisplayConfigRef cfg = NULL; CGBeginDisplayConfiguration(&cfg);
    CGConfigureDisplayOrigin(cfg, vid, (int32_t)CGRectGetMaxX(mb), (int32_t)CGRectGetMaxY(mb));
    CGError e = CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    pump(1.0);
    b = CGDisplayBounds(vid);
    printf("PLACE requested=(%.0f,%.0f) err=%d got=(%.0f,%.0f)\n", CGRectGetMaxX(mb), CGRectGetMaxY(mb), e, b.origin.x, b.origin.y);
    CGPoint cursorAfter = CGEventGetLocation(CGEventCreate(NULL));
    printf("CURSOR_MOVED: %d\n", !(cursorBefore.x == cursorAfter.x && cursorBefore.y == cursorAfter.y));

    double t2 = now(); vd = nil; desc = nil; settings = nil; pump(1.5);
    uint32_t n = 0; CGDirectDisplayID ids[16]; CGGetOnlineDisplayList(16, ids, &n);
    BOOL gone = YES; for (uint32_t i = 0; i < n; i++) if (ids[i] == vid) gone = NO;
    printf("DESTROYED gone=%d terminated=%d online_displays=%u in %.0f ms\n", gone, terminated, n, (now() - t2) * 1000);
    printf("WINDOWS_MOVED_AFTER_DESTROY: %d\n", movedCount(before, windowBounds()));
  }
  return 0;
}
