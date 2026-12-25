
// KBM 2.3 - iBuilder / nxnative
// Physical Keyboard + Mouse -> dm_pad_set
// Player 1
//
// WASD: Left Stick
// Mouse: Right Stick
// Left Click: ZR
// Right Click: ZL
// Middle Click: RS
//
// Space: B
// F: A
// R: X
// C: Y
// Q: L
// E: R
// Left Shift: LS
// Enter: PLUS
// Tab: MINUS
// Arrows: D-Pad
// F8: Lock / Unlock

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import <stdint.h>

#pragma mark - Types

typedef void (*KBMPadSetFn)(
    uint64_t buttons,
    int32_t lx,
    int32_t ly,
    int32_t rx,
    int32_t ry
);

#pragma mark - Switch Buttons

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

#pragma mark - HID Keys

enum {
    HID_A      = 4,
    HID_C      = 6,
    HID_D      = 7,
    HID_E      = 8,
    HID_F      = 9,
    HID_Q      = 20,
    HID_R      = 21,
    HID_S      = 22,
    HID_W      = 26,

    HID_ENTER  = 40,
    HID_TAB    = 43,
    HID_SPACE  = 44,
    HID_F8     = 65,

    HID_RIGHT  = 79,
    HID_LEFT   = 80,
    HID_DOWN   = 81,
    HID_UP     = 82,

    HID_LSHIFT = 225
};

enum {
    KBM_MOUSE_LEFT   = 250,
    KBM_MOUSE_RIGHT  = 251,
    KBM_MOUSE_MIDDLE = 252
};

#pragma mark - Globals

static KBMPadSetFn gPadFunction = NULL;

static CFTimeInterval gNextScan = 0;

static BOOL gAnnounced = NO;
static BOOL gSent = NO;

static BOOL gHeld[256];

static BOOL gLocked = NO;
static BOOL gF8Held = NO;

static float gMouseDeltaX = 0.0f;
static float gMouseDeltaY = 0.0f;

static float gRightX = 0.0f;
static float gRightY = 0.0f;

static double gSensitivity = 1.8;

static NSMutableArray<NSMutableDictionary *> *gBindings = nil;

static GCKeyboard *gKeyboard = nil;
static GCKeyboardInput *gKeyboardInput = nil;

static BOOL gObserversInstalled = NO;

static CADisplayLink *gDisplayLink = nil;
static UIWindow *gOverlayWindow = nil;
static UILabel *gStatusLabel = nil;

@class KBMOverlayView;

static KBMOverlayView *gOverlayView = nil;

static id gKeyboardConnectObserver = nil;
static id gKeyboardDisconnectObserver = nil;
static id gMouseConnectObserver = nil;
static id gMouseDisconnectObserver = nil;

#pragma mark - Forward Declarations

static void KBMPushPad(void);
static void KBMFindEngine(void);
static void KBMLoadSettings(void);
static void KBMSaveSettings(void);
static void KBMShowStatus(NSString *text);
static UIWindow *KBMGameWindow(void);

static void KBMHandleKey(int keyCode, BOOL pressed);

static void KBMAttachDevices(void);
static void KBMAttachKeyboard(GCKeyboard *keyboard);
static void KBMAttachMouse(GCMouse *mouse);
static void KBMPollKeyboard(void);

static void KBMCreateOverlay(void);
static void KBMSyncOverlayFrame(void);
static void KBMClearInput(void);
static void KBMDestroyOverlay(void);

#pragma mark - Main Thread Helper

static void KBMOnMain(void (^block)(void)) {
    if (!block) return;

    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

#pragma mark - Overlay Window

@interface KBMWindow : UIWindow
@end

@implementation KBMWindow

- (BOOL)canBecomeKeyWindow {
    return NO;
}

@end

#pragma mark - Pointer Lock Controller

@interface KBMOverlayController : UIViewController
@end

@implementation KBMOverlayController

- (BOOL)prefersPointerLocked {
    if (@available(iOS 14.0, *)) {
        return YES;
    }

    return NO;
}

@end

#pragma mark - Game Window

static UIWindow *KBMGameWindow(void) {
    UIWindow *fallback = nil;

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {

        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }

        UIWindowScene *windowScene = (UIWindowScene *)scene;

        if (windowScene.activationState !=
            UISceneActivationStateForegroundActive) {
            continue;
        }

        for (UIWindow *window in windowScene.windows) {

            if (window == gOverlayWindow || window.hidden) {
                continue;
            }

            if (window.isKeyWindow) {
                return window;
            }

            if (!fallback) {
                fallback = window;
            }
        }
    }

    return fallback;
}

#pragma mark - Key Mapping

static uint64_t KBMButtonForKey(int key) {

    switch (key) {

        case KBM_MOUSE_LEFT:
            return SW_ZR;

        case KBM_MOUSE_RIGHT:
            return SW_ZL;

        case KBM_MOUSE_MIDDLE:
            return SW_RS;

        case HID_SPACE:
            return SW_B;

        case HID_F:
            return SW_A;

        case HID_R:
            return SW_X;

        case HID_C:
            return SW_Y;

        case HID_Q:
            return SW_L;

        case HID_E:
            return SW_R;

        case HID_LSHIFT:
            return SW_LS;

        case HID_ENTER:
            return SW_PLUS;

        case HID_TAB:
            return SW_MINUS;

        case HID_UP:
            return SW_DUP;

        case HID_DOWN:
            return SW_DDOWN;

        case HID_LEFT:
            return SW_DLEFT;

        case HID_RIGHT:
            return SW_DRIGHT;

        default:
            return 0;
    }
}

static NSString *KBMKeyName(int key) {

    if (key == 0) {
        return @"Tuş Seç";
    }

    if (key == KBM_MOUSE_LEFT) {
        return @"Sol Tık";
    }

    if (key == KBM_MOUSE_RIGHT) {
        return @"Sağ Tık";
    }

    if (key == KBM_MOUSE_MIDDLE) {
        return @"Orta Tık";
    }

    if (key >= 4 && key <= 29) {
        return [NSString stringWithFormat:@"%c", 'A' + key - 4];
    }

    if (key >= 30 && key <= 38) {
        return [NSString stringWithFormat:@"%d", key - 29];
    }

    NSDictionary *names = @{
        @39: @"0",
        @(HID_ENTER): @"Enter",
        @(HID_TAB): @"Tab",
        @(HID_SPACE): @"Space",
        @(HID_LSHIFT): @"Shift",
        @(HID_F8): @"F8",
        @(HID_UP): @"Up",
        @(HID_DOWN): @"Down",
        @(HID_LEFT): @"Left",
        @(HID_RIGHT): @"Right"
    };

    return names[@(key)] ?: [NSString stringWithFormat:@"#%d", key];
}

#pragma mark - Engine Discovery

static void KBMFindEngine(void) {

    if (gPadFunction) {
        return;
    }

    void *symbol = dlsym(RTLD_DEFAULT, "dm_pad_set");

    if (symbol) {
        gPadFunction = (KBMPadSetFn)symbol;

        NSLog(@"[KBM] dm_pad_set found globally");

        return;
    }

    uint32_t imageCount = _dyld_image_count();

    for (uint32_t i = 0; i < imageCount; i++) {

        const char *imageName = _dyld_get_image_name(i);

        if (!imageName) {
            continue;
        }

        if (strncmp(imageName, "/System/", 8) == 0 ||
            strncmp(imageName, "/usr/", 5) == 0) {
            continue;
        }

        void *handle = dlopen(
            imageName,
            RTLD_LAZY | RTLD_NOLOAD
        );

        if (!handle) {
            continue;
        }

        void *found = dlsym(handle, "dm_pad_set");

        dlclose(handle);

        if (found) {

            gPadFunction = (KBMPadSetFn)found;

            NSLog(@"[KBM] dm_pad_set found: %s", imageName);

            return;
        }
    }
}

static void KBMFindEngineIfNeeded(void) {

    if (gPadFunction) {
        return;
    }

    CFTimeInterval now = CACurrentMediaTime();

    if (now < gNextScan) {
        return;
    }

    gNextScan = now + 0.5;

    KBMFindEngine();
}

#pragma mark - Settings

static NSMutableDictionary *KBMMakeBinding(
    NSString *type,
    int key,
    double x,
    double y
) {

    return [@{
        @"type": type,
        @"key": @(key),
        @"x": @(x),
        @"y": @(y)
    } mutableCopy];
}

static void KBMSaveSettings(void) {

    NSUserDefaults *defaults =
        NSUserDefaults.standardUserDefaults;

    if (gBindings) {
        [defaults setObject:gBindings forKey:@"KBMBinds"];
    }

    [defaults setDouble:gSensitivity forKey:@"KBMSens"];

    [defaults synchronize];
}

static void KBMLoadSettings(void) {

    NSUserDefaults *defaults =
        NSUserDefaults.standardUserDefaults;

    NSArray *saved =
        [defaults arrayForKey:@"KBMBinds"];

    gBindings = [NSMutableArray array];

    for (id object in saved) {

        if (![object isKindOfClass:[NSDictionary class]]) {
            continue;
        }

        NSMutableDictionary *binding = [object mutableCopy];

        if (!binding[@"x"]) {
            binding[@"x"] = @0.5;
        }

        if (!binding[@"y"]) {
            binding[@"y"] = @0.5;
        }

        [gBindings addObject:binding];
    }

    if (gBindings.count == 0) {

        [gBindings addObjectsFromArray:@[

            KBMMakeBinding(@"joy", 0, 0.18, 0.70),

            KBMMakeBinding(@"look", 0, 0.72, 0.45),

            KBMMakeBinding(@"key", KBM_MOUSE_LEFT, 0.88, 0.62),

            KBMMakeBinding(@"key", KBM_MOUSE_RIGHT, 0.88, 0.42),

            KBMMakeBinding(@"key", HID_SPACE, 0.92, 0.82),

            KBMMakeBinding(@"key", HID_F, 0.78, 0.88),

            KBMMakeBinding(@"key", HID_R, 0.85, 0.88)
        ]];
    }

    double sensitivity =
        [defaults doubleForKey:@"KBMSens"];

    if (sensitivity > 0.1) {

        gSensitivity = MIN(
            6.0,
            MAX(0.3, sensitivity)
        );
    }
}

#pragma mark - Pad Sending

static void KBMSend(
    uint64_t buttons,
    int32_t lx,
    int32_t ly,
    int32_t rx,
    int32_t ry
) {

    if (!gPadFunction) {
        return;
    }

    gPadFunction(buttons, lx, ly, rx, ry);
}

static int32_t KBMAxis(float value) {

    if (!isfinite(value)) {
        return 0;
    }

    return (int32_t)fmaxf(
        -32767.0f,
        fminf(32767.0f, value)
    );
}

#pragma mark - Clear Input

static void KBMClearInput(void) {

    memset(gHeld, 0, sizeof(gHeld));

    gMouseDeltaX = 0.0f;
    gMouseDeltaY = 0.0f;

    gRightX = 0.0f;
    gRightY = 0.0f;

    if (gPadFunction) {
        KBMSend(0, 0, 0, 0, 0);
    }

    gSent = NO;
}

#pragma mark - Input Handler

static void KBMHandleKey(int keyCode, BOOL pressed) {

    if (keyCode < 0 || keyCode >= 256) {
        return;
    }

    // F8 toggle: only once per press.

    if (keyCode == HID_F8) {

        if (pressed && !gF8Held) {

            gLocked = !gLocked;

            if (gLocked) {
                KBMClearInput();
            }

            KBMShowStatus(
                gLocked ? @"KBM Kilitli" : @"KBM Aktif"
            );
        }

        gF8Held = pressed;

        return;
    }

    if (gLocked) {
        return;
    }

    gHeld[keyCode] = pressed;
}

#pragma mark - Keyboard Attachment

static void KBMAttachKeyboard(GCKeyboard *keyboard) {

    if (!keyboard || !keyboard.keyboardInput) {

        NSLog(@"[KBM] Keyboard unavailable");

        return;
    }

    gKeyboard = keyboard;

    gKeyboardInput = keyboard.keyboardInput;

    gKeyboardInput.keyChangedHandler =

    ^(GCKeyboardInput *keyboardInput,
      GCControllerButtonInput *key,
      GCKeyCode keyCode,
      BOOL pressed) {

        int code = (int)keyCode;

        KBMOnMain(^{

            KBMHandleKey(code, pressed);

        });
    };

    NSLog(@"[KBM] Keyboard handler attached");

    KBMShowStatus(@"Klavye Algılandı");
}

#pragma mark - Keyboard Polling

static void KBMPollKeyboard(void) {

    if (@available(iOS 14.0, *)) {

        GCKeyboard *keyboard =
            GCKeyboard.coalescedKeyboard;

        if (!keyboard || !keyboard.keyboardInput) {

            if (gKeyboard != nil) {

                gKeyboard = nil;
                gKeyboardInput = nil;

                KBMClearInput();
            }

            return;
        }

        if (keyboard != gKeyboard || !gKeyboardInput) {

            KBMAttachKeyboard(keyboard);
        }

        GCKeyboardInput *input = gKeyboardInput;

        if (!input) {
            return;
        }

        const int keys[] = {

            HID_W,
            HID_A,
            HID_S,
            HID_D,

            HID_SPACE,
            HID_F,
            HID_R,
            HID_C,

            HID_Q,
            HID_E,
            HID_LSHIFT,

            HID_ENTER,
            HID_TAB,

            HID_UP,
            HID_DOWN,
            HID_LEFT,
            HID_RIGHT,

            HID_F8
        };

        NSUInteger count =
            sizeof(keys) / sizeof(keys[0]);

        for (NSUInteger i = 0; i < count; i++) {

            int code = keys[i];

            GCControllerButtonInput *button =
                [input buttonForKeyCode:(GCKeyCode)code];

            BOOL pressed =
                button ? button.isPressed : NO;

            if (code == HID_F8) {

                if (pressed != gF8Held) {
                    KBMHandleKey(code, pressed);
                }

            } else {

                if (pressed != gHeld[code]) {
                    KBMHandleKey(code, pressed);
                }
            }
        }
    }
}

#pragma mark - Mouse Attachment

static void KBMAttachMouse(GCMouse *mouse) {

    if (!mouse || !mouse.mouseInput) {
        return;
    }

    GCMouseInput *input = mouse.mouseInput;

    input.mouseMovedHandler =

    ^(GCMouseInput *mouseInput,
      float deltaX,
      float deltaY) {

        KBMOnMain(^{

            if (gLocked) {
                return;
            }

            gMouseDeltaX += deltaX;
            gMouseDeltaY += deltaY;

        });
    };

    input.leftButton.valueChangedHandler =

    ^(GCControllerButtonInput *button,
      float value,
      BOOL pressed) {

        KBMOnMain(^{

            KBMHandleKey(
                KBM_MOUSE_LEFT,
                pressed
            );

        });
    };

    if (input.rightButton) {

        input.rightButton.valueChangedHandler =

        ^(GCControllerButtonInput *button,
          float value,
          BOOL pressed) {

            KBMOnMain(^{

                KBMHandleKey(
                    KBM_MOUSE_RIGHT,
                    pressed
                );

            });
        };
    }

    if (input.middleButton) {

        input.middleButton.valueChangedHandler =

        ^(GCControllerButtonInput *button,
          float value,
          BOOL pressed) {

            KBMOnMain(^{

                KBMHandleKey(
                    KBM_MOUSE_MIDDLE,
                    pressed
                );

            });
        };
    }

    NSLog(@"[KBM] Mouse attached");
}

#pragma mark - Device Observers

static void KBMAttachDevices(void) {

    if (@available(iOS 14.0, *)) {

        NSNotificationCenter *center =
            NSNotificationCenter.defaultCenter;

        if (!gObserversInstalled) {

            gObserversInstalled = YES;

            gKeyboardConnectObserver =
            [center addObserverForName:GCKeyboardDidConnectNotification
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification *note) {

                GCKeyboard *keyboard =
                    GCKeyboard.coalescedKeyboard;

                if (keyboard) {

                    KBMAttachKeyboard(keyboard);

                    KBMShowStatus(@"Klavye Bağlandı");
                }
            }];

            gKeyboardDisconnectObserver =
            [center addObserverForName:GCKeyboardDidDisconnectNotification
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification *note) {

                gKeyboard = nil;
                gKeyboardInput = nil;

                KBMClearInput();

                KBMShowStatus(@"Klavye Ayrıldı");
            }];

            gMouseConnectObserver =
            [center addObserverForName:GCMouseDidConnectNotification
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification *note) {

                if ([note.object isKindOfClass:[GCMouse class]]) {

                    KBMAttachMouse((GCMouse *)note.object);

                    KBMShowStatus(@"Fare Bağlandı");
                }
            }];

            gMouseDisconnectObserver =
            [center addObserverForName:GCMouseDidDisconnectNotification
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification *note) {

                gHeld[KBM_MOUSE_LEFT] = NO;
                gHeld[KBM_MOUSE_RIGHT] = NO;
                gHeld[KBM_MOUSE_MIDDLE] = NO;

                gMouseDeltaX = 0.0f;
                gMouseDeltaY = 0.0f;

                gRightX = 0.0f;
                gRightY = 0.0f;

                KBMShowStatus(@"Fare Ayrıldı");
            }];
        }

        // Attach an already connected keyboard.

        GCKeyboard *keyboard =
            GCKeyboard.coalescedKeyboard;

        if (keyboard) {
            KBMAttachKeyboard(keyboard);
        }

        // Attach already connected mice.

        for (GCMouse *mouse in GCMouse.mice) {
            KBMAttachMouse(mouse);
        }
    }
}

#pragma mark - Core Input Logic

static void KBMPushPad(void) {

    if (!gPadFunction) {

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

        if (gHeld[i]) {
            buttons |= KBMButtonForKey(i);
        }
    }

    // WASD: Left stick.

    float stickX = 0.0f;
    float stickY = 0.0f;

    if (gHeld[HID_W]) {
        stickY += 1.0f;
    }

    if (gHeld[HID_S]) {
        stickY -= 1.0f;
    }

    if (gHeld[HID_A]) {
        stickX -= 1.0f;
    }

    if (gHeld[HID_D]) {
        stickX += 1.0f;
    }

    // Normalize diagonal movement.

    float length = sqrtf(
        stickX * stickX +
        stickY * stickY
    );

    if (length > 1.0f) {

        stickX /= length;
        stickY /= length;
    }

    int32_t lx =
        KBMAxis(stickX * 32767.0f);

    int32_t ly =
        KBMAxis(stickY * 32767.0f);

    // Mouse: Right stick.
    // Lower multiplier = smoother sensitivity.

    gRightX +=
        gMouseDeltaX *
        (float)gSensitivity *
        0.20f;

    gRightY +=
        gMouseDeltaY *
        (float)gSensitivity *
        0.20f;

    gMouseDeltaX = 0.0f;
    gMouseDeltaY = 0.0f;

    // Limit accumulated movement.

    gRightX = fmaxf(
        -24.0f,
        fminf(24.0f, gRightX)
    );

    gRightY = fmaxf(
        -24.0f,
        fminf(24.0f, gRightY)
    );

    // Smooth decay.

    gRightX *= 0.72f;
    gRightY *= 0.72f;

    if (fabsf(gRightX) < 0.02f) {
        gRightX = 0.0f;
    }

    if (fabsf(gRightY) < 0.02f) {
        gRightY = 0.0f;
    }

    int32_t rx =
        KBMAxis(gRightX * 1200.0f);

    int32_t ry =
        KBMAxis(gRightY * 1200.0f);

    BOOL active = (
        buttons != 0 ||
        lx != 0 ||
        ly != 0 ||
        rx != 0 ||
        ry != 0
    );

    if (!active && !gSent) {
        return;
    }

    KBMSend(
        buttons,
        lx,
        ly,
        rx,
        ry
    );

    gSent = active;
}

#pragma mark - Overlay View

@interface KBMOverlayView : UIView
- (void)rebuild;
@end

@implementation KBMOverlayView

- (instancetype)initWithFrame:(CGRect)frame {

    self = [super initWithFrame:frame];

    if (self) {

        self.backgroundColor = UIColor.clearColor;

        self.userInteractionEnabled = NO;

        self.autoresizingMask =
            UIViewAutoresizingFlexibleWidth |
            UIViewAutoresizingFlexibleHeight;
    }

    return self;
}

- (void)rebuild {

    for (UIView *view in self.subviews) {
        [view removeFromSuperview];
    }

    for (NSDictionary *binding in gBindings) {

        NSString *type = binding[@"type"];

        CGFloat x =
            [binding[@"x"] doubleValue] *
            self.bounds.size.width;

        CGFloat y =
            [binding[@"y"] doubleValue] *
            self.bounds.size.height;

        UILabel *label = [[UILabel alloc]
            initWithFrame:CGRectMake(0, 0, 72, 26)];

        label.center = CGPointMake(x, y);

        label.textAlignment =
            NSTextAlignmentCenter;

        label.font =
            [UIFont boldSystemFontOfSize:11];

        label.textColor = UIColor.whiteColor;

        label.backgroundColor =
            [UIColor.blackColor colorWithAlphaComponent:0.55];

        label.layer.cornerRadius = 6;

        label.clipsToBounds = YES;

        if ([type isEqualToString:@"joy"]) {

            label.text = @"JOY";

        } else if ([type isEqualToString:@"look"]) {

            label.text = @"LOOK";

        } else {

            label.text = KBMKeyName(
                [binding[@"key"] intValue]
            );
        }

        [self addSubview:label];
    }
}

@end

#pragma mark - Overlay Management

static void KBMDestroyOverlay(void) {

    if (gOverlayWindow) {

        gOverlayWindow.hidden = YES;

        gOverlayWindow.rootViewController = nil;
    }

    gOverlayWindow = nil;

    gOverlayView = nil;

    gStatusLabel = nil;
}

static void KBMCreateOverlay(void) {

    if (gOverlayWindow) {
        return;
    }

    UIWindow *gameWindow = KBMGameWindow();

    if (!gameWindow || !gameWindow.windowScene) {
        return;
    }

    gOverlayWindow = [[KBMWindow alloc]
        initWithWindowScene:gameWindow.windowScene];

    gOverlayWindow.frame = gameWindow.bounds;

    gOverlayWindow.windowLevel =
        UIWindowLevelStatusBar + 1;

    gOverlayWindow.backgroundColor =
        UIColor.clearColor;

    gOverlayWindow.userInteractionEnabled = NO;

    UIViewController *root =
        [KBMOverlayController new];

    root.view.backgroundColor =
        UIColor.clearColor;

    root.view.userInteractionEnabled = NO;

    gOverlayWindow.rootViewController = root;

    gOverlayView = [[KBMOverlayView alloc]
        initWithFrame:root.view.bounds];

    [root.view addSubview:gOverlayView];

    [gOverlayView rebuild];

    gStatusLabel = [[UILabel alloc]
        initWithFrame:CGRectMake(20, 48, 260, 28)];

    gStatusLabel.font =
        [UIFont boldSystemFontOfSize:13];

    gStatusLabel.textColor =
        [UIColor colorWithRed:0.3
                        green:1.0
                         blue:0.4
                        alpha:1.0];

    gStatusLabel.backgroundColor =
        [UIColor.blackColor colorWithAlphaComponent:0.65];

    gStatusLabel.textAlignment =
        NSTextAlignmentCenter;

    gStatusLabel.layer.cornerRadius = 6;

    gStatusLabel.clipsToBounds = YES;

    gStatusLabel.alpha = 0.0;

    [gOverlayWindow addSubview:gStatusLabel];

    gOverlayWindow.hidden = NO;

    if (@available(iOS 14.0, *)) {
        [root setNeedsUpdateOfPrefersPointerLocked];
    }
}

static void KBMSyncOverlayFrame(void) {

    UIWindow *gameWindow = KBMGameWindow();

    if (!gameWindow) {
        return;
    }

    if (!gOverlayWindow) {

        KBMCreateOverlay();

        return;
    }

    if (gameWindow.windowScene &&
        gOverlayWindow.windowScene != gameWindow.windowScene) {

        KBMDestroyOverlay();

        KBMCreateOverlay();

        return;
    }

    if (!CGRectEqualToRect(
        gOverlayWindow.frame,
        gameWindow.bounds
    )) {

        gOverlayWindow.frame = gameWindow.bounds;

        if (gOverlayView) {
            [gOverlayView rebuild];
        }
    }
}

#pragma mark - Status

static void KBMShowStatus(NSString *text) {

    if (!gStatusLabel) {
        return;
    }

    gStatusLabel.text = text;

    gStatusLabel.alpha = 1.0;

    [UIView animateWithDuration:0.25
                          delay:1.6
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{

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

    // Read keyboard state every frame.

    KBMPollKeyboard();

    // Overlay.

    if (!gOverlayWindow) {

        KBMCreateOverlay();

    } else {

        KBMSyncOverlayFrame();
    }

    // Engine status.

    if (gPadFunction && !gAnnounced) {

        gAnnounced = YES;

        KBMShowStatus(@"KBM Hazır");

        NSLog(@"[KBM] Engine ready");
    }

    // Send controller state.

    KBMPushPad();
}

@end

static KBMRunner *gRunner = nil;

#pragma mark - Initialization

__attribute__((constructor))
static void KBMInit(void) {

    dispatch_async(dispatch_get_main_queue(), ^{

        memset(gHeld, 0, sizeof(gHeld));

        gLocked = NO;

        gF8Held = NO;

        gSent = NO;

        gMouseDeltaX = 0.0f;
        gMouseDeltaY = 0.0f;

        gRightX = 0.0f;
        gRightY = 0.0f;

        gKeyboard = nil;
        gKeyboardInput = nil;

        KBMLoadSettings();

        KBMAttachDevices();

        gRunner = [KBMRunner new];

        gDisplayLink = [
            CADisplayLink
            displayLinkWithTarget:gRunner
            selector:@selector(tick)
        ];

        if (@available(iOS 15.0, *)) {

            gDisplayLink.preferredFrameRateRange =
                CAFrameRateRangeMake(60, 120, 120);

        } else {

            gDisplayLink.preferredFramesPerSecond = 120;
        }

        [gDisplayLink addToRunLoop:
            NSRunLoop.mainRunLoop
            forMode:NSRunLoopCommonModes];

        NSLog(@"[KBM] Initialized");
    });
}
