// KBM Switch: iBuilder ile donusturulmus tek oyunculu oyunlar icin klavye + fare (LiveContainer tweak)
// Sahte dokunus ya da sanal kol yok: motorun kendi kol fonksiyonu dm_pad_set cagrilir.
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>

typedef void (*PadSetFn)(uint64_t buttons, int32_t lx, int32_t ly, int32_t rx, int32_t ry);

// motorun tus bitleri (dm_input.h)
enum { SW_A = 1 << 0, SW_B = 1 << 1, SW_X = 1 << 2, SW_Y = 1 << 3, SW_LS = 1 << 4, SW_RS = 1 << 5, SW_L = 1 << 6, SW_R = 1 << 7,
       SW_ZL = 1 << 8, SW_ZR = 1 << 9, SW_PLUS = 1 << 10, SW_MINUS = 1 << 11, SW_DLEFT = 1 << 12, SW_DUP = 1 << 13,
       SW_DRIGHT = 1 << 14, SW_DDOWN = 1 << 15 };

enum { M_LEFT = 250, M_RIGHT = 251, M_MIDDLE = 252 };

// tus (HID kodu) -> Switch tusu. Degistirmek istersen sadece bu tabloyu degistir.
static const struct { int key; uint64_t btn; } MAP[] = {
    {M_LEFT, SW_ZR}, {M_RIGHT, SW_ZL}, {M_MIDDLE, SW_RS},
    {44, SW_B},        // Space
    {9, SW_A},         // F
    {21, SW_X},        // R
    {6, SW_Y},         // C
    {20, SW_L},        // Q
    {8, SW_R},         // E
    {225, SW_LS},      // sol Shift
    {25, SW_RS},       // V
    {40, SW_PLUS},     // Enter
    {43, SW_MINUS},    // Tab
    {82, SW_DUP}, {81, SW_DDOWN}, {80, SW_DLEFT}, {79, SW_DRIGHT},  // oklar
};

static PadSetFn pads[4];
static int padCount;
static uint64_t (*samples[4])(void);   // oyunun girisi kac kez okudugu
static uint64_t lastSamples[4];
static int lastKey;
static uint64_t sentButtons;
static int32_t sentAxes[4];
static BOOL held[256], tapped[256];  // tapped: bir kareden kisa basislar kaybolmasin
static BOOL locked;
static float moveX, moveY, prevX, prevY, stickX, stickY;
static double sens = 1.0;
static CFTimeInterval lastMove;
static UILabel *label;
static GCKeyboardValueChangedHandler keyHandler;

static UIWindow *keyWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) return w;
    }
    return nil;
}

// Motor oyun baslayinca yuklenir: yuklu kutuphanelerde dm_pad_set ara
static void findEngine(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strncmp(name, "/System/", 8) || !strncmp(name, "/usr/", 5)) continue;
        void *h = dlopen(name, RTLD_NOLOAD | RTLD_LAZY);
        if (!h) continue;
        PadSetFn f = (PadSetFn)dlsym(h, "dm_pad_set");
        void *count = dlsym(h, "dm_input_samples");
        dlclose(h);
        BOOL known = NO;
        for (int j = 0; j < padCount; j++) known |= pads[j] == f;
        if (f && !known && padCount < 4) { samples[padCount] = (uint64_t (*)(void))count; pads[padCount++] = f; }
    }
}

static void setKey(int key, BOOL down) {
    if (key < 0 || key > 255) return;
    held[key] = down;
    if (down) lastKey = key;
    if (down) tapped[key] = YES;
}

static void setLocked(BOOL on) {
    locked = on;
    moveX = moveY = prevX = prevY = stickX = stickY = 0;
}

static void releaseAll(void) {
    memset(held, 0, sizeof held);
    memset(tapped, 0, sizeof tapped);
    setLocked(NO);
}

static void attach(void) {
    GCKeyboard *kb = GCKeyboard.coalescedKeyboard;
    if (kb && kb.keyboardInput.keyChangedHandler != keyHandler) {  // oyun geri alirsa tekrar al
        kb.handlerQueue = dispatch_get_main_queue();
        kb.keyboardInput.keyChangedHandler = keyHandler;
    }
    for (GCMouse *m in GCMouse.mice) {
        m.handlerQueue = dispatch_get_main_queue();
        m.mouseInput.mouseMovedHandler = ^(GCMouseInput *i, float dx, float dy) {
            if (locked) { moveX += dx; moveY += dy; }
        };
        m.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d) { if (locked || !d) setKey(M_LEFT, d); };
        m.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d) { if (locked || !d) setKey(M_RIGHT, d); };
        m.mouseInput.middleButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d) { if (locked || !d) setKey(M_MIDDLE, d); };
    }
}

static BOOL active(int key) { return held[key] || tapped[key]; }

// fare hizi -> sag analog. 0.18 = oyunun olu bolgesini atla
static void updateStick(void) {
    CFTimeInterval now = CACurrentMediaTime();
    if (moveX || moveY) {
        float x = (moveX + prevX) / 2, y = (moveY + prevY) / 2, speed = hypotf(x, y);
        if (speed > 0) {
            float mag = MIN(1.0, 0.18 + speed * 0.04 * sens);
            stickX = x / speed * mag;
            stickY = y / speed * mag;
        }
        lastMove = now;
    } else if (now - lastMove > .05) {
        stickX = stickY = 0;
    }
    prevX = moveX; prevY = moveY;
    moveX = moveY = 0;
}

static void pushPad(void) {
    uint64_t buttons = 0;
    for (size_t i = 0; i < sizeof MAP / sizeof *MAP; i++) if (active(MAP[i].key)) buttons |= MAP[i].btn;
    float x = (float)active(7) - (float)active(4);    // D - A
    float y = (float)active(26) - (float)active(22);  // W - S
    if (x && y) { x *= .7071f; y *= .7071f; }
    updateStick();
    int32_t lx = x * 32767, ly = y * 32767, rx = stickX * 32767, ry = stickY * 32767;
    static uint64_t oldButtons;
    static int32_t old[4];
    BOOL changed = buttons != oldButtons || lx != old[0] || ly != old[1] || rx != old[2] || ry != old[3];
    if (padCount && (changed || buttons || lx || ly || rx || ry)) {
        for (int i = 0; i < padCount; i++) pads[i](buttons, lx, ly, rx, ry);
        oldButtons = buttons; old[0] = lx; old[1] = ly; old[2] = rx; old[3] = ry;
    }
    sentButtons = buttons; sentAxes[0] = lx; sentAxes[1] = ly; sentAxes[2] = rx; sentAxes[3] = ry;
    memset(tapped, 0, sizeof tapped);
}

// ekrandaki durum yazisi: neyin eksik oldugu buradan okunur
static void showStatus(void) {
    UIWindow *w = keyWindow(); if (!w) return;
    if (!label) {
        label = [UILabel new];
        label.font = [UIFont boldSystemFontOfSize:11];
        label.textColor = UIColor.whiteColor;
        label.backgroundColor = [UIColor colorWithWhite:0 alpha:.6];
        label.textAlignment = NSTextAlignmentCenter;
        label.userInteractionEnabled = NO;
    }
    if (label.superview != w) [w addSubview:label];
    [w bringSubviewToFront:label];
    label.numberOfLines = 2;
    label.frame = CGRectMake(w.bounds.size.width / 2 - 200, 4, 400, 32);
    int reading = 0;  // oyunun gercekten okudugu kopya sayisi
    for (int i = 0; i < padCount; i++) if (samples[i]) {
        uint64_t n = samples[i]();
        if (lastSamples[i] && n != lastSamples[i]) reading++;
        lastSamples[i] = n;
    }
    label.text = [NSString stringWithFormat:@"KBM2 motor %d okunan %d | klavye %@ fare %@ | %@ %.1f\ntus %d | btn %llu L %d,%d R %d,%d",
        padCount, reading,
        GCKeyboard.coalescedKeyboard ? @"var" : @"YOK", GCMouse.mice.count ? @"var" : @"YOK",
        locked ? @"KILITLI" : @"Alt: fare", sens,
        lastKey, sentButtons, sentAxes[0], sentAxes[1], sentAxes[2], sentAxes[3]];
    label.alpha = locked ? .35 : .85;
}

@interface KBMLoop : NSObject @end
@implementation KBMLoop
+ (void)tick {
    static int frame;
    if (frame++ % 30 == 0) {
        if (frame % 120 == 1) findEngine();  // sonradan yuklenen kopyayi da bul
        attach();
        showStatus();
    }
    pushPad();
}
@end

static void (*origSend)(id, SEL, UIEvent *);
static void newSend(id self, SEL cmd, UIEvent *e) {
    if (locked && e.type == UIEventTypeTouches) return;  // kilitliyken AssistiveTouch tiklamasi oyuna gitmesin
    origSend(self, cmd, e);
}

__attribute__((constructor)) static void start(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        double saved = [NSUserDefaults.standardUserDefaults doubleForKey:@"KBMSens"];
        if (saved > 0) sens = saved;

        keyHandler = ^(GCKeyboardInput *k, GCControllerButtonInput *b, GCKeyCode code, BOOL down) {
            int key = (int)code;
            if (down && (key == 226 || key == 230)) {           // Alt: fareyi kilitle / birak
                setLocked(!locked);
            } else if (down && (key == 45 || key == 46)) {      // - ve =: hassasiyet
                sens = MIN(5.0, MAX(0.2, sens + (key == 46 ? .2 : -.2)));
                [NSUserDefaults.standardUserDefaults setDouble:sens forKey:@"KBMSens"];
            } else {
                setKey(key, down);
                return;
            }
            showStatus();
        };

        Method m = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
        origSend = (void *)method_setImplementation(m, (IMP)newSend);

        for (NSString *n in @[UIApplicationWillResignActiveNotification, GCMouseDidDisconnectNotification,
                              GCKeyboardDidDisconnectNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *x) { releaseAll(); }];

        CADisplayLink *link = [CADisplayLink displayLinkWithTarget:KBMLoop.class selector:@selector(tick)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });
}
