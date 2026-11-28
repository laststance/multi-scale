// Gate G3 spike (lite): the whole loop on one foreign window.
// Move the fixture's window to a virtual display, present it scaled where it was,
// put the real pointer on the virtual display, click, type, read the cursor,
// and measure how much later the picture is than the window itself.
// Usage: g3-bridge <fixture-pid> <fixture-log> <out-dir>
#import <Cocoa/Cocoa.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach_time.h>

@interface CGVirtualDisplayMode : NSObject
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

static double nowMs(void) { static mach_timebase_info_data_t tb; if (!tb.denom) mach_timebase_info(&tb); return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6; }
static void pump(double s) {
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:s];
  while ([until timeIntervalSinceNow] > 0) {
    @autoreleasepool {
      NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.002] inMode:NSDefaultRunLoopMode dequeue:YES];
      if (ev) [NSApp sendEvent:ev];
    }
  }
}
static void stats(const char *label, NSMutableArray<NSNumber *> *a) {
  if (a.count == 0) { printf("%s: no samples\n", label); return; }
  NSArray *s = [a sortedArrayUsingSelector:@selector(compare:)];
  double sum = 0; for (NSNumber *n in s) sum += n.doubleValue;
  printf("%s: n=%lu min=%.1f median=%.1f p95=%.1f max=%.1f mean=%.1f ms\n", label, (unsigned long)s.count,
         [s.firstObject doubleValue], [s[s.count / 2] doubleValue], [s[(NSUInteger)((s.count - 1) * 0.95)] doubleValue], [s.lastObject doubleValue], sum / s.count);
}

// Accessibility helpers
static CGPoint axPos(AXUIElementRef e) { CFTypeRef v = NULL; CGPoint p = CGPointZero; if (AXUIElementCopyAttributeValue(e, kAXPositionAttribute, &v) == kAXErrorSuccess && v) { AXValueGetValue((AXValueRef)v, kAXValueTypeCGPoint, &p); CFRelease(v); } return p; }
static CGSize axSize(AXUIElementRef e) { CFTypeRef v = NULL; CGSize s = CGSizeZero; if (AXUIElementCopyAttributeValue(e, kAXSizeAttribute, &v) == kAXErrorSuccess && v) { AXValueGetValue((AXValueRef)v, kAXValueTypeCGSize, &s); CFRelease(v); } return s; }
static CGRect axFrame(AXUIElementRef e) { CGPoint p = axPos(e); CGSize s = axSize(e); return CGRectMake(p.x, p.y, s.width, s.height); }
static AXError axSetPos(AXUIElementRef e, CGPoint p) { AXValueRef v = AXValueCreate(kAXValueTypeCGPoint, &p); AXError r = AXUIElementSetAttributeValue(e, kAXPositionAttribute, v); CFRelease(v); return r; }
static AXError axSetSize(AXUIElementRef e, CGSize s) { AXValueRef v = AXValueCreate(kAXValueTypeCGSize, &s); AXError r = AXUIElementSetAttributeValue(e, kAXSizeAttribute, v); CFRelease(v); return r; }
static AXUIElementRef axFind(AXUIElementRef root, NSString *role, NSString *title, int depth) {
  if (depth < 0) return NULL;
  CFTypeRef r = NULL; AXUIElementCopyAttributeValue(root, kAXRoleAttribute, &r);
  NSString *rs = CFBridgingRelease(r);
  if ([rs isEqualToString:role]) {
    if (!title) return (AXUIElementRef)CFRetain(root);
    CFTypeRef t = NULL; AXUIElementCopyAttributeValue(root, kAXTitleAttribute, &t);
    NSString *ts = CFBridgingRelease(t);
    if ([ts isEqualToString:title]) return (AXUIElementRef)CFRetain(root);
  }
  CFTypeRef c = NULL; AXUIElementCopyAttributeValue(root, kAXChildrenAttribute, &c);
  NSArray *kids = CFBridgingRelease(c);
  for (id k in kids) { AXUIElementRef f = axFind((__bridge AXUIElementRef)k, role, title, depth - 1); if (f) return f; }
  return NULL;
}

@interface Sampler : NSObject <SCStreamOutput, SCStreamDelegate>
@property(assign) CGPoint samplePx;
@property(assign) int seen;
@property(atomic) double lastChangeMs;
@property(atomic) int changes;
@property(atomic) int frames;
@property(copy) void (^onSurface)(id surface);
@property(copy) NSString *name;
@end
@implementation Sampler
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error { printf("STREAM_STOPPED %s: %s\n", self.name.UTF8String, error.localizedDescription.UTF8String); }
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen) return;
  double t = nowMs();
  CFArrayRef atts = CMSampleBufferGetSampleAttachmentsArray(sb, false);
  if (!atts || CFArrayGetCount(atts) == 0) return;
  NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(atts, 0);
  if ([info[SCStreamFrameInfoStatus] integerValue] != SCFrameStatusComplete) return;
  CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
  if (!pb) return;
  self.frames = self.frames + 1;
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  uint8_t *base = CVPixelBufferGetBaseAddress(pb);
  size_t bpr = CVPixelBufferGetBytesPerRow(pb), w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb);
  size_t x = MIN((size_t)MAX(self.samplePx.x, 0), w - 1), y = MIN((size_t)MAX(self.samplePx.y, 0), h - 1);
  uint8_t *s = base + y * bpr + x * 4;
  int color = -1;
  if (s[3] > 128 && (s[2] > 150 || s[1] > 150)) color = s[2] > s[1] ? 0 : 1;
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  if (color != -1 && color != self.seen) { self.seen = color; self.lastChangeMs = t; self.changes = self.changes + 1; }
  if (self.onSurface) { IOSurfaceRef surf = CVPixelBufferGetIOSurface(pb); if (surf) self.onSurface((__bridge id)surf); }
}
@end

static void postClick(CGPoint p) {
  CGEventRef d = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, p, kCGMouseButtonLeft);
  CGEventRef u = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, p, kCGMouseButtonLeft);
  CGEventPost(kCGHIDEventTap, d); CGEventPost(kCGHIDEventTap, u); CFRelease(d); CFRelease(u);
}
static void typeString(NSString *s) {
  for (NSUInteger i = 0; i < s.length; i++) {
    unichar ch = [s characterAtIndex:i];
    CGEventRef d = CGEventCreateKeyboardEvent(NULL, 0, true), u = CGEventCreateKeyboardEvent(NULL, 0, false);
    CGEventKeyboardSetUnicodeString(d, 1, &ch); CGEventKeyboardSetUnicodeString(u, 1, &ch);
    CGEventPost(kCGHIDEventTap, d); CGEventPost(kCGHIDEventTap, u); CFRelease(d); CFRelease(u);
    pump(0.03);
  }
}
static NSString *ownerOfWindow(NSInteger number) {
  NSArray *l = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, (CGWindowID)number));
  if (l.count == 0) return @"(none)";
  return [NSString stringWithFormat:@"%@ layer=%@", l[0][(id)kCGWindowOwnerName], l[0][(id)kCGWindowLayer]];
}

int main(int argc, const char **argv) {
  @autoreleasepool {
    if (argc < 4) { printf("usage: g3-bridge <fixture-pid> <fixture-log> <out-dir>\n"); return 2; }
    pid_t pid = atoi(argv[1]);
    NSString *logPath = [NSString stringWithUTF8String:argv[2]], *outDir = [NSString stringWithUTF8String:argv[3]];
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; [NSApp finishLaunching];
    if (!AXIsProcessTrusted()) { printf("AX_NOT_TRUSTED\n"); return 3; }
    CGEventRef ce = CGEventCreate(NULL); CGPoint cursor0 = CGEventGetLocation(ce); CFRelease(ce);

    // Geometry of the real display (CG coordinates: origin top-left).
    NSScreen *ms = NSScreen.screens.firstObject;
    NSRect mf = ms.frame, mvf = ms.visibleFrame;
    CGRect Ur = CGRectMake(mvf.origin.x, mf.size.height - NSMaxY(mvf), mvf.size.width, mvf.size.height);
    double z = 1.25, guessMenu = 30;
    NSUInteger W = (NSUInteger)llround(Ur.size.width / z), Hu = (NSUInteger)llround(Ur.size.height / z), H = Hu + (NSUInteger)guessMenu;

    CGVirtualDisplayDescriptor *desc = [[CGVirtualDisplayDescriptor alloc] init];
    desc.queue = dispatch_get_main_queue(); desc.name = @"multi-scale G3";
    desc.maxPixelsWide = (unsigned int)(W * 2); desc.maxPixelsHigh = (unsigned int)(H * 2);
    desc.sizeInMillimeters = CGSizeMake(W * 25.4 / 127.0, H * 25.4 / 127.0);
    desc.vendorID = 0x4D53; desc.productID = 0x0001; desc.serialNum = 0x0003;
    CGVirtualDisplay *vd = [[CGVirtualDisplay alloc] initWithDescriptor:desc];
    CGVirtualDisplaySettings *settings = [[CGVirtualDisplaySettings alloc] init];
    settings.hiDPI = 1; settings.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:W height:H refreshRate:120]];
    if (!vd || ![vd applySettings:settings]) { printf("CREATE_FAILED\n"); return 1; }
    CGDirectDisplayID vid = vd.displayID, mainID = CGMainDisplayID();
    CGRect mb = CGDisplayBounds(mainID);
    CGDisplayConfigRef cfg = NULL; CGBeginDisplayConfiguration(&cfg);
    CGConfigureDisplayOrigin(cfg, vid, (int32_t)CGRectGetMaxX(mb), (int32_t)CGRectGetMaxY(mb));
    CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    pump(1.5);
    NSScreen *vs = nil;
    for (NSScreen *s in NSScreen.screens) if ([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == vid) vs = s;
    if (!vs) { printf("NO_NSSCREEN\n"); return 1; }
    double mbV = NSMaxY(vs.frame) - NSMaxY(vs.visibleFrame);
    CGRect vb = CGDisplayBounds(vid);
    CGRect Uv = CGRectMake(vb.origin.x, vb.origin.y + mbV, vb.size.width, vb.size.height - mbV);
    double sx = Ur.size.width / Uv.size.width, sy = Ur.size.height / Uv.size.height;
    printf("REAL usable=(%.0f,%.0f %.0fx%.0f)  VIRTUAL bounds=(%.0f,%.0f %.0fx%.0f) menu=%.0f usable=%.0fx%.0f  scale=%.4f x %.4f\n",
           Ur.origin.x, Ur.origin.y, Ur.size.width, Ur.size.height, vb.origin.x, vb.origin.y, vb.size.width, vb.size.height, mbV, Uv.size.width, Uv.size.height, sx, sy);

    // Move the fixture's window.
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    CFTypeRef wv = NULL; AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &wv);
    NSArray *wins = CFBridgingRelease(wv);
    if (wins.count == 0) { printf("NO_FIXTURE_WINDOW\n"); return 1; }
    AXUIElementRef win = (__bridge AXUIElementRef)wins[0];
    CGRect F = axFrame(win);
    CGRect R = CGRectMake(Uv.origin.x + llround((F.origin.x - Ur.origin.x) / sx), Uv.origin.y + llround((F.origin.y - Ur.origin.y) / sy),
                          llround(F.size.width / sx), llround(F.size.height / sy));
    double tm = nowMs();
    AXError e1 = axSetSize(win, R.size); AXError e2 = axSetPos(win, R.origin); AXError e3 = axSetSize(win, R.size);
    double moveMs = nowMs() - tm;
    pump(0.6);
    CGRect got = axFrame(win);
    printf("WINDOW real F=(%.0f,%.0f %.0fx%.0f) want R=(%.0f,%.0f %.0fx%.0f) got=(%.0f,%.0f %.0fx%.0f) ax=%d/%d/%d on-virtual=%d move-call=%.0f ms\n",
           F.origin.x, F.origin.y, F.size.width, F.size.height, R.origin.x, R.origin.y, R.size.width, R.size.height,
           got.origin.x, got.origin.y, got.size.width, got.size.height, e1, e2, e3, CGRectContainsRect(vb, got), moveMs);

    // Presenter: overlay on the real display showing the virtual display's usable area.
    NSWindow *ov = [[NSWindow alloc] initWithContentRect:mvf styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    ov.opaque = NO; ov.backgroundColor = NSColor.clearColor; ov.hasShadow = NO; ov.ignoresMouseEvents = YES; ov.releasedWhenClosed = NO;
    ov.contentView.wantsLayer = YES;
    CALayer *layer = ov.contentView.layer; layer.contentsGravity = kCAGravityResize; layer.magnificationFilter = kCAFilterLinear;
    [ov orderFrontRegardless];

    __block SCDisplay *vDisp = nil, *mDisp = nil; __block NSArray<SCWindow *> *scWindows = nil; __block BOOL done = NO;
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *c, NSError *err) {
      for (SCDisplay *d in c.displays) { if (d.displayID == vid) vDisp = d; if (d.displayID == mainID) mDisp = d; }
      scWindows = c.windows; done = YES;
    }];
    while (!done) pump(0.05);
    if (!vDisp || !mDisp) { printf("NO_SCDISPLAY\n"); return 1; }
    NSMutableArray<SCWindow *> *excluded = [NSMutableArray array];
    for (SCWindow *w in scWindows) if (CGRectIntersectsRect(w.frame, vb) && (w.windowLayer < 0 || w.windowLayer == 24 || w.windowLayer == 25)) [excluded addObject:w];

    CGPoint sampleV = CGPointMake(CGRectGetMidX(got), CGRectGetMaxY(got) - 60);                 // inside the colour view, virtual global points
    CGPoint sampleR = CGPointMake(Ur.origin.x + (sampleV.x - Uv.origin.x) * sx, Ur.origin.y + (sampleV.y - Uv.origin.y) * sy);

    Sampler *sv = [[Sampler alloc] init]; sv.name = @"virtual"; sv.seen = -1;
    sv.samplePx = CGPointMake((sampleV.x - Uv.origin.x) * 2, (sampleV.y - Uv.origin.y) * 2);
    sv.onSurface = ^(id surface) { dispatch_async(dispatch_get_main_queue(), ^{ [CATransaction begin]; [CATransaction setDisableActions:YES]; layer.contents = surface; [CATransaction commit]; }); };
    SCStreamConfiguration *cv = [[SCStreamConfiguration alloc] init];
    cv.sourceRect = CGRectMake(0, mbV, vb.size.width, vb.size.height - mbV);
    cv.width = (size_t)(vb.size.width * 2); cv.height = (size_t)((vb.size.height - mbV) * 2);
    cv.pixelFormat = kCVPixelFormatType_32BGRA; cv.showsCursor = NO; cv.queueDepth = 5; cv.minimumFrameInterval = CMTimeMake(1, 120);
    cv.backgroundColor = CGColorGetConstantColor(kCGColorClear); cv.colorSpaceName = kCGColorSpaceSRGB;
    SCStream *streamV = [[SCStream alloc] initWithFilter:[[SCContentFilter alloc] initWithDisplay:vDisp excludingWindows:excluded] configuration:cv delegate:sv];
    [streamV addStreamOutput:sv type:SCStreamOutputTypeScreen sampleHandlerQueue:dispatch_queue_create("g3.virtual", DISPATCH_QUEUE_SERIAL) error:nil];

    Sampler *sr = [[Sampler alloc] init]; sr.name = @"real"; sr.seen = -1; sr.samplePx = CGPointMake(40, 40);
    SCStreamConfiguration *cr = [[SCStreamConfiguration alloc] init];
    cr.sourceRect = CGRectMake(sampleR.x - 20, sampleR.y - 20, 40, 40); cr.width = 80; cr.height = 80;
    cr.pixelFormat = kCVPixelFormatType_32BGRA; cr.showsCursor = NO; cr.queueDepth = 5; cr.minimumFrameInterval = CMTimeMake(1, 120);
    SCStream *streamR = [[SCStream alloc] initWithFilter:[[SCContentFilter alloc] initWithDisplay:mDisp excludingWindows:@[]] configuration:cr delegate:sr];
    [streamR addStreamOutput:sr type:SCStreamOutputTypeScreen sampleHandlerQueue:dispatch_queue_create("g3.real", DISPATCH_QUEUE_SERIAL) error:nil];

    __block int started = 0;
    [streamV startCaptureWithCompletionHandler:^(NSError *e) { if (e) printf("START_ERROR virtual: %s\n", e.localizedDescription.UTF8String); started++; }];
    [streamR startCaptureWithCompletionHandler:^(NSError *e) { if (e) printf("START_ERROR real: %s\n", e.localizedDescription.UTF8String); started++; }];
    while (started < 2) pump(0.05);
    pump(1.0);
    printf("STREAMS virtual frames=%d seen=%d | real frames=%d seen=%d (0 red, 1 green, -1 not seen)\n", sv.frames, sv.seen, sr.frames, sr.seen);

    NSTask *shot = [[NSTask alloc] init]; shot.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/screencapture"];
    shot.arguments = @[@"-x", @"-R", [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f", F.origin.x, F.origin.y, F.size.width, F.size.height], [outDir stringByAppendingPathComponent:@"g3-presented.png"]];
    [shot launchAndReturnError:nil]; [shot waitUntilExit];

    // Entry test probes at the real point over the picture of the button.
    AXUIElementRef button = axFind(win, (__bridge NSString *)kAXButtonRole, @"Count", 8);
    AXUIElementRef field = axFind(win, (__bridge NSString *)kAXTextFieldRole, nil, 8);
    if (!button || !field) {
      // Without both controls every target below would be (0,0): the corner
      // of the screen, where a click opens the Apple menu and typed text
      // goes to whatever is in front. The window goes back and the probe ends.
      printf("AX_CONTROLS_NOT_FOUND button=%d field=%d\n", button != NULL, field != NULL);
      axSetSize(win, F.size); axSetPos(win, F.origin); axSetSize(win, F.size);
      return 1;
    }
    CGRect bV = button ? axFrame(button) : CGRectZero, fV = field ? axFrame(field) : CGRectZero;
    CGPoint bCv = CGPointMake(CGRectGetMidX(bV), CGRectGetMidY(bV)), fCv = CGPointMake(CGRectGetMidX(fV), CGRectGetMidY(fV));
    CGPoint bCr = CGPointMake(Ur.origin.x + (bCv.x - Uv.origin.x) * sx, Ur.origin.y + (bCv.y - Uv.origin.y) * sy);
    NSInteger hit = [NSWindow windowNumberAtPoint:NSMakePoint(bCr.x, mf.size.height - bCr.y) belowWindowWithWindowNumber:0];
    NSArray *above = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenAboveWindow, (CGWindowID)ov.windowNumber));
    BOOL hitIsAbove = NO; for (NSDictionary *w in above) if ([w[(id)kCGWindowNumber] integerValue] == hit) hitIsAbove = YES;
    printf("ENTRY_TEST at real (%.0f,%.0f): hit window=%ld [%s] overlay=%ld windows-above-overlay=%lu hit-is-above-overlay=%d => picture owns the point: %d\n",
           bCr.x, bCr.y, (long)hit, ownerOfWindow(hit).UTF8String, (long)ov.windowNumber, (unsigned long)above.count, hitIsAbove, !hitIsAbove);

    // Bridge in: put the real pointer on the virtual display, then click through the HID path.
    CGWarpMouseCursorPosition(bCv); CGAssociateMouseAndMouseCursorPosition(true); pump(0.2);
    ce = CGEventCreate(NULL); CGPoint pnow = CGEventGetLocation(ce); CFRelease(ce);
    printf("POINTER warped to (%.0f,%.0f), now at (%.0f,%.0f)\n", bCv.x, bCv.y, pnow.x, pnow.y);
    NSMutableArray<NSNumber *> *toVirtual = [NSMutableArray array], *toReal = [NSMutableArray array], *added = [NSMutableArray array];
    int missedV = 0, missedR = 0;
    for (int i = 0; i < 30; i++) {
      int cvBefore = sv.changes, crBefore = sr.changes;
      double t0 = nowMs();
      postClick(bCv);
      double deadline = t0 + 600;
      while ((sv.changes == cvBefore || sr.changes == crBefore) && nowMs() < deadline) pump(0.001);
      if (sv.changes == cvBefore) missedV++; else [toVirtual addObject:@(sv.lastChangeMs - t0)];
      if (sr.changes == crBefore) missedR++; else [toReal addObject:@(sr.lastChangeMs - t0)];
      if (sv.changes != cvBefore && sr.changes != crBefore) [added addObject:@(sr.lastChangeMs - sv.lastChangeMs)];
      pump(0.15 + arc4random_uniform(100) / 1000.0);
    }
    printf("CLICKS posted=30 missed-on-virtual=%d missed-on-real=%d\n", missedV, missedR);
    stats("CLICK_TO_VIRTUAL_FRAME (input to capture of the window itself)", toVirtual);
    stats("CLICK_TO_REAL_FRAME (input to the picture on the real display)", toReal);
    stats("ADDED_BY_PRESENTER (real minus virtual)", added);

    // Focus and typing: click the text field, read the cursor, type.
    CGWarpMouseCursorPosition(fCv); CGAssociateMouseAndMouseCursorPosition(true); pump(0.1);
    CGEventRef mv = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, fCv, kCGMouseButtonLeft); CGEventPost(kCGHIDEventTap, mv); CFRelease(mv);
    pump(0.4);
    NSCursor *cur = [NSCursor currentSystemCursor];
    printf("CURSOR over the text field: image=%.0fx%.0f hotspot=(%.0f,%.0f) | I-beam reference: image=%.0fx%.0f hotspot=(%.0f,%.0f) | arrow reference: image=%.0fx%.0f\n",
           cur.image.size.width, cur.image.size.height, cur.hotSpot.x, cur.hotSpot.y,
           NSCursor.IBeamCursor.image.size.width, NSCursor.IBeamCursor.image.size.height, NSCursor.IBeamCursor.hotSpot.x, NSCursor.IBeamCursor.hotSpot.y,
           NSCursor.arrowCursor.image.size.width, NSCursor.arrowCursor.image.size.height);
    postClick(fCv); pump(0.4);
    typeString(@"hello 125"); pump(0.6);
    NSTask *shot2 = [[NSTask alloc] init]; shot2.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/screencapture"];
    shot2.arguments = @[@"-x", @"-R", [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f", F.origin.x, F.origin.y, F.size.width, F.size.height], [outDir stringByAppendingPathComponent:@"g3-after-typing.png"]];
    [shot2 launchAndReturnError:nil]; [shot2 waitUntilExit];

    // Restore.
    double tr = nowMs();
    axSetPos(win, F.origin); axSetSize(win, F.size); pump(0.5);
    CGRect back = axFrame(win);
    printf("RESTORED to (%.0f,%.0f %.0fx%.0f) exact=%d in %.0f ms (incl. 500 ms settle)\n", back.origin.x, back.origin.y, back.size.width, back.size.height, CGRectEqualToRect(back, F), nowMs() - tr);
    __block int stopped = 0;
    [streamV stopCaptureWithCompletionHandler:^(NSError *e) { stopped++; }];
    [streamR stopCaptureWithCompletionHandler:^(NSError *e) { stopped++; }];
    while (stopped < 2) pump(0.05);
    [ov close]; vd = nil; pump(1.0);
    CGWarpMouseCursorPosition(cursor0); CGAssociateMouseAndMouseCursorPosition(true);

    NSString *log = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil];
    NSUInteger clicks = 0; NSString *lastText = @"(none)", *lastScreen = @"(none)"; BOOL active = NO;
    for (NSString *line in [log componentsSeparatedByString:@"\n"]) {
      if ([line containsString:@" CLICK "]) clicks++;
      if ([line containsString:@" TEXT "]) lastText = [line substringFromIndex:[line rangeOfString:@" TEXT "].location + 6];
      if ([line containsString:@" SCREEN "]) lastScreen = line;
      if ([line containsString:@" ACTIVE"]) active = YES;
    }
    printf("FIXTURE LOG: clicks received=%lu (posted 30) | text field=\"%s\" | became active=%d | %s\n", (unsigned long)clicks, lastText.UTF8String, active, lastScreen.UTF8String);
  }
  return 0;
}
