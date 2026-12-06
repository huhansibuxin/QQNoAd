// QQNoAd — QQ 9.x 拦截（单 dylib，TrollFools 注入）
//
// v1.3.0 (2026-12-06)：只拦「启动时弹的升级对话框」；关于页「有新版本可用」文字与红点一律不碰。
//   v1.2.1 教训：按 v1.2.0 扫描结果推断的 appHasNewVersion / checkNeedForceUpgrade /
//   QQNewVersionUpdateService 四方法运行时零命中（UPG-HIT=0）——类存在 ≠ 方法被调用。
//   本版改为「弹窗出现即拦」：hook 候选弹窗类的多显示路径 + keyWindow 显示时扫描升级文案兜底。
//   仅启动后 40 秒窗口内生效，日志 60 秒节流，零轮询、零全量类扫描。
//   保留：QBoss 广告源头拦截 + 侧滑三行隐藏（已验证稳定）。
//   日志只记广告 + 升级命中（节流），侧滑三行无日志。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <fcntl.h>
#import <unistd.h>
#import <time.h>
#import <stdarg.h>

static int   gLogFd    = -1;
static BOOL  gDisabled = NO;
static time_t gLaunchTime = 0;

static void qqna_log(const char *fmt, ...) {
    if (gLogFd < 0) return;
    char buf[2048];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    time_t now = time(NULL);
    struct tm tmv;
    localtime_r(&now, &tmv);
    char line[2300];
    int n = snprintf(line, sizeof(line), "[%02d:%02d:%02d] %s\n",
                     tmv.tm_hour, tmv.tm_min, tmv.tm_sec, buf);
    if (n > 0) write(gLogFd, line, (size_t)n);
}

static void qqna_init(void) {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    NSString *logPath = [dir stringByAppendingPathComponent:@"QQNoAd.log"];
    NSString *disPath = [dir stringByAppendingPathComponent:@"QQNoAd.disabled"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    gDisabled = [fm fileExistsAtPath:disPath];
    gLogFd = open([logPath fileSystemRepresentation], O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (gLogFd < 0) return;
    gLaunchTime = time(NULL);
    qqna_log("========== BOOT pid=%d v1.3.0 ==========", getpid());
    qqna_log("DISABLED=%s", gDisabled ? "YES" : "NO");
}

// ===========================================================================
// 精准源头拦截：QQPushBannerWithQBossManager（QBoss 广告配置）— 未改动
// ===========================================================================
typedef BOOL (*qqna_bool_imp)(id, SEL);
typedef id   (*qqna_obj_imp)(id, SEL);

static qqna_bool_imp gOrigHas       = NULL;
static qqna_bool_imp gOrigHasReady  = NULL;
static qqna_obj_imp  gOrigCurrent   = NULL;

static int         gAdHitCount = 0;
static NSString   *gLastAdKey  = nil;
static time_t      gLastReportTime = 0;

static NSString *qqna_safe_str(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    id v = [obj performSelector:sel];
    return [v isKindOfClass:[NSString class]] ? (NSString *)v : nil;
}

static void qqna_report_ad(id cfg, const char *via) {
    gAdHitCount++;
    NSString *tid = qqna_safe_str(cfg, @selector(taskID));
    NSString *key = (tid.length) ? [NSString stringWithFormat:@"%@|%s", tid, via]
                                 : [NSString stringWithFormat:@"%s", via];
    time_t now = time(NULL);
    if ([key isEqualToString:gLastAdKey] && (now - gLastReportTime) < 60) {
        if (gAdHitCount % 20 == 0) qqna_log("AD-HIT cnt=%d (throttled)", gAdHitCount);
        return;
    }
    gLastAdKey = [key copy];
    gLastReportTime = now;

    NSString *img    = qqna_safe_str(cfg, @selector(imageURL));
    NSString *schema = qqna_safe_str(cfg, @selector(schemaURL));
    NSString *link   = qqna_safe_str(cfg, @selector(linkURL));
    qqna_log("AD-HIT cnt=%d via=%s taskID=%s", gAdHitCount, via,
             tid ? [tid UTF8String] : "-");
    qqna_log("   cfg img=%s schema=%s link=%s",
             img ? [img UTF8String] : "-",
             schema ? [schema UTF8String] : "-",
             link ? [link UTF8String] : "-");
    NSArray *stack = [NSThread callStackSymbols];
    NSUInteger lim = stack.count < 12 ? stack.count : 12;
    for (NSUInteger i = 0; i < lim; i++) qqna_log("   stack %s", [stack[i] UTF8String]);
}

static BOOL qqna_hooked_has(id self, SEL _cmd) {
    BOOL has = gOrigHas ? gOrigHas(self, _cmd) : NO;
    if (has && !gDisabled) { qqna_report_ad(nil, "hasPushBannerConfiguration"); return NO; }
    return has;
}
static BOOL qqna_hooked_hasReady(id self, SEL _cmd) {
    BOOL has = gOrigHasReady ? gOrigHasReady(self, _cmd) : NO;
    if (has && !gDisabled) { qqna_report_ad(nil, "hasPushBannerConfigurationAndImageReady"); return NO; }
    return has;
}
static id qqna_hooked_current(id self, SEL _cmd) {
    id cfg = gOrigCurrent ? gOrigCurrent(self, _cmd) : nil;
    if (cfg && !gDisabled) { qqna_report_ad(cfg, "currentConfiguration"); return nil; }
    return cfg;
}

static void qqna_hook_qboss(void) {
    Class c = objc_getClass("QQPushBannerWithQBossManager");
    if (!c) { qqna_log("QBoss-HOOK class ABSENT"); return; }
    struct { SEL sel; IMP newImp; void **orig; const char *name; } specs[] = {
        { @selector(hasPushBannerConfiguration),             (IMP)qqna_hooked_has,      (void **)&gOrigHas,      "hasPushBannerConfiguration" },
        { @selector(hasPushBannerConfigurationAndImageReady),(IMP)qqna_hooked_hasReady, (void **)&gOrigHasReady, "hasPushBannerConfigurationAndImageReady" },
        { @selector(currentConfiguration),                   (IMP)qqna_hooked_current,  (void **)&gOrigCurrent,  "currentConfiguration" },
    };
    int hooked = 0;
    for (int i = 0; i < 3; i++) {
        Method m = class_getInstanceMethod(c, specs[i].sel);
        if (!m) { qqna_log("QBoss-HOOK %s MISSING", specs[i].name); continue; }
        IMP orig = method_getImplementation(m);
        *specs[i].orig = (void *)orig;
        method_setImplementation(m, specs[i].newImp);
        qqna_log("QBoss-HOOK %s OK orig=%p", specs[i].name, (void *)orig);
        hooked++;
    }
    qqna_log("QBoss-HOOK total=%d/3 %s", hooked, hooked == 3 ? "READY" : "PARTIAL");
}

// ===========================================================================
// 侧滑页「会员中心」/「个性装扮」/「免流量」三行：隐藏功能保留，日志已删 — 未改动
// ===========================================================================
static void qqna_scan_text(UIView *v, NSArray *keys, NSMutableArray *hits, int depth) {
    if (!v || depth > 12) return;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text;
        if (t.length) {
            for (NSString *k in keys) {
                if ([t rangeOfString:k].location != NSNotFound) { [hits addObject:t]; break; }
            }
        }
    }
    for (UIView *sub in v.subviews) qqna_scan_text(sub, keys, hits, depth + 1);
}
static void qqna_filter_drawer_cell(UIView *cell) {
    if (!cell || gDisabled) return;
    if (cell.hidden && cell.alpha <= 0.01) return;
    NSMutableArray *hits = [NSMutableArray array];
    qqna_scan_text(cell, @[@"会员中心", @"个性装扮", @"免流量"], hits, 0);
    if (hits.count > 0) {
        cell.hidden = YES; cell.alpha = 0.0f; cell.userInteractionEnabled = NO;
    }
}
%hook DrawerTableViewCell
- (void)layoutSubviews { %orig; qqna_filter_drawer_cell((UIView *)self); }
%end
%hook DecorateDrawerTableViewCell
- (void)layoutSubviews { %orig; qqna_filter_drawer_cell((UIView *)self); }
%end
%hook DrawerAccountTableViewCell
- (void)layoutSubviews { %orig; qqna_filter_drawer_cell((UIView *)self); }
%end

// ===========================================================================
// v1.3.0 启动升级弹窗拦截（诊断 + 拦截合一）
//   只拦启动时弹的对话框；关于页文字 / 红点一律不碰。
//   ① 候选弹窗类接 didMoveToWindow / layoutSubviews / makeKeyAndVisible → 直接隐藏
//   ② UIWindow makeKeyAndVisible 时对 alert 级窗口扫升级文案 → 兜底隐藏并记录类名
//   全部动作仅在启动后 40 秒窗口内生效；日志 60 秒节流；扫描限深度/节点，不卡主线程。
// ===========================================================================
static int    gUpgRunCount = 0;
static time_t gUpgLastTime = 0;

static BOOL qqna_in_launch_window(void) {
    return (time(NULL) - gLaunchTime) <= 40;
}

static void qqna_upg_run(const char *method) {
    gUpgRunCount++;
    time_t now = time(NULL);
    if (gUpgRunCount == 1 || (now - gUpgLastTime) >= 60) {
        gUpgLastTime = now;
        qqna_log("UPG-HIT %s cnt=%d -> blocked", method, gUpgRunCount);
    }
}

static void qqna_hide_upgrade_view(UIView *v, const char *tag) {
    if (!v || gDisabled || !qqna_in_launch_window()) return;
    if (v.hidden && v.alpha <= 0.01) return;
    qqna_upg_run(tag);
    v.hidden = YES; v.alpha = 0.0f; v.userInteractionEnabled = NO;
}

// 只匹配明确的升级动作文案，避免误伤普通「版本」字样
static NSArray *gUpgKeys = nil;
static BOOL qqna_is_upgrade_text(NSString *t) {
    if (!t || t.length == 0 || t.length > 80) return NO;
    if (!gUpgKeys) {
        gUpgKeys = @[@"新版本可用", @"发现新版本", @"立即升级", @"版本更新",
                     @"立即更新", @"升级到", @"前往更新", @"更新版本"];
    }
    for (NSString *k in gUpgKeys) {
        if ([t rangeOfString:k].location != NSNotFound) return YES;
    }
    return NO;
}

static int gScanNodes = 0;
static UIView *qqna_find_upgrade_text(UIView *v, int depth) {
    if (!v || depth > 8) return nil;
    if (++gScanNodes > 200) return nil;
    if ([v isKindOfClass:[UILabel class]] && qqna_is_upgrade_text(((UILabel *)v).text)) return v;
    if ([v isKindOfClass:[UIButton class]] &&
        qqna_is_upgrade_text([(UIButton *)v titleForState:UIControlStateNormal])) return v;
    for (UIView *s in v.subviews) {
        UIView *r = qqna_find_upgrade_text(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

// ② 通用兜底 + 诊断：记录启动期出现的窗口类名/level，命中升级文案即整窗隐藏
%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
    if (gDisabled || !qqna_in_launch_window()) return;
    qqna_log("UPG-WIN cls=%s level=%.1f", [NSStringFromClass([self class]) UTF8String], self.windowLevel);
    gScanNodes = 0;
    UIView *hit = qqna_find_upgrade_text(self, 0);
    if (hit) {
        qqna_upg_run("window-upgrade-text");
        self.hidden = YES; self.alpha = 0.0f;
    }
}
%end

// ① 候选弹窗类：多显示路径覆盖（v1.2.1 只 hook didMoveToWindow，零命中）
%hook ZTPForceUpdateAlertView
- (void)didMoveToWindow { %orig; qqna_hide_upgrade_view((UIView *)self, "ZTPForceUpdateAlertView"); }
- (void)layoutSubviews { %orig; qqna_hide_upgrade_view((UIView *)self, "ZTPForceUpdateAlertView-layout"); }
%end

%hook QQNewViewUpdateDialogWindow
- (void)makeKeyAndVisible { %orig; qqna_hide_upgrade_view((UIView *)self, "QQNewViewUpdateDialogWindow"); }
- (void)didMoveToWindow { %orig; qqna_hide_upgrade_view((UIView *)self, "QQNewViewUpdateDialogWindow-move"); }
%end

%hook VersionUpdateAlertView
- (void)didMoveToWindow { %orig; qqna_hide_upgrade_view((UIView *)self, "VersionUpdateAlertView"); }
- (void)layoutSubviews { %orig; qqna_hide_upgrade_view((UIView *)self, "VersionUpdateAlertView-layout"); }
%end

// 单点类存在性探测（O(1) 查表，不是遍历，不卡冷启动）
static void qqna_probe_upgrade_classes(void) {
    const char *names[] = {
        "ZTPForceUpdateAlertView", "QQNewViewUpdateDialogWindow", "VersionUpdateAlertView"
    };
    for (int i = 0; i < 3; i++)
        qqna_log("UPG-CLS %s %s", names[i], objc_getClass(names[i]) ? "EXISTS" : "ABSENT");
}

%ctor {
    qqna_init();
    qqna_hook_qboss();
    qqna_probe_upgrade_classes();
}
