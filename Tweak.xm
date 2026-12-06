// QQNoAd — QQ 9.x 消息列表顶部广告横幅拦截（单 dylib，TrollFools 注入）
//
// v1.1.2 (2026-12-05)：精准源头拦截
//   v1.1.1 教训：运行时扫描找到的唯一 setPushBannerObject: 实现者是
//   FlashTransferBannerManager（闪传提示条），拦它=误伤，广告横幅没碰到。
//   本次改用 v1.1.1 日志挖到的真广告源头 QQPushBannerWithQBossManager（QBoss 广告平台），
//   掐断 hasPushBannerConfiguration / hasPushBannerConfigurationAndImageReady /
//   currentConfiguration —— 广告配置下不来，横幅必然不显示。
//   日志只记广告：命中时打配置 taskID/imageURL/schemaURL + 调用栈，节流（同一 taskID 只打一次）。
//   侧滑两行隐藏功能保留，日志删除。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <fcntl.h>
#import <unistd.h>
#import <time.h>
#import <stdarg.h>
#import <string.h>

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
    qqna_log("========== BOOT pid=%d v1.2.0 ==========", getpid());
    qqna_log("DISABLED=%s", gDisabled ? "YES" : "NO");
}

// ===========================================================================
// 精准源头拦截：QQPushBannerWithQBossManager（QBoss 广告配置）
// ===========================================================================
typedef BOOL (*qqna_bool_imp)(id, SEL);
typedef id   (*qqna_obj_imp)(id, SEL);

static qqna_bool_imp gOrigHas       = NULL;  // hasPushBannerConfiguration
static qqna_bool_imp gOrigHasReady  = NULL;  // hasPushBannerConfigurationAndImageReady
static qqna_obj_imp  gOrigCurrent   = NULL;  // currentConfiguration

static int         gAdHitCount = 0;   // 广告配置命中总数
static NSString   *gLastAdKey  = nil; // 上次打详情的广告 key（节流）
static time_t      gLastReportTime = 0; // 上次打详情的时间（时间窗口节流）

static NSString *qqna_safe_str(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    id v = [obj performSelector:sel];
    return [v isKindOfClass:[NSString class]] ? (NSString *)v : nil;
}

// 广告命中：第一次/新广告打完整详情 + 调用栈，同广告只计数（节流）
static void qqna_report_ad(id cfg, const char *via) {
    gAdHitCount++;
    NSString *tid = qqna_safe_str(cfg, @selector(taskID));
    NSString *key = (tid.length) ? [NSString stringWithFormat:@"%@|%s", tid, via]
                                 : [NSString stringWithFormat:@"%s", via];
    time_t now = time(NULL);
    // 时间窗口节流：同一 key 且 60s 内不重复打详情，防止主线程刷屏；
    // 超过 60s 的新广告（哪怕 taskID 相同/为 nil）必打完整栈 → 下次必能抓到来源。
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
    for (NSUInteger i = 0; i < lim; i++) {
        qqna_log("   stack %s", [stack[i] UTF8String]);
    }
}

static BOOL qqna_hooked_has(id self, SEL _cmd) {
    BOOL has = gOrigHas ? gOrigHas(self, _cmd) : NO;
    if (has && !gDisabled) {
        qqna_report_ad(nil, "hasPushBannerConfiguration");
        return NO;
    }
    return has;
}

static BOOL qqna_hooked_hasReady(id self, SEL _cmd) {
    BOOL has = gOrigHasReady ? gOrigHasReady(self, _cmd) : NO;
    if (has && !gDisabled) {
        qqna_report_ad(nil, "hasPushBannerConfigurationAndImageReady");
        return NO;
    }
    return has;
}

static id qqna_hooked_current(id self, SEL _cmd) {
    id cfg = gOrigCurrent ? gOrigCurrent(self, _cmd) : nil;  // 始终调 orig
    if (cfg && !gDisabled) {
        qqna_report_ad(cfg, "currentConfiguration");
        return nil;   // 配置掐断，view 层拿不到广告数据
    }
    return cfg;       // disabled 时放行原配置，开关不失效
}

// 只 hook 真正自己实现该方法的类，避免空挂
static void qqna_hook_qboss(void) {
    Class c = objc_getClass("QQPushBannerWithQBossManager");
    if (!c) { qqna_log("QBoss-HOOK class ABSENT"); return; }

    struct { SEL sel; IMP newImp; void **orig; const char *name; } specs[] = {
        { @selector(hasPushBannerConfiguration),            (IMP)qqna_hooked_has,      (void **)&gOrigHas,      "hasPushBannerConfiguration" },
        { @selector(hasPushBannerConfigurationAndImageReady),(IMP)qqna_hooked_hasReady, (void **)&gOrigHasReady, "hasPushBannerConfigurationAndImageReady" },
        { @selector(currentConfiguration),                  (IMP)qqna_hooked_current,  (void **)&gOrigCurrent,  "currentConfiguration" },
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
    // 已被我们隐藏的 cell 不再递归扫描（复用时系统会在 prepareForReuse 重置 hidden/alpha，
    // 届时会重新扫描），避免 layoutSubviews 高频触发时反复遍历 view 树浪费主线程。
    if (cell.hidden && cell.alpha <= 0.01) return;
    NSMutableArray *hits = [NSMutableArray array];
    qqna_scan_text(cell, @[@"会员中心", @"个性装扮", @"免流量"], hits, 0);
    if (hits.count > 0) {
        cell.hidden = YES;
        cell.alpha  = 0.0f;
        cell.userInteractionEnabled = NO;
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
// v1.2.0 升级弹窗双层拦截（服务层 + 视图层兜底）
//   服务层：运行时扫描找 appHasNewVersion / checkNewVersionUpdate /
//           checkNeedForceUpgrade 的真实宿主（实例+元类），返回 NO / 直接 return。
//   视图层：扫描类名含 UpgradeAlert/UpdateDialog/ForceUpdate 的 UIView 子类，
//           didMoveToWindow 隐藏自身；命中打 12 行调用栈（节流 60s）。
//   不写死类名（v1.1.0 教训），一次装机日志即可看到真实宿主。
// ===========================================================================
static int       gUpgHitCount = 0;
static NSString *gLastUpgKey  = nil;
static time_t    gLastUpgTime = 0;
static NSMutableDictionary *gUpgViewOrig = nil;

static void qqna_report_upgrade_view(const char *cls) {
    gUpgHitCount++;
    NSString *key = [NSString stringWithFormat:@"view|%s", cls];
    time_t now = time(NULL);
    if ([key isEqualToString:gLastUpgKey] && (now - gLastUpgTime) < 60) {
        if (gUpgHitCount % 20 == 0) qqna_log("UPG-VIEW-HIT cnt=%d (throttled)", gUpgHitCount);
        return;
    }
    gLastUpgKey = [key copy];
    gLastUpgTime = now;
    qqna_log("UPG-VIEW-HIT cnt=%d cls=%s (service layer missed!)", gUpgHitCount, cls);
    NSArray *stack = [NSThread callStackSymbols];
    NSUInteger lim = stack.count < 12 ? stack.count : 12;
    for (NSUInteger i = 0; i < lim; i++) qqna_log("   stack %s", [stack[i] UTF8String]);
}

static BOOL qqna_hooked_appHasNewVersion(id self, SEL _cmd) {
    if (!gDisabled) {
        gUpgHitCount++;
        if (gUpgHitCount % 20 == 1) qqna_log("UPG-SVC-RUN appHasNewVersion cls=%s cnt=%d->NO", class_getName([self class]), gUpgHitCount);
    }
    return NO;   // 让 QQ 认为没新版本
}
static void qqna_hooked_checkNewVersionUpdate(id self, SEL _cmd) {
    if (!gDisabled) {
        gUpgHitCount++;
        if (gUpgHitCount % 20 == 1) qqna_log("UPG-SVC-RUN checkNewVersionUpdate cls=%s cnt=%d->skip", class_getName([self class]), gUpgHitCount);
    }
    // 不调 orig，跳过版本检查任务
}
static BOOL qqna_hooked_checkNeedForceUpgrade(id self, SEL _cmd) {
    if (!gDisabled) {
        gUpgHitCount++;
        if (gUpgHitCount % 20 == 1) qqna_log("UPG-SVC-RUN checkNeedForceUpgrade cls=%s cnt=%d->NO", class_getName([self class]), gUpgHitCount);
    }
    return NO;   // 阻止强制升级
}

static void qqna_hooked_upgrade_view_didMove(id self, SEL _cmd) {
    NSString *cn = NSStringFromClass([self class]);
    NSValue *ov = gUpgViewOrig[cn];
    if (ov) { IMP orig = (IMP)[ov pointerValue]; if (orig) ((void(*)(id, SEL))orig)(self, _cmd); }
    if (!gDisabled) {
        qqna_report_upgrade_view([cn UTF8String]);
        UIView *v = (UIView *)self;
        v.hidden = YES; v.alpha = 0.0f; v.userInteractionEnabled = NO;
    }
}

static int qqna_hook_upgrade_svc(void) {
    int total = 0;
    unsigned int ncls = 0;
    Class *classes = objc_copyClassList(&ncls);
    if (!classes) return 0;
    struct { SEL sel; IMP imp; const char *name; int n; } sp[] = {
        { @selector(appHasNewVersion),      (IMP)qqna_hooked_appHasNewVersion,      "appHasNewVersion",     0 },
        { @selector(checkNewVersionUpdate), (IMP)qqna_hooked_checkNewVersionUpdate, "checkNewVersionUpdate",0 },
        { @selector(checkNeedForceUpgrade), (IMP)qqna_hooked_checkNeedForceUpgrade, "checkNeedForceUpgrade",0 },
    };
    for (unsigned int i = 0; i < ncls; i++) {
        Class c = classes[i];
        const char *cn = class_getName(c);
        unsigned int nm = 0; Method *ms = class_copyMethodList(c, &nm);  // 只 hook 自己实现的，避免继承误伤
        for (unsigned int j = 0; j < nm; j++) {
            SEL s = method_getName(ms[j]);
            for (int k = 0; k < 3; k++) if (s == sp[k].sel) {
                method_setImplementation(ms[j], sp[k].imp);
                qqna_log("UPG-SVC %s cls=%s kind=inst HOOKED", sp[k].name, cn);
                sp[k].n++; total++;
            }
        }
        free(ms);
        Class mc = objc_getMetaClass(cn);  // 类方法
        nm = 0; ms = class_copyMethodList(mc, &nm);
        for (unsigned int j = 0; j < nm; j++) {
            SEL s = method_getName(ms[j]);
            for (int k = 0; k < 3; k++) if (s == sp[k].sel) {
                method_setImplementation(ms[j], sp[k].imp);
                qqna_log("UPG-SVC %s cls=%s kind=class HOOKED", sp[k].name, cn);
                sp[k].n++; total++;
            }
        }
        free(ms);
    }
    free(classes);
    for (int k = 0; k < 3; k++) qqna_log("UPG-SVC %s hooked=%d", sp[k].name, sp[k].n);
    qqna_log("UPG-SVC total=%d", total);
    return total;
}

static int qqna_hook_upgrade_views(void) {
    if (!gUpgViewOrig) gUpgViewOrig = [NSMutableDictionary dictionary];
    int total = 0;
    unsigned int ncls = 0;
    Class *classes = objc_copyClassList(&ncls);
    if (!classes) return 0;
    for (unsigned int i = 0; i < ncls; i++) {
        Class c = classes[i];
        const char *cn = class_getName(c);
        if (!(strstr(cn, "UpgradeAlert") || strstr(cn, "UpdateDialog") ||
              strstr(cn, "ForceUpdateAlert") || strstr(cn, "UpdateAlert") ||
              strstr(cn, "UpgradeTips") || strstr(cn, "NewVersionDialog"))) continue;
        Class cur = c; BOOL isView = NO;
        while (cur) { if (cur == [UIView class]) { isView = YES; break; } cur = class_getSuperclass(cur); }
        if (!isView) continue;
        SEL sel = @selector(didMoveToWindow);
        IMP orig = class_replaceMethod(c, sel, (IMP)qqna_hooked_upgrade_view_didMove, "v@:");
        if (orig) gUpgViewOrig[NSStringFromClass(c)] = [NSValue valueWithPointer:(void *)orig];
        qqna_log("UPG-VIEW cls=%s HOOKED orig=%p", cn, (void *)orig);
        total++;
    }
    free(classes);
    qqna_log("UPG-VIEW total=%d", total);
    return total;
}

static void qqna_hook_upgrade(void) {
    qqna_hook_upgrade_svc();
    qqna_hook_upgrade_views();
}

%ctor {
    qqna_init();
    qqna_hook_qboss();
    qqna_hook_upgrade();
}
