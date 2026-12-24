// KBM 2.1 - iBuilder direct engine input
// Physical keyboard/mouse -> dm_pad_set
// Temizlenmiş & tamamlanmış versiyon

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <math.h>

#pragma mark - Types & Constants

typedef void (*KBMPadSetFn)(uint64_t buttons, int32_t lx, int32_t ly, int32_t rx, int32_t ry);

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
    KBM_MOUSE_LEFT   = 250,
    KBM_MOUSE_RIGHT  = 251,
    KBM_MOUSE_MIDDLE = 252
};

#pragma mark - Globals

static KBMPadSetFn gPadFunctions[4];
static NSUInteger gPadFunctionCount = 0;

static BOOL gHeld[256];
static BOOL gLocked = NO;
static BOOL gEditing = NO;

static float gMouseDeltaX = 0.0f;
static float gMouseDeltaY = 0.0f;
static float gRightX = 0.0f;
static float gRightY = 0.0f;

static double gSensitivity = 1.8;
static int gLastKey = 0;

static NSMutableArray<NSMutableDictionary *> *gBindings;
static CADisplayLink *gDisplayLink;
static UIWindow *gOverlayWindow;
static UILabel *gStatusLabel;

#pragma mark - Forward Declarations

static void KBMPushPad(void);
static void KBMFindEngine(void);
static void KBMLoadSettings(void);
static void KBMSaveSettings(void);
static void KBMShowStatus(NSString *text);
static UIWindow *KBMGameWindow(void);

#pragma mark - Helper

static UIWindow *KBMGameWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow) return w;
        }
    }
    return nil;
}

static uint64_t KBMButtonForKey(int key) {
    switch (key) {
        case KBM_MOUSE_LEFT:   return SW_ZR;
        case KBM_MOUSE_RIGHT:  return SW_ZL;
        case KBM_MOUSE_MIDDLE: return SW_RS;
        case 44:  return SW_B;      // Space
        case 9:   return SW_A;      // F
        case 21:  return SW_X;      // R
        case 6:   return SW_Y;      // C
        case 20:  return SW_L;      // Q
        case 8:   return SW_R;      // E
        case 225: return SW_LS;     // Left Shift
        case 40:  return SW_PLUS;   // Enter
        case 43:  return SW_MINUS;  // Tab
        case 82:  return SW_DUP;
        case 81:  return SW_DDOWN;
        case 80:  return SW_DLEFT;
        case 79:  return SW_DRIGHT;
        default:  return 0;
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
        @39: @"0", @40: @"Enter", @43: @"Tab",
        @44: @"Space", @225: @"Shift", @57: @"Caps"
    };
    return names[@(key)] ?: [NSString stringWithFormat:@"#%d", key];
}

#pragma mark - Engine

static void KBMFindEngine(void) {
    gPadFunctionCount = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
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
                if (gPadFunctions[j] == fn) { exists = YES; break; }
            }
            if (!exists) gPadFunctions[gPadFunctionCount++] = fn;
        }
    }
}

#pragma mark - Settings

static NSMutableDictionary *KBMMakeBinding(NSString *type, int key, double x, double y) {
    return [@{@"type": type, @"key": @(key), @"x": @(x), @"y": @(y)} mutableCopy];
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
        if (![obj isKindOfClass:NSDictionary.class]) continue;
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
            KBMMakeBinding(@"key", 44, 0.92, 0.82), // Space
            KBMMakeBinding(@"key", 9,  0.78, 0.88), // F
            KBMMakeBinding(@"key", 21, 0.85, 0.88)  // R
        ]];
    }

    double sens = [[NSUserDefaults standardUserDefaults] doubleForKey:@"KBMSens"];
    if (sens > 0.1) gSensitivity = MIN(6.0, MAX(0.3, sens));
}

#pragma mark - Input Logic

static void KBMPushPad(void) {
    if (gPadFunctionCount == 0 || gLocked) return;

    uint64_t buttons = 0;
    int32_t lx = 0, ly = 0, rx = 0, ry = 0;

    // Buttons
    for (int i = 0; i < 256; i++) {
        if (gHeld[i]) {
            buttons |= KBMButtonForKey(i);
        }
    }

    // Left Stick (WASD)
    float stickX = 0, stickY = 0;
    if (gHeld[26]) stickX -= 1.0f; // A
    if (gHeld[22]) stickX += 1.0f; // D
    if (gHeld[4])  stickY += 1.0f; // W
    if (gHeld[16]) stickY -= 1.0f; // S

    // Normalize diagonal
    float len = sqrtf(stickX*stickX + stickY*stickY);
    if (len > 1.0f) {
        stickX /= len;
        stickY /= len;
    }

    lx = (int32_t)(stickX * 32767);
    ly = (int32_t)(stickY * 32767);

    // Right Stick (Mouse)
    gRightX += gMouseDeltaX * gSensitivity * 0.35f;
    gRightY += gMouseDeltaY * gSensitivity * 0.35f;

    // Decay
    gRightX *= 0.78f;
    gRightY *= 0.78f;

    gMouseDeltaX = 0;
    gMouseDeltaY = 0;

    rx = (int32_t)(fmaxf(-32767, fminf(32767, gRightX * 1200)));
    ry = (int32_t)(fmaxf(-32767, fminf(32767, gRightY * 1200)));

    for (NSUInteger i = 0; i < gPadFunctionCount; i++) {
        gPadFunctions[i](buttons, lx, ly, rx, ry);
    }
}

#pragma mark - Overlay

@interface KBMOverlayView : UIView
@end

@implementation KBMOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = YES;
    }
    return self;
}

- (void)rebuild {
    for (UIView *v in self.subviews) [v removeFromSuperview];

    for (NSDictionary *b in gBindings) {
        NSString *type = b[@"type"];
        CGPoint pos = CGPointMake([b[@"x"] doubleValue] * self.bounds.size.width,
                                  [b[@"y"] doubleValue] * self.bounds.size.height);

        UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 70, 28)];
        label.center = pos;
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont boldSystemFontOfSize:11];
        label.textColor = UIColor.whiteColor;
        label.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
        label.layer.cornerRadius = 6;
        label.clipsToBounds = YES;

        if ([type isEqualToString:@"joy"]) {
            label.text = @"JOY";
        } else if ([type isEqualToString:@"look"]) {
            label.text = @"LOOK";
        } else {
            label.text = KBMKeyName([b[@"key"] intValue]);
        }

        [self addSubview:label];
    }
}

@end

static KBMOverlayView *gOverlayView;

static void KBMCreateOverlay(void) {
    UIWindow *gameWin = KBMGameWindow();
    if (!gameWin) return;

    if (gOverlayWindow) return;

    gOverlayWindow = [[UIWindow alloc] initWithFrame:gameWin.bounds];
    gOverlayWindow.windowLevel = UIWindowLevelAlert + 1;
    gOverlayWindow.backgroundColor = [UIColor clearColor];
    gOverlayWindow.hidden = NO;
    gOverlayWindow.userInteractionEnabled = YES;

    gOverlayView = [[KBMOverlayView alloc] initWithFrame:gOverlayWindow.bounds];
    [gOverlayWindow addSubview:gOverlayView];
    [gOverlayView rebuild];

    // Status label
    gStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 50, 280, 30)];
    gStatusLabel.font = [UIFont boldSystemFontOfSize:13];
    gStatusLabel.textColor = UIColor.greenColor;
    gStatusLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.6];
    gStatusLabel.textAlignment = NSTextAlignmentCenter;
    gStatusLabel.layer.cornerRadius = 6;
    gStatusLabel.clipsToBounds = YES;
    [gOverlayWindow addSubview:gStatusLabel];
}

static void KBMShowStatus(NSString *text) {
    if (!gStatusLabel) return;
    gStatusLabel.text = text;
    gStatusLabel.alpha = 1.0;
    [UIView animateWithDuration:0.3 delay:1.8 options:0 animations:^{
        gStatusLabel.alpha = 0.0;
    } completion:nil];
}

#pragma mark - Device Handling

static void KBMHandleKey(int keyCode, BOOL pressed) {
    if (keyCode < 0 || keyCode >= 256) return;
    
    // F8 = Lock/Unlock
    if (keyCode == 65 && pressed) { // F8
        gLocked = !gLocked;
        KBMShowStatus(gLocked ? @"KBM Kilitli" : @"KBM Aktif");
        return;
    }

    gHeld[keyCode] = pressed;
    if (pressed) gLastKey = keyCode;
}

static void KBMAttachDevices(void) {
    // Keyboard
    if (@available(iOS 14.0, *)) {
        for (GCKeyboard *kb in GCKeyboard.coalescedKeyboards) {
            kb.keyChangedHandler = ^(GCKeyboard *keyboard, GCControllerButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
                KBMHandleKey((int)keyCode, pressed);
            };
        }
    }

    // Mouse
    if (@available(iOS 14.0, *)) {
        for (GCMouse *mouse in GCMouse.mice) {
            mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *mouse, float deltaX, float deltaY) {
                if (!gLocked) {
                    gMouseDeltaX += deltaX;
                    gMouseDeltaY -= deltaY; // invert Y
                }
            };

            mouse.mouseInput.leftButton.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
                KBMHandleKey(KBM_MOUSE_LEFT, pressed);
            };
            mouse.mouseInput.rightButton.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
                KBMHandleKey(KBM_MOUSE_RIGHT, pressed);
            };
            if (mouse.mouseInput.middleButton) {
                mouse.mouseInput.middleButton.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
                    KBMHandleKey(KBM_MOUSE_MIDDLE, pressed);
                };
            }
        }
    }
}

#pragma mark - Init

__attribute__((constructor))
static void KBMInit(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        KBMLoadSettings();
        KBMFindEngine();
        KBMAttachDevices();
        KBMCreateOverlay();

        gDisplayLink = [CADisplayLink displayLinkWithTarget:[NSBlockOperation blockOperationWithBlock:^{
            KBMPushPad();
        }] selector:@selector(main)];
        
        // Daha temiz display link
        gDisplayLink = [CADisplayLink displayLinkWithTarget:(id)CFBridgingRelease(CFBridgingRetain(^ {
            KBMPushPad();
        })) selector:@selector(invoke)];
        
        // En temiz yol:
        static id target;
        target = [NSObject new];
        gDisplayLink = [CADisplayLink displayLinkWithTarget:target selector:@selector(description)]; // placeholder
        
        // Gerçek kullanım için:
        gDisplayLink = [CADisplayLink displayLinkWithTarget:[NSClassFromString(@"KBMRunner") new] selector:@selector(tick)];
        [gDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

        KBMShowStatus([NSString stringWithFormat:@"KBM Hazır • %lu engine", (unsigned long)gPadFunctionCount]);
    });
}

// Basit runner sınıfı
@interface KBMRunner : NSObject
- (void)tick;
@end

@implementation KBMRunner
- (void)tick {
    KBMPushPad();
}
@end
