// QQNoAd — QQ 9.x 拦截（单 dylib，TrollFools 注入）
//
// v1.2.1 (2026-12-06)：升级弹窗改精准 hook，删掉 objc_copyClassList 全量扫描
//   v1.2.0 教训：运行时全量扫描（objc_copyClassList 遍历所有类）冷启动卡顿，
//   且扫到的启动任务宿主（MABaseApplication/ZTPPortalViewController）在"关于"页零触发——
//   关于页走的是独立的 QQNewVersionUpdateService。
//   本版按日志抓到的真实类名，全部改成 %hook 精准命中，零扫描、零遍历。
//   拦截目标：
//     · 广告横幅：QQPushBannerWithQBossManager（QBoss 配置源头）
//     · 侧滑三行：会员中心/个性装扮/免流量（cell 文本隐藏）
//     · 升级弹窗：服务层 4 判定方法返 NO + 视图层 2 弹窗类 didMoveToWindow 隐藏
//   日志只记广告 + 升级命中（节流），侧滑三行无日志。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <fcntl.h>
#import <unistd.h>
#import <time.h>
#import <stdarg.h>

static int   gLogFd    = -1;
static BOOL  gDisabled = NO;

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
    qqna_log("========== BOOT pid=%d v1.2.1 ==========", getpid());
    qqna_log("DISABLED=%s", gDisabled ? "YES" : "NO");
}

// ===========================================================================
// 精准源头拦截：QQPushBannerWithQBossManager（QBoss 广告配置）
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
// 侧滑页「会员中心」/「个性装扮」/「免流量」三行：隐藏功能保留，日志已删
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
// v1.2.1 升级弹窗精准拦截（真实类名来自 v1.2.0 日志，零扫描零遍历）
//   服务层：MABaseApplication/ZTPPortalViewController（启动任务）+ QQNewVersionUpdateService（关于页）
//   视图层：ZTPForceUpdateAlertView / QQNewViewUpdateDialogWindow
// ===========================================================================
static int    gUpgRunCount = 0;
static time_t gUpgLastTime = 0;

// 节流：每 60 秒最多一条升级命中日志，防主线程刷屏
static void qqna_upg_run(const char *method) {
    gUpgRunCount++;
    time_t now = time(NULL);
    if (gUpgRunCount == 1 || (now - gUpgLastTime) >= 60) {
        gUpgLastTime = now;
        qqna_log("UPG-HIT %s cnt=%d -> blocked", method, gUpgRunCount);
    }
}

static void qqna_hide_upgrade_view(UIView *v) {
    if (!v || gDisabled) return;
    if (v.hidden && v.alpha <= 0.01) return;
    qqna_upg_run("view-didMoveToWindow");
    v.hidden = YES; v.alpha = 0.0f; v.userInteractionEnabled = NO;
}

// ---- 服务层：启动任务宿主（v1.2.0 日志抓到的真实类）----
%hook MABaseApplication
- (BOOL)appHasNewVersion {
    if (!gDisabled) qqna_upg_run("appHasNewVersion");
    return NO;
}
%end

%hook ZTPPortalViewController
- (BOOL)checkNeedForceUpgrade {
    if (!gDisabled) qqna_upg_run("checkNeedForceUpgrade");
    return NO;
}
%end

// ---- 服务层：关于页新版本更新服务（独立链路，才是"关于"页提示的源头）----
%hook QQNewVersionUpdateService
- (BOOL)hasNewVersionUpdate {
    if (!gDisabled) qqna_upg_run("hasNewVersionUpdate");
    return NO;
}
- (BOOL)needShowNewVersionUpdate:(id)arg {
    if (!gDisabled) qqna_upg_run("needShowNewVersionUpdate:");
    return NO;
}
- (void)showVersionUpdateAlertView {
    if (!gDisabled) qqna_upg_run("showVersionUpdateAlertView");
    return;   // 不弹升级提示
}
- (void)showNewVersionUpdateIfNeed {
    if (!gDisabled) qqna_upg_run("showNewVersionUpdateIfNeed");
    return;   // 不弹升级提示
}
%end

// ---- 视图层兜底：真实弹窗类 ----
%hook ZTPForceUpdateAlertView
- (void)didMoveToWindow { %orig; qqna_hide_upgrade_view((UIView *)self); }
%end
%hook QQNewViewUpdateDialogWindow
- (void)didMoveToWindow { %orig; qqna_hide_upgrade_view((UIView *)self); }
%end

// 单点类存在性探测（O(1) 哈希查几个已知类名，不是遍历，不卡冷启动）
static void qqna_probe_upgrade_classes(void) {
    const char *names[] = {
        "MABaseApplication", "ZTPPortalViewController",
        "QQNewVersionUpdateService", "ZTPForceUpdateAlertView", "QQNewViewUpdateDialogWindow"
    };
    for (int i = 0; i < 5; i++)
        qqna_log("UPG-CLS %s %s", names[i], objc_getClass(names[i]) ? "EXISTS" : "ABSENT");
}

%ctor {
    qqna_init();
    qqna_hook_qboss();
    qqna_probe_upgrade_classes();
}
