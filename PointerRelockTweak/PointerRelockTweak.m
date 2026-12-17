// PointerRelockTweak.dylib
//
// LiveContainer global tweak for Minecraft Bedrock (com.mojang.minecraftpe) only.
// iPadOS ends UIKit pointer lock by itself on a hardware Escape press even when
// the app still wants the pointer captured.  This tweak observes lock drops and
// explicit `setNeedsUpdateOfPrefersPointerLocked` requests, logs them, and runs
// a short bounded re-lock burst (re-assert, then two real false->true
// transitions) when the app still prefers the lock.
//
// Diagnostic file: <Bedrock Documents>/pointer-relock.log

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <stdio.h>
#include <unistd.h>

static NSArray<NSString *> *pr_target_bundles(void) {
    return @[@"com.mojang.minecraftpe", @"com.familypc.mousetest"];
}
static char kForceOffKey;
static char kSwizzleKey;
static IMP gOrigSetNeeds;
static NSMutableDictionary *gOrigPrefersByClass; // NSValue(Class) -> NSValue(IMP)
static void pr_setNeedsHooked(id self, SEL _cmd);

static NSString *pr_docs_path(void) {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = dirs.firstObject;
    if (docs.length > 0) return [docs stringByAppendingPathComponent:@"pointer-relock.log"];
    return nil;
}

static void pr_append(NSString *path, NSString *line) {
    if (path.length == 0) return;
    FILE *f = fopen(path.UTF8String, "a");
    if (f) {
        fputs(line.UTF8String, f);
        fflush(f);
        fclose(f);
    }
}

static void pr_log(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"%.3f %@\n", CACurrentMediaTime(), msg];
    pr_append(pr_docs_path(), line);
    pr_append([NSTemporaryDirectory() stringByAppendingPathComponent:@"pointer-relock.log"], line);
    NSLog(@"[PointerRelock] %@", msg);
}

static BOOL pr_is_target(void) {
    static int cached = -1;
    if (cached >= 0) return cached == 1;
    NSBundle *mb = NSBundle.mainBundle;
    NSString *bid = mb.bundleIdentifier ?: @"";
    NSString *path = mb.bundlePath ?: @"";
    NSString *execPath = mb.executablePath ?: @"";
    NSString *proc = NSProcessInfo.processInfo.processName ?: @"";
    NSString *argv0 = NSProcessInfo.processInfo.arguments.firstObject ?: @"";
    BOOL match = [pr_target_bundles() containsObject:bid] ||
                 [path rangeOfString:@"com.mojang.minecraftpe.app"].location != NSNotFound ||
                 [execPath rangeOfString:@"com.mojang.minecraftpe.app"].location != NSNotFound ||
                 [argv0 rangeOfString:@"com.mojang.minecraftpe.app"].location != NSNotFound ||
                 [proc isEqualToString:@"minecraftpe"] ||
                 [proc isEqualToString:@"MouseTest"] ||
                 [path rangeOfString:@"com.familypc.mousetest.app"].location != NSNotFound;
    cached = match ? 1 : 0;
    return cached == 1;
}

static UIWindowScene *pr_active_scene(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
    }
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)s;
    }
    return nil;
}

static UIWindow *pr_key_window(UIWindowScene *scene) {
    UIWindow *first = nil;
    for (UIWindow *w in scene.windows) {
        if (!first) first = w;
        if (w.isKeyWindow) return w;
    }
    return first;
}

static UIViewController *pr_effective_vc(UIWindowScene *scene);

static NSString *pr_scene_desc(UIWindowScene *scene) {
    if (!scene) return @"nil";
    UIPointerLockState *pls = scene.pointerLockState;
    UIWindow *kw = pr_key_window(scene);
    GCMouse *gm = GCMouse.current;
    NSArray<GCMouse *> *mice = GCMouse.mice;
    BOOL locked = pls.isLocked;
    NSString *root = nil;
    if (kw.rootViewController) {
        UIViewController *eff = pr_effective_vc(scene);
        root = [NSString stringWithFormat:@"%@ eff=%@", NSStringFromClass(object_getClass(kw.rootViewController)), eff ? NSStringFromClass(object_getClass(eff)) : @"nil"];
    } else {
        root = @"nil";
    }
    return [NSString stringWithFormat:@"gcMouse=%@ mice=%lu scene=%p pls=%p locked=%d plsDesc=%@ role=%@ appState=%ld coord=%@ screen=%@ win=%@ key=%d hidden=%d level=%.0f root=%@",
            gm ? (gm.vendorName ?: @"yes") : @"nil",
            (unsigned long)mice.count,
            (__bridge void *)scene,
            (__bridge void *)pls,
            locked,
            pls ? [pls description] : @"nil",
            scene.session.role ?: @"nil",
            (long)UIApplication.sharedApplication.applicationState,
            NSStringFromCGRect(scene.coordinateSpace.bounds),
            NSStringFromCGRect(scene.screen.bounds),
            NSStringFromCGRect(kw.bounds),
            kw.isKeyWindow,
            kw.hidden,
            kw.windowLevel,
            root];
}

static NSString *pr_all_scenes_desc(void) {
    NSMutableString *out = [NSMutableString string];
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)sc;
        UIWindow *kw = pr_key_window(ws);
        [out appendFormat:@" [%p act=%ld pls=%p locked=%d win=%p root=%@]",
         (__bridge void *)ws, (long)ws.activationState, (__bridge void *)ws.pointerLockState,
         ws.pointerLockState.isLocked, (__bridge void *)kw,
         kw.rootViewController ? NSStringFromClass(object_getClass(kw.rootViewController)) : @"nil"];
    }
    return out;
}

static BOOL pr_scene_full(UIWindowScene *scene) {
    if (!scene) return NO;
    CGSize win = pr_key_window(scene).bounds.size;
    CGSize scr = scene.screen.bounds.size;
    if (win.width <= 0 || win.height <= 0) return NO;
    return (fabs(win.width - scr.width) < 1 && fabs(win.height - scr.height) < 1) ||
           (fabs(win.width - scr.height) < 1 && fabs(win.height - scr.width) < 1);
}

static UIViewController *pr_effective_vc(UIWindowScene *scene) {
    UIViewController *vc = pr_key_window(scene).rootViewController;
    NSInteger guard = 0;
    while (vc && guard++ < 12) {
        UIViewController *child = vc.childViewControllerForPointerLock;
        if (!child || child == vc) break;
        vc = child;
    }
    return vc;
}

static BOOL pr_vc_pref(UIViewController *vc) {
    if (!vc) return NO;
    if (![vc respondsToSelector:@selector(prefersPointerLocked)]) return NO;
    return vc.prefersPointerLocked;
}

static void pr_call_set_needs(UIViewController *vc) {
    if (!vc) return;
    if (gOrigSetNeeds) {
        ((void (*)(id, SEL))gOrigSetNeeds)(vc, @selector(setNeedsUpdateOfPrefersPointerLocked));
    } else {
        [vc setNeedsUpdateOfPrefersPointerLocked];
    }
}

static BOOL pr_wrapped_prefers(id self, SEL _cmd) {
    if ([objc_getAssociatedObject(self, &kForceOffKey) boolValue]) return NO;
    Class c = object_getClass(self);
    while (c) {
        NSValue *v = gOrigPrefersByClass[[NSValue valueWithPointer:(__bridge void *)c]];
        if (v) {
            BOOL (*orig)(id, SEL) = [v pointerValue];
            return orig ? orig(self, _cmd) : NO;
        }
        c = class_getSuperclass(c);
    }
    return NO;
}

static void pr_ensure_pref_swizzle(UIViewController *vc) {
    if (!vc) return;
    Class cls = object_getClass(vc);
    if (objc_getAssociatedObject(cls, &kSwizzleKey)) return;
    Method m = class_getInstanceMethod(cls, @selector(prefersPointerLocked));
    if (!m) return;
    IMP orig = method_getImplementation(m);
    const char *types = method_getTypeEncoding(m);
    if (class_addMethod(cls, @selector(prefersPointerLocked), (IMP)pr_wrapped_prefers, types)) {
        // If class did not define its own method, class_addMethod installed our
        // override; the inherited implementation is still `orig`.
    } else if (!class_replaceMethod(cls, @selector(prefersPointerLocked), (IMP)pr_wrapped_prefers, types)) {
        return;
    }
    gOrigPrefersByClass[[NSValue valueWithPointer:(__bridge void *)cls]] = [NSValue valueWithPointer:orig];
    objc_setAssociatedObject(cls, &kSwizzleKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    pr_log(@"swizzled prefersPointerLocked on %@", NSStringFromClass(cls));
}

@interface PRRelock : NSObject
@property(nonatomic, strong) UIWindowScene *scene;
@property(nonatomic, assign) BOOL wasLocked;
@property(nonatomic, assign) BOOL burstActive;
@property(nonatomic, assign) NSInteger attempt;
@property(nonatomic, assign) CFTimeInterval burstStart;
@property(nonatomic, strong) NSTimer *pollTimer;
@property(nonatomic, assign) BOOL lastPref;
@property(nonatomic, assign) BOOL lastLocked;
@property(nonatomic, assign) NSInteger lastActive;
@property(nonatomic, assign) CFTimeInterval lastAutoBurst;
@property(nonatomic, assign) NSInteger autoBurstCount;
@end

@implementation PRRelock

+ (instancetype)shared {
    static PRRelock *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [PRRelock new]; });
    return s;
}

- (void)install {
    gOrigPrefersByClass = [NSMutableDictionary dictionary];
    Method setNeeds = class_getInstanceMethod(UIViewController.class, @selector(setNeedsUpdateOfPrefersPointerLocked));
    if (setNeeds) {
        gOrigSetNeeds = method_setImplementation(setNeeds, (IMP)pr_setNeedsHooked);
    }
    UIWindowScene *scene = pr_active_scene();
    self.wasLocked = scene.pointerLockState.isLocked;
    pr_log(@"installed bundle=%@ path=%@ scene=%@ locked=%d full=%d pref=%d %@",
           NSBundle.mainBundle.bundleIdentifier, NSBundle.mainBundle.bundlePath,
           NSStringFromClass(object_getClass(scene)), self.wasLocked, pr_scene_full(scene),
           pr_vc_pref(pr_effective_vc(scene)), pr_scene_desc(scene));
    __weak typeof(self) weakLockSelf = self;
    [[NSNotificationCenter defaultCenter] addObserverForName:UIPointerLockStateDidChangeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        PRRelock *s = weakLockSelf;
        if (!s) return;
        id obj = note.object;
        BOOL rawLocked = NO;
        if ([obj isKindOfClass:UIPointerLockState.class]) rawLocked = ((UIPointerLockState *)obj).isLocked;
        pr_log(@"notif obj=%p rawLocked=%d userInfo=%@ scenes=%@", (__bridge void *)obj, rawLocked,
               note.userInfo, pr_all_scenes_desc());
        [s lockChanged:note];
    }];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(didActivate:)
                                                 name:UISceneDidActivateNotification
                                               object:nil];
    self.pollTimer = [NSTimer timerWithTimeInterval:0.4 target:self selector:@selector(pollTick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.pollTimer forMode:NSRunLoopCommonModes];
}

- (void)pollTick {
    UIWindowScene *scene = pr_active_scene();
    if (!scene) return;
    UIViewController *vc = pr_effective_vc(scene);
    BOOL locked = scene.pointerLockState.isLocked;
    BOOL pref = pr_vc_pref(vc);
    NSInteger active = (NSInteger)scene.activationState;
    if (pref != self.lastPref || locked != self.lastLocked || active != self.lastActive) {
        pr_log(@"poll pref=%d locked=%d active=%ld full=%d vc=%@ %@ scenes=%@",
               pref, locked, (long)active, pr_scene_full(scene),
               vc ? NSStringFromClass(object_getClass(vc)) : @"nil", pr_scene_desc(scene), pr_all_scenes_desc());
        if (!pref || locked) {
            self.autoBurstCount = 0;
        }
        self.lastPref = pref;
        self.lastLocked = locked;
        self.lastActive = active;
    }
    if (locked) return;
    if (!pref) { self.autoBurstCount = 0; return; }
    if (active != UISceneActivationStateForegroundActive || !pr_scene_full(scene)) return;
    if (self.burstActive) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (self.autoBurstCount >= 4) return;
    if (now - self.lastAutoBurst < 1.5) return;
    self.lastAutoBurst = now;
    self.autoBurstCount += 1;
    pr_log(@"auto relock trigger count=%ld pref=1 locked=0", (long)self.autoBurstCount);
    [self beginBurst:scene reason:@"poll pref true unlocked"];
}

- (void)logState:(NSString *)why {
    UIWindowScene *scene = pr_active_scene();
    UIViewController *vc = pr_effective_vc(scene);
    BOOL locked = scene.pointerLockState.isLocked;
    BOOL pref = pr_vc_pref(vc);
    pr_log(@"%@ scene=%@ active=%ld full=%d locked=%d pref=%d vc=%@ burst=%d attempt=%ld %@",
           why, scene ? @"yes" : @"nil", (long)(scene ? scene.activationState : -1),
           pr_scene_full(scene), locked, pref,
           vc ? NSStringFromClass(object_getClass(vc)) : @"nil",
           self.burstActive, (long)self.attempt, pr_scene_desc(scene));
    (void)vc;
}

- (void)lockChanged:(NSNotification *)note {
    UIWindowScene *scene = pr_active_scene();
    if (!scene) return;
    BOOL locked = scene.pointerLockState.isLocked;
    [self logState:[NSString stringWithFormat:@"lockChanged locked=%d", locked]];
    if (locked) {
        self.wasLocked = YES;
        self.burstActive = NO;
        self.attempt = 0;
        return;
    }
    BOOL pref = pr_vc_pref(pr_effective_vc(scene));
    if (self.wasLocked && pref) {
        [self beginBurst:scene reason:@"lock_drop_still_preferred"];
    }
    self.wasLocked = NO;
}

- (void)didActivate:(NSNotification *)note {
    [self logState:@"sceneActivated"];
    UIWindowScene *scene = pr_active_scene();
    if (scene) self.wasLocked = scene.pointerLockState.isLocked;
}

- (void)explicitSetNeedsOn:(UIViewController *)vc {
    [self logState:@"explicitSetNeeds"];
    UIWindowScene *scene = vc.view.window.windowScene ?: pr_active_scene();
    if (!scene || scene.activationState != UISceneActivationStateForegroundActive) return;
    if (!pr_scene_full(scene)) return;
    if (scene.pointerLockState.isLocked) return;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PRRelock *s = weakSelf;
        if (!s) return;
        UIWindowScene *cur = pr_active_scene();
        if (!cur || cur.activationState != UISceneActivationStateForegroundActive) return;
        if (cur.pointerLockState.isLocked) return;
        UIViewController *eff = pr_effective_vc(cur);
        if (!pr_vc_pref(eff)) return;
        [s beginBurst:cur reason:@"explicit_setneeds_retry"];
    });
}

- (void)beginBurst:(UIWindowScene *)scene reason:(NSString *)reason {
    CFTimeInterval now = CACurrentMediaTime();
    if (self.burstActive && (now - self.burstStart) < 2.0) return;
    self.burstActive = YES;
    self.burstStart = now;
    self.attempt = 0;
    self.scene = scene;
    pr_log(@"burst begin reason=%@", reason);
    [self attemptNext];
}

- (void)attemptNext {
    if (!self.burstActive) return;
    UIWindowScene *scene = pr_active_scene();
    if (!scene || scene.activationState != UISceneActivationStateForegroundActive || !pr_scene_full(scene)) {
        pr_log(@"burst stop: scene not active/full");
        self.burstActive = NO;
        return;
    }
    if (scene.pointerLockState.isLocked) {
        pr_log(@"burst success attempt=%ld", (long)self.attempt);
        self.burstActive = NO;
        self.attempt = 0;
        return;
    }
    UIViewController *vc = pr_effective_vc(scene);
    if (!pr_vc_pref(vc)) {
        pr_log(@"burst stop: app no longer prefers lock");
        self.burstActive = NO;
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (self.attempt >= 3 || (now - self.burstStart) > 2.0) {
        pr_log(@"burst give-up attempts=%ld", (long)self.attempt);
        self.burstActive = NO;
        return;
    }
    self.attempt += 1;
    BOOL escalate = self.attempt > 1;
    pr_log(@"burst attempt=%ld escalate=%d vc=%@", (long)self.attempt, escalate,
           NSStringFromClass(object_getClass(vc)));
    if (!escalate) {
        pr_call_set_needs(vc);
    } else {
        pr_ensure_pref_swizzle(vc);
        objc_setAssociatedObject(vc, &kForceOffKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        pr_call_set_needs(vc);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            objc_setAssociatedObject(vc, &kForceOffKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            pr_call_set_needs(vc);
            (void)weakSelf;
        });
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PRRelock *s = weakSelf;
        if (!s) return;
        [s logState:@"burst check"];
        [s attemptNext];
    });
}

@end

static void pr_setNeedsHooked(id self, SEL _cmd) {
    if (gOrigSetNeeds) {
        ((void (*)(id, SEL))gOrigSetNeeds)(self, _cmd);
    }
    if (!pr_is_target()) return;
    if (![self isKindOfClass:UIViewController.class]) return;
    [PRRelock.shared explicitSetNeedsOn:(UIViewController *)self];
}

static void pr_boot_marker(void) {
    char line[1024];
    const char *home = getenv("HOME") ?: "";
    const char *tmp = getenv("TMPDIR") ?: "";
    snprintf(line, sizeof(line), "boot pid=%d home=%s tmp=%s\n", getpid(), home, tmp);
    const char *paths[6];
    char p1[512], p2[512], p3[512];
    snprintf(p1, sizeof(p1), "%s/Documents/pointer-relock-boot.log", home);
    snprintf(p2, sizeof(p2), "%s/pointer-relock-boot.log", tmp);
    snprintf(p3, sizeof(p3), "/tmp/pointer-relock-boot.log");
    paths[0] = p1; paths[1] = p2; paths[2] = p3; paths[3] = NULL;
    for (int i = 0; paths[i]; i++) {
        if (paths[i][0] == '/') {
            FILE *f = fopen(paths[i], "a");
            if (f) { fputs(line, f); fflush(f); fclose(f); }
        }
    }
}

__attribute__((constructor)) static void pr_constructor(void) {
    pr_boot_marker();
    BOOL target = pr_is_target();
    NSString *bootLine = [NSString stringWithFormat:@"%.3f boot target=%d bundle=%@ path=%@ exec=%@ proc=%@ argv0=%@ docs=%@ tmp=%@\n",
                          CACurrentMediaTime(), target,
                          NSBundle.mainBundle.bundleIdentifier ?: @"",
                          NSBundle.mainBundle.bundlePath ?: @"",
                          NSBundle.mainBundle.executablePath ?: @"",
                          NSProcessInfo.processInfo.processName ?: @"",
                          NSProcessInfo.processInfo.arguments.firstObject ?: @"",
                          NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject ?: @"",
                          NSTemporaryDirectory() ?: @""];
    pr_append([NSTemporaryDirectory() stringByAppendingPathComponent:@"pointer-relock-boot.log"], bootLine);
    if (!target) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [PRRelock.shared install];
    });
}
