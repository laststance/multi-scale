// Declarations of Apple private API used by multi-scale.
//
// Nothing here is documented by Apple and any of it can change in a macOS
// update. Only two targets import this module: the keeper (virtual displays)
// and the app (window numbers). `multi-scale doctor` checks at run time that
// the classes exist and reports MS3001 when they do not.

#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A weak reference: a macOS without these classes still loads the keeper,
// which then says so in its log and ends, instead of failing in the loader
// before it can say anything.
#define MS_WEAK_CLASS __attribute__((weak_import))

@class CGVirtualDisplay;

/// One display mode of a virtual display. With `hiDPI` set on the settings,
/// width and height are in points and the backing store is twice as large.
MS_WEAK_CLASS
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width
                       height:(NSUInteger)height
                  refreshRate:(CGFloat)refreshRate;
@property(readonly, nonatomic) NSUInteger width;
@property(readonly, nonatomic) NSUInteger height;
@property(readonly, nonatomic) CGFloat refreshRate;
@end

/// The modes a virtual display offers, and whether it is HiDPI.
MS_WEAK_CLASS
@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@property(nonatomic) unsigned int hiDPI;
@end

/// Identity and limits of a virtual display. macOS remembers the arrangement
/// of a display by its vendor, product and serial numbers.
MS_WEAK_CLASS
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic, nullable) dispatch_queue_t queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int vendorID;
@property(copy, nonatomic, nullable) void (^terminationHandler)(id _Nullable, CGVirtualDisplay *_Nullable);
@end

/// A display that exists only as long as this object does.
MS_WEAK_CLASS
@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned int displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

/// The window-server number behind an Accessibility window element.
/// Public Accessibility has no way to get it; restore needs it to find a
/// journaled window again.
///
/// A weak import, like the classes above: on a macOS that no longer has it
/// the tool still starts, and can say what is missing. As a required import
/// its absence would end the process in the dynamic linker, before one line
/// of the tool ran. Call it through ``MSWindowNumber``.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *windowID) __attribute__((weak_import));

/// Whether this macOS has ``_AXUIElementGetWindow``.
static inline BOOL MSCanReadWindowNumbers(void) {
  return _AXUIElementGetWindow != NULL;
}

/// The window-server number behind an Accessibility window element.
///
/// @return `kAXErrorNotImplemented`, with the number left as it was, on a
///   macOS without the private function.
static inline AXError MSWindowNumber(AXUIElementRef element, CGWindowID *windowID) {
  if (_AXUIElementGetWindow == NULL) {
    return kAXErrorNotImplemented;
  }
  return _AXUIElementGetWindow(element, windowID);
}

NS_ASSUME_NONNULL_END
