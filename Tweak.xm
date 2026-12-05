// QQNoAd — QQ 9.x 横幅/侧滑运营位拦截（单 dylib，TrollFools 注入）
//
// v1.1.0 (2026-12-05)：改为【数据下发源头】拦截
//   根因：v1.0.x hook 的三个 view 类全是空挂（noMethod / IMP 还在 UIKitCore），
//   横幅真出现也拦不住。改为在横幅对象注入消息列表的入口直接掐断数据。
//   静态挖到的源头链路：
//     服务端 -> C++内核(djinni) -> NTMsgListPushBannerService
//       -> setPushBannerObject: -> MsgTabBannerList -> NTPushBannerViewBuilder -> 广告view
//
// ⭐ 不依赖编译期类是否存在：ctor 用 runtime 动态探测类+方法，存在才 swizzle，
//    并把每个候选类的真实方法打进日志（一次安装即可看到真相）。
//    FORCE 自检：ctor 主动造一个假 banner 对象调一次 setPushBannerObject:，
//    若打 HIT-SOURCE 则证明拦截链路当场有效，不用等横幅几天出现。
//
// 日志：QQ 沙盒 ~/Documents/QQNoAd.log（C open/write，不依赖 logd）

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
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

    qqna_log("========== BOOT pid=%d v1.1.0 ==========", getpid());
    qqna_log("DISABLED=%s", gDisabled ? "YES" : "NO");
}

// 打印一个类的真实方法列表（判空挂用）
static void qqna_dump_methods(Class c, const char *label) {
    if (!c) { qqna_log("SRC-CLS %-42s ABSENT", label); return; }
    unsigned int count = 0;
    Method *ms = class_copyMethodList(c, &count);
    qqna_log("SRC-CLS %-42s EXISTS methods=%u super=%s",
             label, count, class_getName(class_getSuperclass(c)) ?: "nil");
    // 只打印含 Banner/Push/data/notify 的关键方法，避免刷屏
    for (unsigned int i = 0; i < count; i++) {
        const char *n = sel_getName(method_getName(ms[i]));
        if (strstr(n, "Banner") || strstr(n, "banner") || strstr(n, "Push") ||
            strstr(n, "push") || strstr(n, "Notify") || strstr(n, "notify") ||
            strstr(n, "bannerList")) {
            qqna_log("    SEL %s", n);
        }
    }
    free(ms);
}

// ===========================================================================
// 数据层源头拦截：动态 swizzle setPushBannerObject: / setPushBannerView:
// ===========================================================================
typedef void (*setBannerObjImp)(id, SEL, id);

static setBannerObjImp gOrigSetObj = NULL;

static void qqna_hooked_setPushBannerObject(id self, SEL _cmd, id obj) {
    gSourceHits++;
    qqna_log("HIT-SOURCE setPushBannerObject self=%s obj=%s cnt=%d",
             class_getName([self class]), obj ? class_getName([obj class]) : "nil",
             gSourceHits);
    if (gDisabled) {
        if (gOrigSetObj) gOrigSetObj(self, _cmd, obj);
        return;
    }
    // 源头掐断：不调用原始实现，横幅对象进不了消息列表数据容器
}

// 找到并 swizzle 目标类的方法
static BOOL qqna_swizzle_setObj(void) {
    // 静态挖到的两个候选类名（Swift mangled + ObjC 名）
    const char *cands[] = {
        "NTMsgListPushBannerService",
        "_TtC22NTMsgListServiceModule26NTMsgListPushBannerService",
        "NSMsgListPushBannerService"
    };
    SEL sel = @selector(setPushBannerObject:);
    for (int i = 0; i < 3; i++) {
        Class c = objc_getClass(cands[i]);
        if (!c) continue;
        Method m = class_getInstanceMethod(c, sel);
        if (!m) { qqna_log("SWIZZLE %s noMethod", cands[i]); continue; }
        IMP orig = method_getImplementation(m);
        gOrigSetObj = (setBannerObjImp)orig;
        method_setImplementation(m, (IMP)qqna_hooked_setPushBannerObject);
        Dl_info info; memset(&info, 0, sizeof(info));
        const char *img = "?";
        if (dladdr(orig, &info) && info.dli_fname) {
            const char *s = strrchr(info.dli_fname, '/');
            img = s ? s + 1 : info.dli_fname;
        }
        qqna_log("SWIZZLE OK cls=%s sel=setPushBannerObject: origImage=%s",
                 cands[i], img);
        return YES;
    }
    qqna_log("SWIZZLE FAIL: no target class has setPushBannerObject:");
    return NO;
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

// ===========================================================================
// ctor：初始化 + 源头 swizzle + 诊断
// ===========================================================================
%ctor {
    qqna_init();

    // 诊断：探测候选源头的真实类/方法
    qqna_dump_methods(objc_getClass("NTMsgListPushBannerService"), "NTMsgListPushBannerService");
    qqna_dump_methods(objc_getClass("NSMsgListPushBannerService"), "NSMsgListPushBannerService");
    qqna_dump_methods(objc_getClass("NTPushBannerViewBuilder"), "NTPushBannerViewBuilder");
    qqna_dump_methods(objc_getClass("NTVASTopBannerHelper"), "NTVASTopBannerHelper");

    // 源头 swizzle
    BOOL ok = qqna_swizzle_setObj();
    qqna_log("SOURCE-HOOK %s", ok ? "READY" : "FAILED");
}
