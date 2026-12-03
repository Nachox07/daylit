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
                          refreshRate:(double)refreshRate hiDPI:(BOOL)hiDPI serial:(unsigned int)serial
                     sizeInMillimeters:(CGSize)millimeters modeSizes:(NSArray<NSValue *> *)modeSizes {
    if (!(self = [super init]) || ![DLVirtualScreen available]) return nil;
    unsigned int scale = hiDPI ? 2 : 1;
    CGVirtualDisplayDescriptor *d = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    d.queue = dispatch_get_main_queue();
    d.name = name;
    d.maxPixelsWide = width * scale;
    d.maxPixelsHigh = height * scale;
    d.sizeInMillimeters = millimeters;   // only used for the reported size
    d.vendorID = 0x4459; d.productID = 0x5456; d.serialNum = serial;   // fixed per screen, so macOS remembers its settings
    CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    if (!v || v.displayID == kCGNullDirectDisplay) return nil;
    CGVirtualDisplaySettings *s = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    s.hiDPI = hiDPI ? 1 : 0;
    // The caller's list order matters: the first mode decides whether macOS brings the screen online (the
    // list is built in DaylitCore, VirtualScreen.modeList, which explains why it starts smaller).
    Class mode = NSClassFromString(@"CGVirtualDisplayMode");
    NSMutableArray *modes = [NSMutableArray array];
    for (NSValue *size in modeSizes) {
        [modes addObject:[[mode alloc] initWithWidth:(unsigned int)size.sizeValue.width height:(unsigned int)size.sizeValue.height refreshRate:refreshRate]];
    }
    s.modes = modes;
    if (![v applySettings:s]) return nil;
    _display = v;
    return self;
}

- (CGDirectDisplayID)displayID { return ((CGVirtualDisplay *)_display).displayID; }
@end
