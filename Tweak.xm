// QQNoAd — QQ 9.x 横幅/侧滑运营位拦截（单 dylib，TrollFools 注入）
//
// 功能（2026-12-05 精简版）：
//   1. 消息列表顶部横幅拦截 —— 主攻
//   2. 侧滑页「会员中心」「个性装扮」两行拦截 —— 已实证命中
//   右上角装扮圆钮：老板已放弃，代码全部移除。
//
// ⭐ 横幅验证（最简单、精确命中、不靠等横幅几天出现）：
//   ctor 里对每个横幅 hook 方法取 IMP，dladdr 判所属 image，打：
//     BANNER-HOOK <class> OK image=QQNoAd.dylib   ⇒ hook 精确挂载成功，
//        横幅 view 一旦出现必被 didMoveToWindow/layoutSubviews 拦截隐藏
//     BANNER-HOOK <class> FAIL/absent              ⇒ 没挂上，需换类
//   横幅真出现时打 HIT-BANNER <class> 做实锤。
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

    qqna_log("========== BOOT pid=%d v1.0.3 ==========", getpid());
    qqna_log("DISABLED=%s", gDisabled ? "YES" : "NO");
}

// 精确验证：hook 方法的 IMP 是否指向本 dylib（唯一需要看的验证行）
static void qqna_verify(void) {
    qqna_log("---- BANNER-HOOK CHECK ----");
    const char *classes[] = {
        "OCCommonTopBannerUI", "NFTopBannerBaseView", "NTVASTopBannerHelper"
    };
    SEL sel = @selector(didMoveToWindow);
    for (int i = 0; i < 3; i++) {
        const char *name = classes[i];
        Class c = objc_getClass(name);
        if (!c) { qqna_log("BANNER-HOOK %-24s absent", name); continue; }
        Method m = class_getInstanceMethod(c, sel);
        if (!m) { qqna_log("BANNER-HOOK %-24s noMethod", name); continue; }
        IMP imp = method_getImplementation(m);
        Dl_info info;
        memset(&info, 0, sizeof(info));
        const char *img = "?";
        if (dladdr((void *)imp, &info) && info.dli_fname) {
            const char *slash = strrchr(info.dli_fname, '/');
            img = slash ? slash + 1 : info.dli_fname;
        }
        BOOL ours = strstr(img, "QQNoAd") != NULL;
        qqna_log("BANNER-HOOK %-24s %-4s image=%s",
                 name, ours ? "OK" : "FAIL", img);
    }
    qqna_log("---- CHECK END ----");
}

// 隐藏横幅 view（一次命中日志 + hidden/alpha，不碰 frame 避免 Auto Layout 循环）
static void qqna_hide(UIView *v, const char *tag) {
    if (!v) return;
    if (v.hidden && v.alpha <= 0.01) return;
    CGRect f = v.frame;
    qqna_log("HIT-BANNER %s cls=%s frame=(%.0f,%.0f,%.0f,%.0f)", tag,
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
// 目标 1：消息列表顶部横幅（只 hook 实测 EXISTS 的类）
// ===========================================================================
%hook OCCommonTopBannerUI
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "OCCommonTopBannerUI");
}
- (void)layoutSubviews {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "OCCommonTopBannerUI-L");
}
%end

%hook NFTopBannerBaseView
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "NFTopBannerBaseView");
}
- (void)layoutSubviews {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "NFTopBannerBaseView-L");
}
%end

%hook NTVASTopBannerHelper
- (void)didMoveToWindow {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "NTVASTopBannerHelper");
}
- (void)layoutSubviews {
    %orig;
    if (!gDisabled) qqna_hide((UIView *)self, "NTVASTopBannerHelper-L");
}
%end

// ===========================================================================
// 目标 2 & 3：侧滑页「会员中心」/「个性装扮」两行（已实证命中，保留）
// ===========================================================================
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
// 构造期：初始化 + 一次性验证
// ===========================================================================
%ctor {
    qqna_init();
    qqna_verify();
}
