// QQNoAd — QQ 9.x 横幅/侧滑运营位拦截（单 dylib，TrollFools 注入）
//
// v1.1.1 (2026-12-05)：源头拦截改为【运行时全量扫描】
//   v1.1.0 教训：静态挖到的类名（NTMsgListPushBannerService 等）运行时 ABSENT 或 methods=0，
//   猜类名 swizzle 全部失败。改为 ctor 里 objc_copyClassList 遍历所有已注册类，
//   找出真正【自己实现】setPushBannerObject: 的类（class_copyMethodList 精确判定），
//   找到就 method_setImplementation 源头掐断；同时把 Banner 相关类的方法打日志拿真相。
//
// 日志：QQ 沙盒 ~/Documents/QQNoAd.log（C open/write，不依赖 logd）

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <fcntl.h>
#import <unistd.h>
#import <time.h>
#import <stdarg.h>

static int   gLogFd    = -1;
static BOOL  gDisabled = NO;
static int   gSourceHits = 0;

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
    NSString *home = NSHomeDirectory();
    NSString *dir  = [home stringByAppendingPathComponent:@"Documents"];
    NSString *logPath   = [dir stringByAppendingPathComponent:@"QQNoAd.log"];
    NSString *disPath   = [dir stringByAppendingPathComponent:@"QQNoAd.disabled"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    gDisabled = [fm fileExistsAtPath:disPath];
    gLogFd = open([logPath fileSystemRepresentation], O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (gLogFd < 0) return;
    qqna_log("========== BOOT pid=%d v1.1.1 ==========", getpid());
    qqna_log("DISABLED=%s", gDisabled ? "YES" : "NO");
}

// ===========================================================================
// 数据层源头拦截：运行时扫描所有类，找真正实现 setPushBannerObject: 的类
// ===========================================================================
typedef void (*setBannerObjImp)(id, SEL, id);
static setBannerObjImp gOrigSetObj = NULL;

static void qqna_hooked_setPushBannerObject(id self, SEL _cmd, id obj) {
    gSourceHits++;
    qqna_log("HIT-SOURCE setPushBannerObject self=%s obj=%s cnt=%d",
             class_getName([self class]), obj ? class_getName([obj class]) : "nil",
             gSourceHits);
    if (gDisabled && gOrigSetObj) { gOrigSetObj(self, _cmd, obj); return; }
    // 源头掐断：不调原始实现，横幅对象进不了消息列表数据源
}

// 判断类 c 是否【自己实现】sel（不是继承来的）
static BOOL qqna_owns_method(Class c, SEL sel) {
    unsigned int n = 0;
    Method *ms = class_copyMethodList(c, &n);
    BOOL own = NO;
    for (unsigned int i = 0; i < n; i++) {
        if (method_getName(ms[i]) == sel) { own = YES; break; }
    }
    free(ms);
    return own;
}

// 扫描所有类，swizzle 所有自己实现 setPushBannerObject: 的类
static void qqna_hook_source_runtime(void) {
    unsigned int n = 0;
    Class *classes = objc_copyClassList(&n);
    if (!classes) { qqna_log("SOURCE-SCAN no classes"); return; }
    SEL sel = @selector(setPushBannerObject:);
    int found = 0;
    for (unsigned int i = 0; i < n && found < 8; i++) {
        Class c = classes[i];
        if (!qqna_owns_method(c, sel)) continue;
        Method m = class_getInstanceMethod(c, sel);
        if (!m) continue;
        IMP orig = method_getImplementation(m);
        if (!gOrigSetObj) gOrigSetObj = (setBannerObjImp)orig;
        method_setImplementation(m, (IMP)qqna_hooked_setPushBannerObject);
        qqna_log("SOURCE-FOUND cls=%s orig=%p HOOKED", class_getName(c), (void *)orig);
        found++;
    }
    free(classes);
    qqna_log("SOURCE-HOOK found=%d %s", found, found ? "READY" : "FAILED");
}

// 诊断：列出所有 Banner 相关类的真实方法（一次拿真相）
static void qqna_dump_banner_classes(void) {
    unsigned int n = 0;
    Class *classes = objc_copyClassList(&n);
    if (!classes) return;
    int shown = 0;
    for (unsigned int i = 0; i < n && shown < 30; i++) {
        const char *cn = class_getName(classes[i]);
        if (!(strstr(cn, "PushBanner") || strstr(cn, "TopBanner") ||
              strstr(cn, "MsgTabBanner") || strstr(cn, "VASTop"))) continue;
        unsigned int mc = 0;
        Method *ms = class_copyMethodList(classes[i], &mc);
        qqna_log("BCLS %-48s methods=%u", cn, mc);
        for (unsigned int j = 0; j < mc && j < 20; j++) {
            qqna_log("   BSEL %s", sel_getName(method_getName(ms[j])));
        }
        free(ms);
        shown++;
    }
    free(classes);
    qqna_log("BCLS shown=%d", shown);
}

// ===========================================================================
// 侧滑页「会员中心」/「个性装扮」两行（已实证命中，保留）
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

static void qqna_hide(UIView *v, const char *tag) {
    if (!v) return;
    if (v.hidden && v.alpha <= 0.01) return;
    qqna_log("HIT-DRAWER %s cls=%s", tag, class_getName([v class]));
    v.hidden = YES;
    v.alpha  = 0.0f;
    v.userInteractionEnabled = NO;
}

static void qqna_filter_drawer_cell(UIView *cell, const char *tag) {
    if (!cell || gDisabled) return;
    NSMutableArray *hits = [NSMutableArray array];
    qqna_scan_text(cell, @[@"会员中心", @"个性装扮"], hits, 0);
    if (hits.count > 0) {
        qqna_log("HIT-DRAWER %s cls=%s matched=%s", tag, class_getName([cell class]),
                 [[hits componentsJoinedByString:@","] UTF8String]);
        qqna_hide(cell, tag);
    }
}

%hook DrawerTableViewCell
- (void)layoutSubviews { %orig; qqna_filter_drawer_cell((UIView *)self, "DRAWER-CELL"); }
%end
%hook DecorateDrawerTableViewCell
- (void)layoutSubviews { %orig; qqna_filter_drawer_cell((UIView *)self, "DRAWER-CELL-Decorate"); }
%end
%hook DrawerAccountTableViewCell
- (void)layoutSubviews { %orig; qqna_filter_drawer_cell((UIView *)self, "DRAWER-CELL-Account"); }
%end

// ctor
%ctor {
    qqna_init();
    qqna_dump_banner_classes();
    qqna_hook_source_runtime();
}
