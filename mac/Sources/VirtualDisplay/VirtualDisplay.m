#import "VirtualDisplay.h"

#if !__has_feature(objc_arc)
#error "VirtualDisplay needs ARC (Package.swift): without it the screen is never released"
#endif

// Only the parts of the private classes this file uses. Nothing here is linked against: every class
// comes from NSClassFromString, so the app still launches on a macOS that removed them.
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(retain) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property unsigned int serialNum, productID, vendorID;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property unsigned int hiDPI;
@property(retain) NSArray *modes;
@end
@interface CGVirtualDisplay : NSObject
@property(readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

@implementation DLVirtualScreen {
    id _display;   // the CGVirtualDisplay: the screen lives as long as this reference
}

+ (BOOL)available {
    return NSClassFromString(@"CGVirtualDisplay") && NSClassFromString(@"CGVirtualDisplayDescriptor")
        && NSClassFromString(@"CGVirtualDisplayMode") && NSClassFromString(@"CGVirtualDisplaySettings");
}

- (nullable instancetype)initWithName:(NSString *)name width:(unsigned int)width height:(unsigned int)height
                          refreshRate:(double)refreshRate hiDPI:(BOOL)hiDPI {
    if (!(self = [super init]) || ![DLVirtualScreen available]) return nil;
    unsigned int scale = hiDPI ? 2 : 1;
    CGVirtualDisplayDescriptor *d = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    d.queue = dispatch_get_main_queue();
    d.name = name;
    d.maxPixelsWide = width * scale;
    d.maxPixelsHigh = height * scale;
    d.sizeInMillimeters = CGSizeMake(1210, 680);   // a 55" 16:9 panel; only used for the reported size
    d.vendorID = 0x4459; d.productID = 0x5456; d.serialNum = 1;   // fixed, so macOS remembers its settings
    CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    if (!v || v.displayID == kCGNullDirectDisplay) return nil;
    CGVirtualDisplaySettings *s = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    s.hiDPI = hiDPI ? 1 : 0;
    // The first mode in the list decides whether macOS brings the screen online: measured on macOS 27,
    // a list that starts with the full-size HiDPI mode leaves it created but offline, never added to the
    // arrangement. Starting with a smaller mode brings it online; the app then switches to the wanted mode.
    Class mode = NSClassFromString(@"CGVirtualDisplayMode");
    s.modes = @[[[mode alloc] initWithWidth:width * 2 / 3 height:height * 2 / 3 refreshRate:refreshRate],
                [[mode alloc] initWithWidth:width height:height refreshRate:refreshRate]];
    if (![v applySettings:s]) return nil;
    _display = v;
    return self;
}

- (CGDirectDisplayID)displayID { return ((CGVirtualDisplay *)_display).displayID; }
@end
