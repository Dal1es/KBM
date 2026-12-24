// KBM 2.2 - iBuilder / nxnative
// Fiziksel klavye + fare -> dm_pad_set (oyuncu 1 kolu)
// Sol stick: WASD. Sag stick: fare bakisi.
// Sol tik ZR, sag tik ZL, orta tik RS.
// Space B, F A, R X, C Y, Q L, E R, Shift LS, Enter +, Tab -, oklar D-pad.
// F8 kilitle / ac.

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>

#pragma mark - Types & Constants

typedef void (*KBMPadSetFn)(uint64_t buttons, int32_t lx, int32_t ly, int32_t rx, int32_t ry);

// nn::hid::NpadButton, dm_input.h ile ayni bitler. Cubuklar ±32767, +Y yukari.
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

// GCKeyCode = USB HID usage. Harf kodlari sirayla degil (S=22, W=26, D=7).
enum {
    HID_A = 4,
    HID_C = 6,
    HID_D = 7,
    HID_E = 8,
    HID_F = 9,
    HID_Q = 20,
    HID_R = 21,
    HID_S = 22,
    HID_W = 26,
    HID_ENTER = 40,
    HID_TAB = 43,
    HID_SPACE = 44,
    HID_F8 = 65,
    HID_RIGHT = 79,
    HID_LEFT = 80,
    HID_DOWN = 81,
    HID_UP = 82,
    HID_LSHIFT = 225
};

enum {
    KBM_MOUSE_LEFT   = 250,
    KBM_MOUSE_RIGHT  = 251,
    KBM_MOUSE_MIDDLE = 252
};

#pragma mark - Globals

static KBMPadSetFn gPadFunctions[4];
static NSUInteger gPadFunctionCount = 0;
static CFTimeInterval gNextScan = 0;
static BOOL gAnnounced = NO;
static BOOL gSent = NO;

static BOOL gHeld[256];
static BOOL gLocked = NO;

static float gMouseDeltaX = 0.0f;
static float gMouseDeltaY = 0.0f;
static float gRightX = 0.0f;
static float gRightY = 0.0f;

static double gSensitivity = 1.8;

static NSMutableArray<NSMutableDictionary *> *gBindings = nil;
static CADisplayLink *gDisplayLink = nil;
static UIWindow *gOverlayWindow = nil;
static UILabel *gStatusLabel = nil;

#pragma mark - Forward Declarations

static void KBMPushPad(void);
static void KBMFindEngine(void);
static void KBMLoadSettings(void);
static void KBMSaveSettings(void);
static void KBMShowStatus(NSString *text);
static UIWindow *KBMGameWindow(void);
static void KBMHandleKey(int keyCode, BOOL pressed);
static void KBMAttachDevices(void);
static void KBMCreateOverlay(void);

static void KBMOnMain(void (^block)(void)) {
    if (NSThread.isMainThread) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

#pragma mark - Overlay window

@interface KBMWindow : UIWindow
@end

@implementation KBMWindow
- (BOOL)canBecomeKeyWindow { return NO; }
@end

#pragma mark - Helpers

static UIWindow *KBMGameWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w == gOverlayWindow || w.hidden) continue;
            if (w.isKeyWindow) return w;
            if (!fallback) fallback = w;
        }
    }
    return fallback;
}

static uint64_t KBMButtonForKey(int key) {
    switch (key) {
        case KBM_MOUSE_LEFT:   return SW_ZR;
        case KBM_MOUSE_RIGHT:  return SW_ZL;
        case KBM_MOUSE_MIDDLE: return SW_RS;
        case HID_SPACE:        return SW_B;
        case HID_F:            return SW_A;
        case HID_R:            return SW_X;
        case HID_C:            return SW_Y;
        case HID_Q:            return SW_L;
        case HID_E:            return SW_R;
        case HID_LSHIFT:       return SW_LS;
        case HID_ENTER:        return SW_PLUS;
        case HID_TAB:          return SW_MINUS;
        case HID_UP:           return SW_DUP;
        case HID_DOWN:         return SW_DDOWN;
        case HID_LEFT:         return SW_DLEFT;
        case HID_RIGHT:        return SW_DRIGHT;
        default:               return 0;
    }
}

static NSString *KBMKeyName(int key) {
    if (key == 0) return @"Tuş Seç";
    if (key == KBM_MOUSE_LEFT) return @"Sol Tık";
    if (key == KBM_MOUSE_RIGHT) return @"Sağ Tık";
    if (key == KBM_MOUSE_MIDDLE) return @"Orta Tık";
    if (key >= 4 && key <= 29) return [NSString stringWithFormat:@"%c", 'A' + (key - 4)];
    if (key >= 30 && key <= 38) return [NSString stringWithFormat:@"%d", key - 29];

    NSDictionary *names = @{
        @39: @"0",
        @(HID_ENTER): @"Enter",
        @(HID_TAB): @"Tab",
        @(HID_SPACE): @"Space",
        @(HID_LSHIFT): @"Shift"
    };
    return names[@(key)] ?: [NSString stringWithFormat:@"#%d", key];
}

#pragma mark - Engine Discovery

static void KBMFindEngine(void) {
    gPadFunctionCount = 0;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (strncmp(name, "/System/", 8) == 0 || strncmp(name, "/usr/", 5) == 0) continue;

        void *handle = dlopen(name, RTLD_LAZY | RTLD_NOLOAD);
        if (!handle) continue;

        KBMPadSetFn fn = (KBMPadSetFn)dlsym(handle, "dm_pad_set");
        dlclose(handle);

        if (fn && gPadFunctionCount < 4) {
            BOOL exists = NO;
            for (NSUInteger j = 0; j < gPadFunctionCount; j++) {
                if (gPadFunctions[j] == fn) {
                    exists = YES;
                    break;
                }
            }
            if (!exists) gPadFunctions[gPadFunctionCount++] = fn;
        }
    }
}

static void KBMFindEngineIfNeeded(void) {
    if (gPadFunctionCount > 0) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now < gNextScan) return;
    gNextScan = now + 0.5;
    KBMFindEngine();
}

#pragma mark - Settings

static NSMutableDictionary *KBMMakeBinding(NSString *type, int key, double x, double y) {
    return [@{
        @"type": type,
        @"key": @(key),
        @"x": @(x),
        @"y": @(y)
    } mutableCopy];
}

static void KBMSaveSettings(void) {
    if (gBindings) {
        [[NSUserDefaults standardUserDefaults] setObject:gBindings forKey:@"KBMBinds"];
    }
    [[NSUserDefaults standardUserDefaults] setDouble:gSensitivity forKey:@"KBMSens"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static void KBMLoadSettings(void) {
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:@"KBMBinds"];
    gBindings = [NSMutableArray array];

    for (id obj in saved) {
        if (![obj isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *b = [obj mutableCopy];
        if (!b[@"x"]) b[@"x"] = @0.5;
        if (!b[@"y"]) b[@"y"] = @0.5;
        [gBindings addObject:b];
    }

    if (gBindings.count == 0) {
        [gBindings addObjectsFromArray:@[
            KBMMakeBinding(@"joy",  0, 0.18, 0.70),
            KBMMakeBinding(@"look", 0, 0.72, 0.45),
            KBMMakeBinding(@"key", KBM_MOUSE_LEFT,  0.88, 0.62),
            KBMMakeBinding(@"key", KBM_MOUSE_RIGHT, 0.88, 0.42),
            KBMMakeBinding(@"key", HID_SPACE, 0.92, 0.82),
            KBMMakeBinding(@"key", HID_F,     0.78, 0.88),
            KBMMakeBinding(@"key", HID_R,     0.85, 0.88)
        ]];
    }

    double sens = [[NSUserDefaults standardUserDefaults] doubleForKey:@"KBMSens"];
    if (sens > 0.1) gSensitivity = MIN(6.0, MAX(0.3, sens));
}

#pragma mark - Core Input Logic

static void KBMSend(uint64_t buttons, int32_t lx, int32_t ly, int32_t rx, int32_t ry) {
    for (NSUInteger i = 0; i < gPadFunctionCount; i++) {
        gPadFunctions[i](buttons, lx, ly, rx, ry);
    }
}

static int32_t KBMAxis(float v) {
    return (int32_t)fmaxf(-32767.0f, fminf(32767.0f, v));
}

static void KBMPushPad(void) {
    if (gPadFunctionCount == 0) {
        gMouseDeltaX = 0.0f;
        gMouseDeltaY = 0.0f;
        return;
    }

    if (gLocked) {
        gMouseDeltaX = 0.0f;
        gMouseDeltaY = 0.0f;
        gRightX = 0.0f;
        gRightY = 0.0f;
        if (gSent) {
            KBMSend(0, 0, 0, 0, 0);
            gSent = NO;
        }
        return;
    }

    uint64_t buttons = 0;
    for (int i = 0; i < 256; i++) {
        if (gHeld[i]) buttons |= KBMButtonForKey(i);
    }

    float stickX = 0.0f, stickY = 0.0f;
    if (gHeld[HID_W]) stickY += 1.0f;
    if (gHeld[HID_S]) stickY -= 1.0f;
    if (gHeld[HID_A]) stickX -= 1.0f;
    if (gHeld[HID_D]) stickX += 1.0f;

    float len = sqrtf(stickX * stickX + stickY * stickY);
    if (len > 1.0f) {
        stickX /= len;
        stickY /= len;
    }

    int32_t lx = (int32_t)(stickX * 32767.0f);
    int32_t ly = (int32_t)(stickY * 32767.0f);

    gRightX += gMouseDeltaX * (float)gSensitivity * 0.35f;
    gRightY += gMouseDeltaY * (float)gSensitivity * 0.35f;
    gMouseDeltaX = 0.0f;
    gMouseDeltaY = 0.0f;

    gRightX *= 0.78f;
    gRightY *= 0.78f;
    if (fabsf(gRightX) < 0.02f) gRightX = 0.0f;
    if (fabsf(gRightY) < 0.02f) gRightY = 0.0f;

    int32_t rx = KBMAxis(gRightX * 1200.0f);
    int32_t ry = KBMAxis(gRightY * 1200.0f);

    BOOL active = buttons || lx || ly || rx || ry;
    if (!active && !gSent) return;

    KBMSend(buttons, lx, ly, rx, ry);
    gSent = active;
}

static void KBMHandleKey(int keyCode, BOOL pressed) {
    if (keyCode < 0 || keyCode >= 256) return;

    if (keyCode == HID_F8 && pressed) {
        gLocked = !gLocked;
        KBMShowStatus(gLocked ? @"KBM Kilitli" : @"KBM Aktif");
        return;
    }

    gHeld[keyCode] = pressed;
}

#pragma mark - Device Attachment

static void KBMAttachKeyboard(GCKeyboard *keyboard) {
    if (!keyboard.keyboardInput) return;
    keyboard.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *keyboardInput,
                                                 GCControllerButtonInput *key,
                                                 GCKeyCode keyCode,
                                                 BOOL pressed) {
        int code = (int)keyCode;
        KBMOnMain(^{ KBMHandleKey(code, pressed); });
    };
}

static void KBMAttachMouse(GCMouse *mouse) {
    if (!mouse.mouseInput) return;

    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *mouseInput, float deltaX, float deltaY) {
        KBMOnMain(^{
            if (gLocked) return;
            gMouseDeltaX += deltaX;
            gMouseDeltaY += deltaY;
        });
    };

    mouse.mouseInput.leftButton.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
        KBMOnMain(^{ KBMHandleKey(KBM_MOUSE_LEFT, pressed); });
    };
    if (mouse.mouseInput.rightButton) {
        mouse.mouseInput.rightButton.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
            KBMOnMain(^{ KBMHandleKey(KBM_MOUSE_RIGHT, pressed); });
        };
    }
    if (mouse.mouseInput.middleButton) {
        mouse.mouseInput.middleButton.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
            KBMOnMain(^{ KBMHandleKey(KBM_MOUSE_MIDDLE, pressed); });
        };
    }
}

static void KBMAttachDevices(void) {
    if (@available(iOS 14.0, *)) {
        KBMAttachKeyboard(GCKeyboard.coalescedKeyboard);
        [[NSNotificationCenter defaultCenter] addObserverForName:GCKeyboardDidConnectNotification
                                                          object:nil
                                                           queue:NSOperationQueue.mainQueue
                                                      usingBlock:^(NSNotification *note) {
            KBMAttachKeyboard(note.object);
        }];

        for (GCMouse *mouse in GCMouse.mice) KBMAttachMouse(mouse);
        [[NSNotificationCenter defaultCenter] addObserverForName:GCMouseDidConnectNotification
                                                          object:nil
                                                           queue:NSOperationQueue.mainQueue
                                                      usingBlock:^(NSNotification *note) {
            KBMAttachMouse(note.object);
        }];
    }
}

#pragma mark - Overlay

@interface KBMOverlayView : UIView
- (void)rebuild;
@end

@implementation KBMOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    return self;
}

- (void)rebuild {
    for (UIView *v in self.subviews) [v removeFromSuperview];

    for (NSDictionary *b in gBindings) {
        NSString *type = b[@"type"];
        CGFloat x = [b[@"x"] doubleValue] * self.bounds.size.width;
        CGFloat y = [b[@"y"] doubleValue] * self.bounds.size.height;

        UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 72, 26)];
        label.center = CGPointMake(x, y);
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont boldSystemFontOfSize:11];
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
        label.layer.cornerRadius = 6;
        label.clipsToBounds = YES;

        if ([type isEqualToString:@"joy"]) label.text = @"JOY";
        else if ([type isEqualToString:@"look"]) label.text = @"LOOK";
        else label.text = KBMKeyName([b[@"key"] intValue]);

        [self addSubview:label];
    }
}

@end

static KBMOverlayView *gOverlayView = nil;

static void KBMCreateOverlay(void) {
    if (gOverlayWindow) return;
    UIWindow *gameWin = KBMGameWindow();
    if (!gameWin.windowScene) return;

    gOverlayWindow = [[KBMWindow alloc] initWithWindowScene:gameWin.windowScene];
    gOverlayWindow.frame = gameWin.bounds;
    gOverlayWindow.windowLevel = UIWindowLevelStatusBar + 1;
    gOverlayWindow.backgroundColor = [UIColor clearColor];
    gOverlayWindow.userInteractionEnabled = NO;
    gOverlayWindow.hidden = NO;

    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = [UIColor clearColor];
    root.view.userInteractionEnabled = NO;
    gOverlayWindow.rootViewController = root;

    gOverlayView = [[KBMOverlayView alloc] initWithFrame:root.view.bounds];
    [root.view addSubview:gOverlayView];
    [gOverlayView rebuild];

    gStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 48, 260, 28)];
    gStatusLabel.font = [UIFont boldSystemFontOfSize:13];
    gStatusLabel.textColor = [UIColor colorWithRed:0.3 green:1.0 blue:0.4 alpha:1.0];
    gStatusLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.65];
    gStatusLabel.textAlignment = NSTextAlignmentCenter;
    gStatusLabel.layer.cornerRadius = 6;
    gStatusLabel.clipsToBounds = YES;
    gStatusLabel.alpha = 0.0;
    [gOverlayWindow addSubview:gStatusLabel];
}

static void KBMSyncOverlayFrame(void) {
    UIWindow *gameWin = KBMGameWindow();
    if (!gameWin || !gOverlayWindow) return;
    if (gameWin.windowScene && gOverlayWindow.windowScene != gameWin.windowScene) {
        gOverlayWindow.windowScene = gameWin.windowScene;
    }
    if (!CGRectEqualToRect(gOverlayWindow.frame, gameWin.bounds)) {
        gOverlayWindow.frame = gameWin.bounds;
        [gOverlayView rebuild];
    }
}

static void KBMShowStatus(NSString *text) {
    if (!gStatusLabel) return;
    gStatusLabel.text = text;
    gStatusLabel.alpha = 1.0;
    [UIView animateWithDuration:0.25 delay:1.6 options:UIViewAnimationOptionCurveEaseOut animations:^{
        gStatusLabel.alpha = 0.0;
    } completion:nil];
}

#pragma mark - Runner

@interface KBMRunner : NSObject
- (void)tick;
@end

@implementation KBMRunner
- (void)tick {
    KBMFindEngineIfNeeded();
    if (!gOverlayWindow) KBMCreateOverlay();
    else KBMSyncOverlayFrame();

    if (gPadFunctionCount > 0 && !gAnnounced) {
        gAnnounced = YES;
        KBMShowStatus([NSString stringWithFormat:@"KBM Hazır • %lu", (unsigned long)gPadFunctionCount]);
    }
    KBMPushPad();
}
@end

static KBMRunner *gRunner = nil;

#pragma mark - Initialization

__attribute__((constructor))
static void KBMInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        memset(gHeld, 0, sizeof(gHeld));
        KBMLoadSettings();
        KBMAttachDevices();

        gRunner = [KBMRunner new];
        gDisplayLink = [CADisplayLink displayLinkWithTarget:gRunner selector:@selector(tick)];
        if (@available(iOS 15.0, *)) {
            gDisplayLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
        } else {
            gDisplayLink.preferredFramesPerSecond = 120;
        }
        [gDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    });
}
