// A virtual screen for TV mode and the extra screens, made with CoreGraphics' undocumented CGVirtualDisplay classes (the
// ones virtual-display apps use). The classes are looked up at run time, so a macOS without them
// makes `available` false instead of stopping the app from launching.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// The screen exists while this object lives; releasing it (or the process ending) removes it.
@interface DLVirtualScreen : NSObject
/// This macOS has the classes.
+ (BOOL)available;
/// Why the last creation returned nil, for the log.
+ (NSString *)lastFailure;
/// This display was made by Daylit (TV mode or an extra screen), by its vendor and model: true from the moment macOS
/// lists it, even for a screen left over from an earlier Daylit process.
+ (BOOL)isDaylitScreen:(CGDirectDisplayID)displayID;
/// A screen of `width` x `height` points at `refreshRate` Hz, twice the pixels when `hiDPI`. `modeSizes` are
/// NSValue sizes in points, in the order macOS gets them (first = what brings the screen online). `serial`
/// tells screens apart. Nil on failure.
- (nullable instancetype)initWithName:(NSString *)name width:(unsigned int)width height:(unsigned int)height
                          refreshRate:(double)refreshRate hiDPI:(BOOL)hiDPI serial:(unsigned int)serial
                     sizeInMillimeters:(CGSize)millimeters modeSizes:(NSArray<NSValue *> *)modeSizes;
@property(readonly) CGDirectDisplayID displayID;
@end

NS_ASSUME_NONNULL_END
