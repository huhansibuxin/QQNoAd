// QQNoAd — QQ 9.x 广告/运营位拦截（单 dylib，TrollFools 注入）
//
// 当前目标（2026-12-05）：
//   1. 消息列表首页顶部横幅（几天才出现一次）—— 主攻，需可验证
//   2. 侧滑页「会员中心」/「个性装扮」两行 —— v1.0.0 已实证命中
//   3. 右上角装扮圆钮 —— 老板已放弃，v1.0.2 起代码全部移除
//
// 横幅验证三层证据（不靠肉眼等横幅出现）：
//   A. HOOKIMP : ctor 里对每个 hook 方法取 IMP，dladdr 判所属 image。
//                image=QQNoAd.dylib ⇒ Logos swizzle 真的挂上了（不是空挂）
//   B. CLASSINFO : 打 isSubclassOfClass:UIView + 父类链。
//                  非 UIView 的类 hook didMoveToWindow 是空转，据此排除
//   C. SELFTEST : FORCE_TEST flag 下主动 alloc 实例并手动调 didMoveToWindow，
//                 看是否打 HIT BANNER —— 当场证明命中链路活着，不等横幅
//
// 日志：QQ 沙盒 ~/Documents/QQNoAd.log（C open/write，不依赖 logd）
// SSH 读：/rootfs/private/var/mobile/Containers/Data/Application/<UUID>/Documents/QQNoAd.log

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <unistd.h>
#import <dispatch/dispatch.h>
#import <time.h>
#import <stdarg.h>

static int   gLogFd      = -1;
static BOOL  gForceTest  = NO;
static BOOL  gDisabled   = NO;
static int   gHitBanner  = 0;
static int   gHitCell    = 0;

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
    NSString *forcePath = [dir stringByAppendingPathComponent:@"QQNoAd.force"];
    NSString *disPath   = [dir stringByAppendingPathComponent:@"QQNoAd.disabled"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    gForceTest = [fm fileExistsAtPath:forcePath];
    gDisabled  = [fm fileExistsAtPath:disPath];
    gLogFd = open([logPath fileSystemRepresentation], O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (gLogFd < 0) return;

    qqna_log("========== BOOT pid=%d v1.0.2 ==========", getpid());
    qqna_log("HOME=%s", [home UTF8String]);
    qqna_log("LOG=%s", [logPath UTF8String]);
    qqna_log("FORCE=%s DISABLED=%s", gForceTest ? "YES" : "NO", gDisabled ? "YES" : "NO");
}

// 横幅 hook 目标清单（类存在性 + 是否真 UIView + IMP 归属 一次打全）
static const char *kBannerClasses[] = {
    "CommonTopBannerUI", "OCCommonTopBannerUI", "NFTopBannerBaseView",
    "NTVASTopBannerHelper", "ActivityBanner"
};

// A+B：类存在性 / 是否 UIView / 父类链 / hook 方法 IMP 属于哪个 image
static void qqna_verify_hooks(void) {
    qqna_log("---- VERIFY (A:IMP image  B:isUIView) ----");
    for (int i = 0; i < (int)(sizeof(kBannerClasses) / sizeof(kBannerClasses[0])); i++) {
        const char *name = kBannerClasses[i];
        Class c = objc_getClass(name);
        if (!c) {
            qqna_log("CLASSINFO %-24s absent", name);
            continue;
        }
        BOOL isView = [c isSubclassOfClass:[UIView class]];
        Class sup = class_getSuperclass(c);
        qqna_log("CLASSINFO %-24s isUIView=%s super=%s",
                 name, isView ? "Y" : "N", sup ? class_getName(sup) : "nil");

        // 对两个 display 路径方法查 IMP 归属
        SEL sels[] = { @selector(didMoveToWindow), @selector(layoutSubviews) };
        for (int j = 0; j < 2; j++) {
            Method m = class_getInstanceMethod(c, sels[j]);
            if (!m) continue;
            IMP imp = method_getImplementation(m);
            Dl_info info;
            memset(&info, 0, sizeof(info));
            const char *img = "?";
            if (dladdr((void *)imp, &info) && info.dli_fname) {
                const char *slash = strrchr(info.dli_fname, '/');
                img = slash ? slash + 1 : info.dli_fname;
            }
            BOOL ours = strstr(img, "QQNoAd") != NULL;
            qqna_log("HOOKIMP cls=%-24s sel=%-18s image=%-22s ours=%s",
                     name, sel_getName(sels[j]), img, ours ? "Y" : "N");
        }
    }
    qqna_log("---- VERIFY END ----");
}

// 把 view 从视觉上抹掉（hidden + alpha，不碰 frame，避免 Auto Layout 循环）
static void qqna_hide(UIView *v, const char *tag) {
    if (!v) return;
    if (v.hidden && v.alpha <= 0.01) return;   // 已处理
    CGRect f = v.frame;
    qqna_log("HIT %s cls=%s frame=(%.0f,%.0f,%.0f,%.0f)", tag,
             class_getName([v class]), f.origin.x, f.origin.y, f.size.width, f.size.height);
    v.hidden = YES;
    v.alpha  = 0.0f;
    v.userInteractionEnabled = NO;
}

// 递归扫描含指定文本的 label（侧滑两行用）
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

// ===========================================================================
// 目标 1：消息列表顶部横幅
// ===========================================================================
%hook CommonTopBannerUI
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) { gHitBanner++; qqna_hide((UIView *)self, "BANNER-CommonTopBannerUI"); }
}
- (void)layoutSubviews {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "BANNER-CommonTopBannerUI-L");
}
%end

%hook OCCommonTopBannerUI
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) { gHitBanner++; qqna_hide((UIView *)self, "BANNER-OCCommonTopBannerUI"); }
}
- (void)layoutSubviews {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "BANNER-OCCommonTopBannerUI-L");
}
%end

%hook NFTopBannerBaseView
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) { gHitBanner++; qqna_hide((UIView *)self, "BANNER-NFTopBannerBaseView"); }
}
- (void)layoutSubviews {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "BANNER-NFTopBannerBaseView-L");
}
%end

%hook ActivityBanner
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) { gHitBanner++; qqna_hide((UIView *)self, "BANNER-ActivityBanner"); }
}
%end

// ===========================================================================
// 目标 2 & 3：侧滑页「会员中心」/「个性装扮」两行（v1.0.0 已实证命中，保留）
// ===========================================================================
static void qqna_filter_drawer_cell(UIView *cell, const char *tag) {
    if (!cell || gDisabled) return;
    NSMutableArray *hits = [NSMutableArray array];
    qqna_scan_text(cell, @[@"会员中心", @"个性装扮"], hits, 0);
    if (hits.count > 0) {
        gHitCell++;
        qqna_log("HIT %s cls=%s matched=%s", tag, class_getName([cell class]),
                 [[hits componentsJoinedByString:@","] UTF8String]);
        qqna_hide(cell, tag);
    }
}

%hook DrawerTableViewCell
- (void)layoutSubviews {
    %orig;
    qqna_filter_drawer_cell((UIView *)self, "DRAWER-CELL");
}
%end

%hook DecorateDrawerTableViewCell
- (void)layoutSubviews {
    %orig;
    qqna_filter_drawer_cell((UIView *)self, "DRAWER-CELL-Decorate");
}
%end

%hook DrawerAccountTableViewCell
- (void)layoutSubviews {
    %orig;
    qqna_filter_drawer_cell((UIView *)self, "DRAWER-CELL-Account");
}
%end

// ===========================================================================
// 构造期
// ===========================================================================
%ctor {
    qqna_init();
    qqna_verify_hooks();   // A+B：每次启动都打 IMP 归属 + isUIView，不用等横幅

    if (gForceTest) {
        qqna_log("FORCE_TEST active — will self-trigger banner hooks");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            // C：主动造实例并手动调 didMoveToWindow，验证命中链路
            for (int i = 0; i < (int)(sizeof(kBannerClasses) / sizeof(kBannerClasses[0])); i++) {
                const char *name = kBannerClasses[i];
                Class c = objc_getClass(name);
                if (!c || ![c isSubclassOfClass:[UIView class]]) continue;
                int before = gHitBanner;
                @try {
                    UIView *v = [[c alloc] initWithFrame:CGRectMake(0, 0, 300, 60)];
                    [v performSelector:@selector(didMoveToWindow)];   // 触发 hook
                    qqna_log("SELFTEST cls=%-24s hit=%s", name,
                             gHitBanner > before ? "YES" : "no");
                } @catch (NSException *e) {
                    qqna_log("SELFTEST cls=%-24s EXCEPTION=%s", name,
                             [[e reason] UTF8String]);
                }
            }
            qqna_log("SELFTEST done total banner hits=%d", gHitBanner);
        });
    }
}
