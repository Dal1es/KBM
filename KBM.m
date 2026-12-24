**Bölüm 1/3**

```objective-c
// KBM 2.0 - iBuilder direct engine input
// Physical keyboard/mouse -> dm_pad_set

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>

typedef void (*KBMPadSetFn)(uint64_t buttons,
                            int32_t lx, int32_t ly,
                            int32_t rx, int32_t ry);

enum {
    SW_A      = 1ULL << 0,
    SW_B      = 1ULL << 1,
    SW_X      = 1ULL << 2,
    SW_Y      = 1ULL << 3,
    SW_LS     = 1ULL << 4,
    SW_RS     = 1ULL << 5,
    SW_L      = 1ULL << 6,
    SW_R      = 1ULL << 7,
    SW_ZL     = 1ULL << 8,
    SW_ZR     = 1ULL << 9,
    SW_PLUS   = 1ULL << 10,
    SW_MINUS  = 1ULL << 11,
    SW_DLEFT  = 1ULL << 12,
    SW_DUP    = 1ULL << 13,
    SW_DRIGHT = 1ULL << 14,
    SW_DDOWN  = 1ULL << 15
};

enum {
    KBM_MOUSE_LEFT = 250,
    KBM_MOUSE_RIGHT = 251,
    KBM_MOUSE_MIDDLE = 252,
    KBM_KEY_ALT_LEFT = 226,
    KBM_KEY_ALT_RIGHT = 230,
    KBM_KEY_F8 = 65
};

@class KBMOverlay;

static KBMOverlay *gOverlay;
static UILabel *gStatusLabel;
static KBMPadSetFn gPadFunctions[4];
static NSUInteger gPadFunctionCount = 0;

static BOOL gHeld[256];
static BOOL gTapped[256];
static BOOL gLocked = NO;
static BOOL gEditing = NO;

static float gMouseDeltaX = 0.0f;
static float gMouseDeltaY = 0.0f;
static float gRightX = 0.0f;
static float gRightY = 0.0f;
static CFTimeInterval gLastMouseTime = 0.0;

static double gSensitivity = 1.0;
static int gLastKey = 0;

static uint64_t gLastButtons = 0;
static int32_t gLastAxes[4] = { 0, 0, 0, 0 };
static BOOL gHasSentState = NO;

static NSMutableArray<NSMutableDictionary *> *gBindings;

static void KBMPushPad(void);
static void KBMSetLocked(BOOL locked);
static void KBMSaveSettings(void);
static void KBMFindEngine(void);
static void KBMAttachDevices(void);
static void KBMShowStatus(void);

@interface KBMOverlay : UIView
@property(nonatomic, strong) NSMutableArray<UIView *> *items;
@property(nonatomic, strong) UIButton *menu;
@property(nonatomic, strong) NSMutableDictionary *selected;
- (void)rebuild;
- (void)toggleEdit;
@end

#pragma mark - Window

static UIWindow *KBMGameWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) return window;
        }
    }
    return nil;
}

#pragma mark - HID key to Switch button

static uint64_t KBMButtonForKey(int key) {
    switch (key) {
        case KBM_MOUSE_LEFT:   return SW_ZR;
        case KBM_MOUSE_RIGHT:  return SW_ZL;
        case KBM_MOUSE_MIDDLE: return SW_RS;
        case 44:  return SW_B;
        case 9:   return SW_A;
        case 21:  return SW_X;
        case 6:   return SW_Y;
        case 20:  return SW_L;
        case 8:   return SW_R;
        case 225: return SW_LS;
        case 25:  return SW_RS;
        case 40:  return SW_PLUS;
        case 43:  return SW_MINUS;
        case 82: return SW_DUP;
        case 81: return SW_DDOWN;
        case 80: return SW_DLEFT;
        case 79: return SW_DRIGHT;
        default: return 0;
    }
}

static NSString *KBMKeyName(int key) {
    if (key == 0) return @"Tuş seç";
    if (key == KBM_MOUSE_LEFT) return @"Sol tik";
    if (key == KBM_MOUSE_RIGHT) return @"Sağ tik";
    if (key == KBM_MOUSE_MIDDLE) return @"Orta tik";
    if (key >= 4 && key <= 29)
        return [NSString stringWithFormat:@"%c", 'A' + key - 4];
    if (key >= 30 && key <= 38)
        return [NSString stringWithFormat:@"%d", key - 29];

    NSDictionary *names = @{
        @39: @"0", @40: @"Enter", @43: @"Tab",
        @44: @"Space", @225: @"Shift"
    };
    return names[@(key)] ?: [NSString stringWithFormat:@"#%d", key];
}

#pragma mark - Engine discovery

static void KBMFindEngine(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *imageName = _dyld_get_image_name(i);
        if (!imageName) continue;
        if (!strncmp(imageName, "/System/", 8) ||
            !strncmp(imageName, "/usr/", 5)) continue;

        void *handle = dlopen(imageName, RTLD_LAZY | RTLD_NOLOAD);
        if (!handle) continue;

        KBMPadSetFn function =
            (KBMPadSetFn)dlsym(handle, "dm_pad_set");

        dlclose(handle);
        if (!function) continue;

        BOOL alreadyAdded = NO;
        for (NSUInteger j = 0; j < gPadFunctionCount; j++) {
            if (gPadFunctions[j] == function) {
                alreadyAdded = YES;
                break;
            }
        }

        if (!alreadyAdded && gPadFunctionCount < 4)
            gPadFunctions[gPadFunctionCount++] = function;
    }
}

#pragma mark - Settings

static NSMutableDictionary *KBMMakeBinding(NSString *type,
                                           int key,
                                           double x,
                                           double y) {
    return [@{
        @"type": type,
        @"key": @(key),
        @"x": @(x),
        @"y": @(y)
    } mutableCopy];
}

static void KBMSaveSettings(void) {
    if (gBindings) {
        [NSUserDefaults.standardUserDefaults setObject:gBindings
                                                forKey:@"KBMBinds"];
    }
    [NSUserDefaults.standardUserDefaults setDouble:gSensitivity
                                            forKey:@"KBMSens"];
}

static void KBMLoadSettings(void) {
    NSArray *saved =
        [NSUserDefaults.standardUserDefaults arrayForKey:@"KBMBinds"];

    gBindings = [NSMutableArray array];

    for (id object in saved) {
        if (![object isKindOfClass:NSDictionary.class]) continue;

        NSMutableDictionary *binding = [object mutableCopy];
        NSString *type = binding[@"type"];

        if ([type isEqualToString:@"tap"]) {
            int oldKey = [binding[@"key"] intValue];
            if (oldKey == -1) oldKey = KBM_MOUSE_LEFT;
            if (oldKey == -2) oldKey = KBM_MOUSE_RIGHT;
            binding[@"type"] = @"key";
            binding[@"key"] = @(oldKey);
        }

        if (![binding[@"x"] respondsToSelector:@selector(doubleValue)])
            binding[@"x"] = @0.5;
        if (![binding[@"y"] respondsToSelector:@selector(doubleValue)])
            binding[@"y"] = @0.5;

        [gBindings addObject:binding];
    }

    if (gBindings.count == 0) {
        [gBindings addObjectsFromArray:@[
            KBMMakeBinding(@"joy", 0, 0.18, 0.70),
            KBMMakeBinding(@"look", 0, 0.65, 0.45),
            KBMMakeBinding(@"key", KBM_MOUSE_LEFT, 0.88, 0.65),
            KBMMakeBinding(@"key", KBM_MOUSE_RIGHT, 0.90, 0.42),
            KBMMakeBinding(@"key", 44, 0.93, 0.82),
            KBMMakeBinding(@"key", 21, 0.78, 0.88),
            KBMMakeBinding(@"key", 6, 0.85, 0.88)
        ]];
    }

    double stored =
        [NSUserDefaults.standardUserDefaults doubleForKey:@"KBMSens"];
    if (stored > 0.0)
        gSensitivity = MIN(5.0, MAX(0.2, stored));

    KBMSaveSettings();
}

static CGPoint KBMPositionForBinding(NSDictionary *binding) {
    UIWindow *window = KBMGameWindow();
    CGSize size = window ? window.bounds.size : UIScreen.mainScreen.bounds.size;

    return CGPointMake([binding[@"x"] doubleValue] * size.width,
                       [binding[@"y"] doubleValue] * size.height);
}

static NSDictionary *KBMFirstBindingOfType(NSString *type) {
    for (NSDictionary *binding in gBindings) {
        if ([binding[@"type"] isEqualToString:type]) return binding;
    }
    return nil;
}
