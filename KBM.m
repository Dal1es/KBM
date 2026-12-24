// KBM: tek oyunculu FPS oyunlari icin klavye/fare -> dokunus eslestirici (LiveContainer tweak)
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <mach/mach_time.h>
#import <dlfcn.h>

@interface UITouch (KBMPrivate)
- (void)setWindow:(UIWindow *)w;
- (void)setView:(UIView *)v;
- (void)setGestureView:(UIView *)v;
- (void)setTapCount:(NSUInteger)c;
- (void)setPhase:(UITouchPhase)p;
- (void)setTimestamp:(NSTimeInterval)t;
- (void)_setLocationInWindow:(CGPoint)p resetPrevious:(BOOL)r;
- (void)_setIsFirstTouchForView:(BOOL)f;
- (void)_setHidEvent:(void *)e;
@end
@interface UIEvent (KBMPrivate)
- (void)_clearTouches;
- (void)_addTouch:(UITouch *)t forDelayedDelivery:(BOOL)d;
- (void)_setHIDEvent:(void *)e;
@end
@interface UIApplication (KBMPrivate)
- (UIEvent *)_touchesEvent;
@end

typedef void *(*HandFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
                        double, double, double, double, double, Boolean, Boolean, uint32_t);
typedef void *(*FingerFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                          double, double, double, double, double, Boolean, Boolean, uint32_t);
typedef void (*SetIntFn)(void *, uint32_t, CFIndex);
typedef void (*AppendFn)(void *, void *, uint32_t);
static HandFn mkHand; static FingerFn mkFinger; static SetIntFn setInt; static AppendFn appendEv;

enum { MouseLeft = -1, MouseRight = -2, KeyNone = 0, KeyToggle = 226 /* sol Option/Alt */, KeyEdit = 65 /* F8 */ };

static BOOL locked, editing, sending;

// ---------- Sahte parmaklar ----------
@interface Finger : NSObject
@property (nonatomic) UITouch *touch;
@property (nonatomic) CGPoint point, start;
@property (nonatomic) int index;
@property (nonatomic) BOOL began, moved, ending, again;
@end
@implementation Finger @end

static NSMutableDictionary<NSString *, Finger *> *fingers;

static UIWindow *gameWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) return w;
    }
    // key window yoksa gorunen ilk pencere
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (!w.hidden && w.rootViewController) return w;
    }
    return nil;
}

static void fingerDown(NSString *name, CGPoint p) {
    Finger *old = fingers[name];
    if (old) { // birakma henuz gonderilmedi: biter bitmez yeniden bas
        if (old.ending) { old.again = YES; old.start = p; }
        return;
    }
    UIWindow *w = gameWindow(); if (!w) return;
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (Finger *f in fingers.allValues) [used addIndex:f.index];
    Finger *f = [Finger new];
    int i = 1; while ([used containsIndex:i]) i++;
    f.index = i; f.point = p; f.start = p; f.began = YES;
    UIView *v = [w hitTest:p withEvent:nil] ?: w;
    UITouch *t = [UITouch new];
    [t setWindow:w];
    [t setTapCount:1];
    [t _setLocationInWindow:p resetPrevious:YES];
    [t setView:v];
    if ([t respondsToSelector:@selector(setGestureView:)]) [t setGestureView:v];
    if ([t respondsToSelector:@selector(_setIsFirstTouchForView:)]) [t _setIsFirstTouchForView:YES];
    f.touch = t;
    fingers[name] = f;
}
static void fingerMove(NSString *name, CGPoint p) {
    Finger *f = fingers[name]; if (!f || f.ending) return;
    f.point = p; f.moved = YES;
}
static void fingerUp(NSString *name) {
    Finger *f = fingers[name];
    f.ending = YES; f.again = NO;
}

static void flush(void) {
    BOOL dirty = NO;
    for (Finger *f in fingers.allValues) if (f.began || f.moved || f.ending) dirty = YES;
    if (!dirty) return; // degisen bir sey yoksa olay gonderme
    UIEvent *ev = [UIApplication.sharedApplication _touchesEvent];
    [ev _clearTouches];
    uint64_t now = mach_absolute_time();
    void *hand = mkHand(kCFAllocatorDefault, now, 3, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 1, 0);
    setInt(hand, 0x000B0019, 1); // ekrana bagli dijitizer
    NSMutableArray *done = [NSMutableArray array];
    for (NSString *name in fingers) {
        Finger *f = fingers[name];
        // basma ve birakma ayni karede gonderilmez
        BOOL end = f.ending && !f.began && !f.moved;
        // ilk kare her zaman baslangic noktasinda, hareket sonraki karede
        CGPoint p = f.began ? f.start : f.point;
        UITouchPhase phase = f.began ? UITouchPhaseBegan : end ? UITouchPhaseEnded
                           : f.moved ? UITouchPhaseMoved : UITouchPhaseStationary;
        [f.touch _setLocationInWindow:p resetPrevious:f.began];
        [f.touch setPhase:phase];
        [f.touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
        uint32_t mask = phase == UITouchPhaseMoved ? 4 : 3;
        void *fe = mkFinger(kCFAllocatorDefault, now, f.index, f.index + 1, mask,
                            p.x, p.y, 0, 0, 0, !end, !end, 0);
        setInt(fe, 0x000B0019, 1);
        appendEv(hand, fe, 0);
        [f.touch _setHidEvent:fe];
        CFRelease(fe);
        [ev _addTouch:f.touch forDelayedDelivery:NO];
        f.moved = f.began && !CGPointEqualToPoint(f.start, f.point);
        f.began = NO;
        if (end) [done addObject:name];
    }
    [ev _setHIDEvent:hand];
    sending = YES;
    [UIApplication.sharedApplication sendEvent:ev];
    sending = NO;
    CFRelease(hand);
    for (NSString *name in done) {
        Finger *f = fingers[name];
        [fingers removeObjectForKey:name];
        if (f.again) fingerDown(name, f.start);
    }
}

// ---------- Sanal oyun kolu ----------
static double sens = 1.0;
static BOOL padMode;
static GCController *pad;
static BOOL padKeys[256];
static float mouseX, mouseY;
static CFTimeInterval lastPadMouse;

static NSArray *(*origControllers)(id, SEL);
static NSArray *newControllers(id self, SEL cmd) {
    NSArray *a = origControllers(self, cmd) ?: @[];
    return (padMode && pad) ? [@[pad] arrayByAddingObjectsFromArray:a] : a;
}
static GCController *(*origCurrent)(id, SEL);
static GCController *newCurrent(id self, SEL cmd) {
    return (padMode && pad) ? pad : origCurrent(self, cmd);
}

static void padConnect(void) {
    if (pad) return;
    pad = [GCController controllerWithExtendedGamepad];
    pad.playerIndex = GCControllerPlayerIndex1;
    [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidConnectNotification object:pad];
}
static void padDisconnect(void) {
    if (!pad) return;
    GCController *old = pad; pad = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidDisconnectNotification object:old];
}
static float axis(int plus, int minus) { return (float)padKeys[plus] - (float)padKeys[minus]; }

// klavye: 4-29 harfler, 40 Enter, 43 Tab, 44 Space, 79-82 oklar, 225 Shift
static void padUpdate(void) {
    GCExtendedGamepad *g = pad.extendedGamepad; if (!g) return;
    float x = axis(7, 4), y = axis(26, 22), len = hypotf(x, y); // D-A, W-S
    if (len > 1) { x /= len; y /= len; }
    [g.leftThumbstick setValueForXAxis:x yAxis:y];
    [g.dpad setValueForXAxis:axis(79, 80) yAxis:axis(82, 81)];
    [g.buttonA setValue:padKeys[44]];              // Space: alt tus
    [g.buttonB setValue:padKeys[6]];               // C: sag tus
    [g.buttonX setValue:padKeys[21]];              // R: sol tus
    [g.buttonY setValue:padKeys[8]];               // E: ust tus
    [g.leftShoulder setValue:padKeys[20]];         // Q: L
    [g.rightShoulder setValue:padKeys[9]];         // F: R
    [g.leftThumbstickButton setValue:padKeys[225]];
    [g.rightThumbstickButton setValue:padKeys[25]]; // V
    [g.buttonMenu setValue:padKeys[40]];           // Enter: +
    [g.buttonOptions setValue:padKeys[43]];        // Tab: -
}
static void padKey(int key, BOOL down) {
    if (key == MouseLeft) [pad.extendedGamepad.rightTrigger setValue:down];       // ZR
    else if (key == MouseRight) [pad.extendedGamepad.leftTrigger setValue:down];  // ZL
    else if (key > 0 && key < 256) { padKeys[key] = down; padUpdate(); }
}
static void padReset(void) {
    memset(padKeys, 0, sizeof padKeys);
    mouseX = mouseY = 0;
    padUpdate();
    [pad.extendedGamepad.rightThumbstick setValueForXAxis:0 yAxis:0];
    [pad.extendedGamepad.leftTrigger setValue:0];
    [pad.extendedGamepad.rightTrigger setValue:0];
}
// fare hareketini her karede sag analoga cevir
static void padTick(void) {
    if (!padMode || !locked || !pad) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (mouseX || mouseY) {
        float x = mouseX * sens * .08, y = mouseY * sens * .08, len = hypotf(x, y);
        if (len > 1) { x /= len; y /= len; }
        [pad.extendedGamepad.rightThumbstick setValueForXAxis:x yAxis:y];
        mouseX = mouseY = 0; lastPadMouse = now;
    } else if (now - lastPadMouse > .05) {
        [pad.extendedGamepad.rightThumbstick setValueForXAxis:0 yAxis:0];
    }
}

// ---------- Ayarlar ----------
static NSMutableArray<NSMutableDictionary *> *binds; // {type, key, x, y}
static int joyKeys[4] = {26, 4, 22, 7}; // W A S D
static BOOL joyState[4];

static void save(void) {
    [NSUserDefaults.standardUserDefaults setObject:binds forKey:@"KBMBinds"];
    [NSUserDefaults.standardUserDefaults setDouble:sens forKey:@"KBMSens"];
}
static NSMutableDictionary *mkBind(NSString *type, int key, double x, double y) {
    return [@{@"type": type, @"key": @(key), @"x": @(x), @"y": @(y)} mutableCopy];
}
static void load(void) {
    NSArray *saved = [NSUserDefaults.standardUserDefaults arrayForKey:@"KBMBinds"];
    binds = [NSMutableArray array];
    for (NSDictionary *d in saved) [binds addObject:[d mutableCopy]];
    if (!binds.count) [binds addObjectsFromArray:@[
        mkBind(@"joy", KeyNone, .18, .70), mkBind(@"look", KeyNone, .65, .45),
        mkBind(@"tap", MouseLeft, .88, .65), mkBind(@"tap", MouseRight, .90, .42),
        mkBind(@"tap", 44, .93, .82), mkBind(@"tap", 21, .78, .88), mkBind(@"tap", 6, .85, .88)]];
    double s = [NSUserDefaults.standardUserDefaults doubleForKey:@"KBMSens"];
    if (s > 0) sens = s;
}
static CGPoint posOf(NSDictionary *b) {
    CGSize s = gameWindow().bounds.size;
    return CGPointMake([b[@"x"] doubleValue] * s.width, [b[@"y"] doubleValue] * s.height);
}
static NSDictionary *first(NSString *type) {
    for (NSDictionary *b in binds) if ([b[@"type"] isEqual:type]) return b;
    return nil;
}
static NSString *keyName(int k) {
    if (k == MouseLeft) return @"Sol tik";
    if (k == MouseRight) return @"Sag tik";
    if (k >= 4 && k <= 29) return [NSString stringWithFormat:@"%c", 'A' + k - 4];
    if (k >= 30 && k <= 38) return [NSString stringWithFormat:@"%d", k - 29];
    NSDictionary *n = @{@0: @"?", @39: @"0", @40: @"Enter", @43: @"Tab", @44: @"Space", @224: @"Ctrl", @225: @"Shift"};
    return n[@(k)] ?: [NSString stringWithFormat:@"#%d", k];
}

// ---------- Arayuz ----------
@interface Overlay : UIView
@property (nonatomic) NSMutableArray<UIView *> *items;
@property (nonatomic) UIButton *menu;
@property (nonatomic) NSMutableDictionary *selected;
- (void)rebuild;
- (void)toggleEdit;
@end

static Overlay *overlay;
static float lookDX, lookDY;
static void setLocked(BOOL on);

@implementation Overlay
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return v == self ? nil : v;
}
- (UIButton *)button:(NSString *)title frame:(CGRect)r action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = r;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.backgroundColor = [UIColor colorWithWhite:0 alpha:.55];
    b.layer.cornerRadius = 10;
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)rebuild {
    for (UIView *v in self.items) [v removeFromSuperview];
    self.items = [NSMutableArray array];
    if (!editing) return;
    for (NSUInteger i = 0; i < binds.count; i++) {
        NSDictionary *b = binds[i];
        NSString *t = [b[@"type"] isEqual:@"joy"] ? @"WASD" : [b[@"type"] isEqual:@"look"] ? @"Bakis"
                    : keyName([b[@"key"] intValue]);
        UIButton *m = [self button:t frame:CGRectMake(0, 0, 62, 44) action:@selector(select:)];
        m.center = posOf(b); m.tag = i;
        if (b == self.selected) m.backgroundColor = UIColor.systemRedColor;
        [m addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
        [self addSubview:m]; [self.items addObject:m];
    }
    UIButton *mode = [self button:(padMode ? @"Mod: Gamepad" : @"Mod: Dokunus")
        frame:CGRectMake(self.bounds.size.width / 2 - 70, 94, 140, 36) action:@selector(switchMode)];
    [self addSubview:mode]; [self.items addObject:mode];
    NSArray *titles = @[@"+ Tus", @"Sil", @"Hiz -", [NSString stringWithFormat:@"%.1f", sens], @"Hiz +", @"Bitti"];
    SEL actions[] = {@selector(add), @selector(remove), @selector(slower), @selector(rebuild), @selector(faster), @selector(toggleEdit)};
    for (int i = 0; i < 6; i++) {
        UIButton *b = [self button:titles[i] frame:CGRectMake(self.bounds.size.width / 2 - 198 + i * 66, 50, 62, 36) action:actions[i]];
        [self addSubview:b]; [self.items addObject:b];
    }
}
- (void)select:(UIButton *)m { self.selected = binds[m.tag]; [self rebuild]; }
- (void)drag:(UIPanGestureRecognizer *)g {
    g.view.center = [g locationInView:self];
    NSMutableDictionary *b = binds[g.view.tag];
    b[@"x"] = @(g.view.center.x / self.bounds.size.width);
    b[@"y"] = @(g.view.center.y / self.bounds.size.height);
    if (g.state == UIGestureRecognizerStateEnded) save();
}
- (void)add { self.selected = mkBind(@"tap", KeyNone, .5, .5); [binds addObject:self.selected]; [self rebuild]; }
- (void)remove {
    if ([self.selected[@"type"] isEqual:@"tap"]) [binds removeObjectIdenticalTo:self.selected];
    self.selected = nil; save(); [self rebuild];
}
- (void)slower { sens = MAX(.2, sens - .1); save(); [self rebuild]; }
- (void)faster { sens = MIN(5, sens + .1); save(); [self rebuild]; }
- (void)switchMode {
    padMode = !padMode;
    [NSUserDefaults.standardUserDefaults setBool:padMode forKey:@"KBMPad"];
    if (padMode) padConnect(); else padDisconnect();
    [self rebuild];
}
- (void)toggleEdit {
    if (!editing) setLocked(NO);
    editing = !editing;
    self.selected = nil; save(); [self rebuild];
}
@end

// ---------- Girdi ----------
static void setLocked(BOOL on) {
    if (on && editing) return;
    locked = on;
    if (!on) {
        for (NSString *n in fingers) fingerUp(n);
        memset(joyState, 0, sizeof joyState);
        lookDX = lookDY = 0;
        padReset();
    }
    overlay.menu.alpha = on ? .15 : .8;
    [gameWindow().rootViewController setNeedsUpdateOfPrefersPointerLocked];
}

static void updateJoystick(void) {
    NSDictionary *j = first(@"joy"); if (!j) return;
    double dx = joyState[3] - joyState[1], dy = joyState[2] - joyState[0];
    if (!dx && !dy) { fingerUp(@"joy"); return; }
    double len = hypot(dx, dy), radius = 70;
    CGPoint c = posOf(j);
    Finger *old = fingers[@"joy"];
    old.ending = NO; // birakma gonderilmediyse ayni parmakla devam et
    fingerDown(@"joy", c);
    fingerMove(@"joy", CGPointMake(c.x + dx / len * radius, c.y + dy / len * radius));
}

static void input(int key, BOOL down) {
    if (down && key == KeyToggle) { setLocked(!locked); return; }
    if (down && key == KeyEdit) { [overlay toggleEdit]; return; }
    if (editing) {
        if (down && key > 0 && [overlay.selected[@"type"] isEqual:@"tap"]) {
            overlay.selected[@"key"] = @(key); save(); [overlay rebuild];
        }
        return;
    }
    if (!locked) return;
    if (padMode) { padKey(key, down); return; }
    for (int i = 0; i < 4; i++) if (key == joyKeys[i]) { joyState[i] = down; updateJoystick(); return; }
    for (NSUInteger i = 0; i < binds.count; i++) {
        NSDictionary *b = binds[i];
        if (![b[@"type"] isEqual:@"tap"] || [b[@"key"] intValue] != key) continue;
        NSString *n = [NSString stringWithFormat:@"b%lu", (unsigned long)i];
        if (down) fingerDown(n, posOf(b)); else fingerUp(n);
    }
}

static CGPoint look;
static CFTimeInterval lastLook;

static void mouseMoved(float dx, float dy) {
    if (!locked) return;
    if (padMode) { mouseX += dx; mouseY += dy; return; }
    lookDX += dx; lookDY += dy; // karede bir kez uygulanir
}

static void lookTick(void) {
    if (!locked || padMode) return;
    NSDictionary *l = first(@"look"); if (!l) return;
    Finger *f = fingers[@"look"];
    CFTimeInterval now = CACurrentMediaTime();
    if (!lookDX && !lookDY) {
        if (f && now - lastLook > .12) fingerUp(@"look");
        return;
    }
    lastLook = now;
    if (f.ending || f.began) return; // hareket birikir, kaybolmaz
    CGPoint c = posOf(l);
    if (!f) { look = c; fingerDown(@"look", c); return; }
    look.x += lookDX * sens; look.y -= lookDY * sens;
    lookDX = lookDY = 0;
    fingerMove(@"look", look);
    if (hypot(look.x - c.x, look.y - c.y) > 130) fingerUp(@"look"); // merkeze don
}

static GCKeyboardValueChangedHandler gameKeys, ourKeys; // oyunun kendi klavye isleyicisi

static void attach(void) {
    GCKeyboardInput *kb = GCKeyboard.coalescedKeyboard.keyboardInput;
    if (!ourKeys) ourKeys = ^(GCKeyboardInput *k, GCControllerButtonInput *b, GCKeyCode code, BOOL down) {
        // gamepad modunda oyun klavyeyi kendisi okuyorsa tuslari ona birak
        static BOOL inside; // oyun bizim isleyiciyi zincirlediyse sonsuz donguye girme
        if (inside) return;
        if (padMode && gameKeys && !editing && code != KeyToggle && code != KeyEdit) {
            inside = YES; gameKeys(k, b, code, down); inside = NO;
        } else input((int)code, down);
    };
    if (kb && kb.keyChangedHandler != ourKeys) {
        gameKeys = kb.keyChangedHandler;
        kb.keyChangedHandler = ourKeys;
    }
    for (GCMouse *m in GCMouse.mice) {
        m.mouseInput.mouseMovedHandler = ^(GCMouseInput *i, float dx, float dy) { mouseMoved(dx, dy); };
        m.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d) { input(MouseLeft, d); };
        m.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d) { input(MouseRight, d); };
    }
}

// ---------- Baslatma ----------
@interface KBMLoop : NSObject @end
@implementation KBMLoop
+ (void)tick {
    UIWindow *w = gameWindow(); if (!w) return;
    if (overlay.superview != w) {
        [overlay removeFromSuperview];
        overlay.frame = w.bounds;
        overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [w addSubview:overlay];
    }
    [w bringSubviewToFront:overlay];
    lookTick();
    padTick();
    // emulator klavye baglantisini ezerse geri al
    static int frames;
    if (++frames % 60 == 0) attach(); // iki modda da: yoksa sol Alt calismaz
    flush();
}
@end

static void (*origSend)(id, SEL, UIEvent *);
static void newSend(id self, SEL cmd, UIEvent *e) {
    // kilitliyken AssistiveTouch tiklamalari oyuna gitmesin
    if (locked && !sending && e.type == UIEventTypeTouches) return;
    origSend(self, cmd, e);
}
static BOOL newPrefersLocked(id self, SEL cmd) { return locked; }

// tani: eklenti yuklendiyse uyari goster; pencere hazir degilse tekrar dene
static void hello(BOOL ok, int tries) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        UIViewController *top = gameWindow().rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        if (!top) { if (tries < 20) hello(ok, tries + 1); return; }
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"KBM yuklendi"
            message:ok ? @"Eklenti calisiyor." : @"Dokunus fonksiyonlari bulunamadi."
            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Tamam" style:UIAlertActionStyleDefault handler:nil]];
        [top presentViewController:a animated:YES completion:nil];
    });
}

static void setup(void) {
    static BOOL done;
    if (done) return;
    done = YES;
    void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    mkHand = (HandFn)dlsym(io, "IOHIDEventCreateDigitizerEvent");
    mkFinger = (FingerFn)dlsym(io, "IOHIDEventCreateDigitizerFingerEvent");
    setInt = (SetIntFn)dlsym(io, "IOHIDEventSetIntegerValue");
    appendEv = (AppendFn)dlsym(io, "IOHIDEventAppendEvent");
    BOOL ok = mkHand && mkFinger && setInt && appendEv;
    hello(ok, 0);
    if (!ok) return;

    fingers = [NSMutableDictionary dictionary];
    load();
    padMode = [NSUserDefaults.standardUserDefaults boolForKey:@"KBMPad"];
    Method list = class_getClassMethod(GCController.class, @selector(controllers));
    origControllers = (void *)method_setImplementation(list, (IMP)newControllers);
    Method cur = class_getClassMethod(GCController.class, @selector(current));
    if (cur) origCurrent = (void *)method_setImplementation(cur, (IMP)newCurrent);
    overlay = [[Overlay alloc] initWithFrame:UIScreen.mainScreen.bounds];
    overlay.menu = [overlay button:@"KBM" frame:CGRectMake(70, 70, 64, 40) action:@selector(toggleEdit)];
    [overlay addSubview:overlay.menu];

    Method send = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
    origSend = (void *)method_setImplementation(send, (IMP)newSend);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        Class c = gameWindow().rootViewController.class;
        if (c) class_replaceMethod(c, @selector(prefersPointerLocked), (IMP)newPrefersLocked, "B@:");
        attach();
        if (padMode) padConnect();
    });
    for (NSString *n in @[GCKeyboardDidConnectNotification, GCMouseDidConnectNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *x) { attach(); }];

    // uygulama arka plana gidince veya fare cikinca tuslar takili kalmasin
    for (NSString *n in @[UIApplicationWillResignActiveNotification, GCMouseDidDisconnectNotification,
                          GCKeyboardDidDisconnectNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *x) { setLocked(NO); flush(); }];

    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:KBMLoop.class selector:@selector(tick)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

__attribute__((constructor)) static void start(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { setup(); }];
    // bildirim kacirildiysa (eklenti gec yuklendiyse) yine de basla
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ setup(); });
}
