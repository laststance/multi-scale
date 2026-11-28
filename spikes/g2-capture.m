// Gate G2 spike: capture a virtual display with wallpaper excluded.
// Questions: is the background transparent, and how late are frames?
#import <Cocoa/Cocoa.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <CoreImage/CoreImage.h>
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

static uint64_t gFlipTime = 0;
static int gExpectedColor = 0, gSeenColor = -1;
static NSMutableArray<NSNumber *> *gLatencies, *gDeliver;
static CGPoint gSamplePx, gEmptyPx, gMenuPx;
static BOOL gDumped = NO; static int gPrintDirty = 0;
static NSString *gDumpPath;
static int gFrames = 0, gIdleStatus = 0, gOtherStatus = 0, gDirtyEmpty = 0, gDirtyNonEmpty = 0;

static double machToMs(uint64_t t) { static mach_timebase_info_data_t tb; if (!tb.denom) mach_timebase_info(&tb); return (double)t * tb.numer / tb.denom / 1e6; }
static void pump(double s) {
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:s];
  while ([until timeIntervalSinceNow] > 0) {
    @autoreleasepool {
      NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01] inMode:NSDefaultRunLoopMode dequeue:YES];
      if (ev) [NSApp sendEvent:ev];
    }
  }
}
static void stats(NSString *label, NSMutableArray<NSNumber *> *a) {
  if (a.count == 0) { printf("%s: no samples\n", label.UTF8String); return; }
  NSArray *s = [a sortedArrayUsingSelector:@selector(compare:)];
  double sum = 0; for (NSNumber *n in s) sum += n.doubleValue;
  printf("%s: n=%lu min=%.1f median=%.1f p95=%.1f max=%.1f mean=%.1f ms\n", label.UTF8String, (unsigned long)s.count,
         [s.firstObject doubleValue], [s[s.count / 2] doubleValue], [s[(NSUInteger)((s.count - 1) * 0.95)] doubleValue], [s.lastObject doubleValue], sum / s.count);
}

@interface Out : NSObject <SCStreamOutput, SCStreamDelegate>
@end
@implementation Out
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error { printf("STREAM_STOPPED: %s\n", error.localizedDescription.UTF8String); }
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen) return;
  uint64_t nowT = mach_absolute_time();
  CFArrayRef atts = CMSampleBufferGetSampleAttachmentsArray(sb, false);
  if (!atts || CFArrayGetCount(atts) == 0) return;
  NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(atts, 0);
  NSInteger st = [info[SCStreamFrameInfoStatus] integerValue];
  if (st == SCFrameStatusIdle) { gIdleStatus++; return; }
  if (st != SCFrameStatusComplete) { gOtherStatus++; return; }
  NSArray *dirty = info[SCStreamFrameInfoDirtyRects];
  if (dirty.count == 0) gDirtyEmpty++; else gDirtyNonEmpty++;
  if (gPrintDirty > 0 && dirty.count) { gPrintDirty--; NSMutableString *s = [NSMutableString string];
    for (NSDictionary *r in dirty) { CGRect rr = CGRectZero; CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)r, &rr); [s appendFormat:@"(%.0f,%.0f %.0fx%.0f) ", rr.origin.x, rr.origin.y, rr.size.width, rr.size.height]; }
    printf("  DIRTY %s\n", s.UTF8String); }
  CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
  if (!pb) return;
  gFrames++;
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  uint8_t *base = CVPixelBufferGetBaseAddress(pb);
  size_t bpr = CVPixelBufferGetBytesPerRow(pb), w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb);
  uint8_t *s = base + (size_t)gSamplePx.y * bpr + (size_t)gSamplePx.x * 4;
  int color = s[2] > s[1] ? 0 : 1;
  if (!gDumped) {
    gDumped = YES;
    uint8_t *e = base + (size_t)gEmptyPx.y * bpr + (size_t)gEmptyPx.x * 4, *m = base + (size_t)gMenuPx.y * bpr + (size_t)gMenuPx.x * 4;
    printf("FIRST_FRAME %zux%zu px, contentScale=%s\n", w, h, [[info[SCStreamFrameInfoScaleFactor] description] UTF8String]);
    printf("  test window px  BGRA=%d,%d,%d,%d\n", s[0], s[1], s[2], s[3]);
    printf("  empty desktop px BGRA=%d,%d,%d,%d\n", e[0], e[1], e[2], e[3]);
    printf("  menu bar px     BGRA=%d,%d,%d,%d\n", m[0], m[1], m[2], m[3]);
    CIImage *ci = [CIImage imageWithCVPixelBuffer:pb];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCIImage:ci];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:gDumpPath atomically:YES];
  }
  if (color != gSeenColor) {
    if (gSeenColor != -1 && color == gExpectedColor && gFlipTime) {
      @synchronized(gLatencies) { [gLatencies addObject:@(machToMs(nowT - gFlipTime))]; }
      NSNumber *disp = info[SCStreamFrameInfoDisplayTime];
      if (disp) { @synchronized(gDeliver) { [gDeliver addObject:@(machToMs(nowT - disp.unsignedLongLongValue))]; } }
    }
    gSeenColor = color;
  }
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
}
@end

int main(int argc, const char **argv) {
  @autoreleasepool {
    double hz = argc > 1 ? atof(argv[1]) : 60;
    gDumpPath = argc > 2 ? [NSString stringWithUTF8String:argv[2]] : @"/tmp/g2-frame.png";
    gLatencies = [NSMutableArray array]; gDeliver = [NSMutableArray array];
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; [NSApp finishLaunching];
    CGDirectDisplayID mainID = CGMainDisplayID();
    NSUInteger W = 1382, H = 892;

    CGVirtualDisplayDescriptor *desc = [[CGVirtualDisplayDescriptor alloc] init];
    desc.queue = dispatch_get_main_queue(); desc.name = @"multi-scale G2";
    desc.maxPixelsWide = (unsigned int)(W * 2); desc.maxPixelsHigh = (unsigned int)(H * 2);
    desc.sizeInMillimeters = CGSizeMake(W * 25.4 / 127.0, H * 25.4 / 127.0);
    desc.vendorID = 0x4D53; desc.productID = 0x0001; desc.serialNum = 0x0001;
    CGVirtualDisplay *vd = [[CGVirtualDisplay alloc] initWithDescriptor:desc];
    CGVirtualDisplaySettings *settings = [[CGVirtualDisplaySettings alloc] init];
    settings.hiDPI = 1; settings.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:W height:H refreshRate:hz]];
    if (!vd || ![vd applySettings:settings]) { printf("CREATE_FAILED\n"); return 1; }
    CGDirectDisplayID vid = vd.displayID;
    CGRect mb = CGDisplayBounds(mainID);
    CGDisplayConfigRef cfg = NULL; CGBeginDisplayConfiguration(&cfg);
    CGConfigureDisplayOrigin(cfg, vid, (int32_t)CGRectGetMaxX(mb), (int32_t)CGRectGetMaxY(mb));
    CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    pump(1.5);
    CGRect vb = CGDisplayBounds(vid);
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(vid);
    printf("VIRTUAL id=%u bounds=(%.0f,%.0f %.0fx%.0f) refresh=%.0f Hz\n", vid, vb.origin.x, vb.origin.y, vb.size.width, vb.size.height, cur ? CGDisplayModeGetRefreshRate(cur) : -1);
    if (cur) CGDisplayModeRelease(cur);
    NSScreen *vs = nil;
    for (NSScreen *s in NSScreen.screens) if ([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == vid) vs = s;
    if (!vs) { printf("NO_NSSCREEN\n"); return 1; }

    // A test window of our own on the virtual display.
    NSRect vf = vs.visibleFrame;
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(NSMinX(vf) + 120, NSMinY(vf) + 120, 640, 420)
                                               styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    win.title = @"G2 test window"; win.releasedWhenClosed = NO;
    win.contentView.wantsLayer = YES;
    win.contentView.layer.backgroundColor = NSColor.redColor.CGColor;
    [win orderFrontRegardless];
    [win setFrame:NSMakeRect(NSMinX(vf) + 120, NSMinY(vf) + 120, 640, 420) display:YES];
    pump(0.6);
    NSArray *wi = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, (CGWindowID)win.windowNumber));
    CGRect wb = CGRectZero; if (wi.count) CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)wi[0][(id)kCGWindowBounds], &wb);
    printf("TEST_WINDOW cg-bounds=(%.0f,%.0f %.0fx%.0f) on-virtual=%d\n", wb.origin.x, wb.origin.y, wb.size.width, wb.size.height, CGRectContainsRect(vb, wb));
    gSamplePx = CGPointMake((CGRectGetMidX(wb) - vb.origin.x) * 2, (CGRectGetMidY(wb) - vb.origin.y) * 2);
    gEmptyPx = CGPointMake((W - 40) * 2, (H - 40) * 2);
    gMenuPx = CGPointMake(W, 20);

    __block SCDisplay *display = nil; __block NSArray<SCWindow *> *windows = nil; __block BOOL done = NO;
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *c, NSError *err) {
      if (err) printf("SHAREABLE_ERROR: %s\n", err.localizedDescription.UTF8String);
      for (SCDisplay *d in c.displays) if (d.displayID == vid) display = d;
      windows = c.windows; done = YES;
    }];
    while (!done) pump(0.05);
    if (!display) { printf("NO_SCDISPLAY\n"); return 1; }
    NSMutableArray<SCWindow *> *excluded = [NSMutableArray array];
    printf("WINDOWS on the virtual display:\n");
    for (SCWindow *w in windows) {
      if (!CGRectIntersectsRect(w.frame, vb)) continue;
      BOOL ex = w.windowLayer < 0 || w.windowLayer == 24 || w.windowLayer == 25;
      if (argc > 3 && w.owningApplication.processID != getpid()) ex = YES;
      if (ex) [excluded addObject:w];
      printf("  layer=%ld app=%s frame=(%.0f,%.0f %.0fx%.0f) %s\n", (long)w.windowLayer, w.owningApplication.bundleIdentifier.UTF8String ?: "?",
             w.frame.origin.x, w.frame.origin.y, w.frame.size.width, w.frame.size.height, ex ? "EXCLUDED" : "kept");
    }
    NSArray *cgl = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    for (NSDictionary *w in cgl) { CGRect r = CGRectZero; CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r);
      if (CGRectIntersectsRect(r, vb)) printf("  CG layer=%d owner=%s alpha=%.2f size=%.0fx%.0f\n", [w[(id)kCGWindowLayer] intValue], [w[(id)kCGWindowOwnerName] UTF8String] ?: "?", [w[(id)kCGWindowAlpha] doubleValue], r.size.width, r.size.height); }
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:excluded];
    SCStreamConfiguration *sc = [[SCStreamConfiguration alloc] init];
    sc.width = W * 2; sc.height = H * 2; sc.pixelFormat = kCVPixelFormatType_32BGRA; sc.showsCursor = NO; sc.queueDepth = 5;
    sc.minimumFrameInterval = CMTimeMake(1, 120); sc.backgroundColor = CGColorGetConstantColor(kCGColorClear); sc.colorSpaceName = kCGColorSpaceSRGB;
    if (argc > 4) { sc.sourceRect = CGRectMake(0, 30, W, H - 30); sc.width = W * 2; sc.height = (H - 30) * 2; gSamplePx.y -= 60; gEmptyPx.y -= 60; printf("SOURCE_RECT crop: menu bar strip removed\n"); }
    Out *out = [[Out alloc] init];
    SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:sc delegate:out];
    NSError *err = nil;
    [stream addStreamOutput:out type:SCStreamOutputTypeScreen sampleHandlerQueue:dispatch_queue_create("g2.frames", DISPATCH_QUEUE_SERIAL) error:&err];
    if (err) { printf("ADD_OUTPUT_ERROR: %s\n", err.localizedDescription.UTF8String); return 1; }
    __block BOOL started = NO; double t0 = CFAbsoluteTimeGetCurrent();
    [stream startCaptureWithCompletionHandler:^(NSError *e) { if (e) printf("START_ERROR: %s\n", e.localizedDescription.UTF8String); started = YES; }];
    while (!started) pump(0.05);
    double tw = CFAbsoluteTimeGetCurrent(); while (!gDumped && CFAbsoluteTimeGetCurrent() - tw < 4) pump(0.05);
    printf("STREAM_STARTED first frame after %.0f ms\n", (CFAbsoluteTimeGetCurrent() - t0) * 1000);
    if (!gDumped) { printf("NO_FRAME\n"); }

    gPrintDirty = 4;
    int framesBeforeIdle = gFrames, idleBefore = gIdleStatus, deBefore = gDirtyEmpty, dnBefore = gDirtyNonEmpty; pump(1.0);
    printf("IDLE 1.0 s: complete=%d (dirty-empty=%d dirty-nonempty=%d) idle-status=%d\n", gFrames - framesBeforeIdle, gDirtyEmpty - deBefore, gDirtyNonEmpty - dnBefore, gIdleStatus - idleBefore);

    for (int i = 0; i < 40; i++) {
      int next = (i % 2 == 0) ? 1 : 0;
      [CATransaction begin]; [CATransaction setDisableActions:YES];
      win.contentView.layer.backgroundColor = (next ? NSColor.greenColor : NSColor.redColor).CGColor;
      [CATransaction commit]; [CATransaction flush];
      gExpectedColor = next; gFlipTime = mach_absolute_time();
      pump(0.12 + (arc4random_uniform(80) / 1000.0));
    }
    stats(@"FLIP_TO_FRAME_DELIVERED", gLatencies);
    stats(@"DISPLAYTIME_TO_DELIVERED", gDeliver);
    __block BOOL stopped = NO; [stream stopCaptureWithCompletionHandler:^(NSError *e) { stopped = YES; }];
    while (!stopped) pump(0.05);
    [win close]; vd = nil; pump(1.0);
    printf("DONE frame dump: %s\n", gDumpPath.UTF8String);
  }
  return 0;
}
