// Fixture app for the gate spikes: a window that logs what it receives.
// Usage: fixture <log-file>
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach_time.h>

static NSString *gLogPath;
static double nowMs(void) { static mach_timebase_info_data_t tb; if (!tb.denom) mach_timebase_info(&tb); return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6; }
static void logLine(NSString *line) {
  NSString *full = [NSString stringWithFormat:@"%.3f %@\n", nowMs(), line];
  NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:gLogPath];
  if (!h) { [full writeToFile:gLogPath atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; }
  [h seekToEndOfFile]; [h writeData:[full dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
}

@interface FlippedView : NSView
@end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface ColorView : NSView
@end
@implementation ColorView
- (void)mouseDown:(NSEvent *)e { logLine([NSString stringWithFormat:@"COLORVIEW_MOUSEDOWN window=(%.0f,%.0f)", e.locationInWindow.x, e.locationInWindow.y]); }
- (void)scrollWheel:(NSEvent *)e { logLine([NSString stringWithFormat:@"SCROLL dy=%.1f", e.scrollingDeltaY]); }
@end

@interface AppDelegate : NSObject <NSApplicationDelegate, NSTextFieldDelegate, NSWindowDelegate>
@property NSWindow *window;
@property NSTextField *field, *label;
@property ColorView *color;
@property int count;
@end

@implementation AppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(220, 260, 900, 600)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable | NSWindowStyleMaskClosable
                                              backing:NSBackingStoreBuffered defer:NO];
  self.window.title = @"multi-scale fixture";
  self.window.delegate = self;
  self.window.minSize = NSMakeSize(500, 360);
  FlippedView *root = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, 900, 600)];
  root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  self.window.contentView = root;

  self.field = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 20, 300, 24)];
  self.field.placeholderString = @"type here";
  self.field.delegate = self;
  [root addSubview:self.field];

  NSButton *button = [NSButton buttonWithTitle:@"Count" target:self action:@selector(clicked:)];
  button.frame = NSMakeRect(20, 60, 120, 32);
  [root addSubview:button];

  self.label = [NSTextField labelWithString:@"count: 0"];
  self.label.frame = NSMakeRect(160, 66, 200, 20);
  [root addSubview:self.label];

  NSTextField *para = [NSTextField wrappingLabelWithString:@"The quick brown fox jumps over the lazy dog. This paragraph wraps to the width of the window, so a narrower window shows more lines. Sphinx of black quartz, judge my vow. Pack my box with five dozen liquor jugs."];
  para.frame = NSMakeRect(20, 104, 860, 60);
  para.autoresizingMask = NSViewWidthSizable;
  [root addSubview:para];

  self.color = [[ColorView alloc] initWithFrame:NSMakeRect(0, 180, 900, 420)];
  self.color.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  self.color.wantsLayer = YES;
  self.color.layer.backgroundColor = NSColor.redColor.CGColor;
  [root addSubview:self.color];

  [self.window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  logLine([NSString stringWithFormat:@"LAUNCHED pid=%d", getpid()]);
}
- (void)clicked:(id)sender {
  self.count++;
  self.label.stringValue = [NSString stringWithFormat:@"count: %d", self.count];
  [CATransaction begin]; [CATransaction setDisableActions:YES];
  self.color.layer.backgroundColor = (self.count % 2 ? NSColor.greenColor : NSColor.redColor).CGColor;
  [CATransaction commit];
  logLine([NSString stringWithFormat:@"CLICK count=%d", self.count]);
}
- (void)controlTextDidChange:(NSNotification *)n { logLine([NSString stringWithFormat:@"TEXT %@", self.field.stringValue]); }
- (void)applicationDidBecomeActive:(NSNotification *)n { logLine(@"ACTIVE"); }
- (void)applicationDidResignActive:(NSNotification *)n { logLine(@"INACTIVE"); }
- (void)windowDidResize:(NSNotification *)n { logLine([NSString stringWithFormat:@"RESIZED %.0fx%.0f", self.window.frame.size.width, self.window.frame.size.height]); }
- (void)windowDidChangeScreen:(NSNotification *)n { logLine([NSString stringWithFormat:@"SCREEN backing=%.1f", self.window.backingScaleFactor]); }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return YES; }
@end

int main(int argc, const char **argv) {
  @autoreleasepool {
    gLogPath = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"/tmp/multi-scale-fixture.log";
    [@"" writeToFile:gLogPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    AppDelegate *d = [[AppDelegate alloc] init];
    app.delegate = d;
    [app run];
  }
  return 0;
}
