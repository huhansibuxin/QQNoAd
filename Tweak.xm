// QQNoAd — QQ 9.x 广告/运营位拦截（单 dylib，TrollFools 注入）
//
// 老板指定目标（2026-12-05）：
//   1. 消息列表首页顶部横幅（图片/动图/游戏/会员推广，几天才出现一次）
//   2. 侧滑个人页「会员中心」cell
//   3. 侧滑个人页「个性装扮」cell
//   4. 侧滑个人页右上角「装扮」圆钮（叉号旁）
//
// 验证（横幅几天才出现，不能靠肉眼等）：
//   - 日志写 QQ 自己的沙盒 Documents/QQNoAd.log（C open/write，不依赖 logd）
//   - 每次启动打 BOOT + 目标类存在性（objc_getClass）——CLASS EXISTS 即证明 hook 点找对
//   - hook 命中打 HIT；FORCE_TEST flag 主动扫描；disabled flag 总开关
//   - SSH 读：/rootfs/private/var/mobile/Containers/Data/Application/<UUID>/Documents/QQNoAd.log

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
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
static int   gHitButton  = 0;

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

    qqna_log("========== BOOT pid=%d ==========", getpid());
    qqna_log("HOME=%s", [home UTF8String]);
    qqna_log("LOG=%s", [logPath UTF8String]);
    qqna_log("FORCE=%s DISABLED=%s", gForceTest ? "YES" : "NO", gDisabled ? "YES" : "NO");

    // 目标类存在性自检：不用等横幅就能确认 hook 目标在当前版本是否存在
    NSArray *targets = @[
        @"CommonTopBannerUI", @"OCCommonTopBannerUI", @"NFTopBannerBaseView",
        @"NTVASTopBannerHelper", @"ActivityBanner", @"AdBanner",
        @"DrawerTableViewCell", @"DecorateDrawerTableViewCell",
        @"DrawerAccountTableViewCell", @"DrawerContentsViewController",
        @"DrawerViewController", @"DrawerUIStyleManager",
        @"DrawerMyVipEntry", @"DrawerDecorationEntry",
        @"PersonalDecorationEntranceManager"
    ];
    for (NSString *name in targets) {
        Class c = objc_getClass([name UTF8String]);
        qqna_log("CLASS %-38s %s", [name UTF8String], c ? "EXISTS" : "-- absent");
    }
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

// 递归扫描含指定文本的 label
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
// 只 hook 名字确认是 View/UI 的类；didMoveToWindow/layoutSubviews 是 UIView 方法，
// 若类不存在或不是 view，Logos 不会真正 swizzle 到 display 路径 —— 安全。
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
// 目标 2 & 3：侧滑页「会员中心」/「个性装扮」两行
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
// 目标 4：侧滑页右上角「装扮」圆钮
// ===========================================================================
static BOOL qqna_is_close(UIView *v) {
    NSString *s = [NSString stringWithFormat:@"%@|%@",
                   NSStringFromClass([v class]), v.accessibilityLabel ?: @""];
    for (NSString *k in @[@"Close", @"close", @"Dismiss", @"Cancel", @"关闭", @"closeBtn"]) {
        if ([s rangeOfString:k].location != NSNotFound) return YES;
    }
    return NO;
}

static BOOL qqna_is_dress(UIView *v) {
    NSString *s = [NSString stringWithFormat:@"%@|%@|%@",
                   NSStringFromClass([v class]), v.accessibilityLabel ?: @"",
                   v.accessibilityIdentifier ?: @""];
    for (NSString *k in @[@"Decoration", @"Dress", @"Theme", @"ZPlan", @"Vip", @"VIP",
                          @"装扮", @"个性", @"Personal"]) {
        if ([s rangeOfString:k].location != NSNotFound) return YES;
    }
    return NO;
}

// 收集右上角圆钮：装扮钮 + 关闭叉。坐标兜底，不依赖类名/accessibility 文案
// （实测那个装扮钮既不含 Decoration/Dress 类名、也没有 accessibilityLabel，
//   靠 qqna_is_dress 认不出 → 必须用"位置 + 尺寸 + 可点击"来判定）
static void qqna_collect_topright(UIView *container, UIView *v, NSMutableArray *out, int depth) {
    if (!v || depth > 16) return;
    CGRect af = [v convertRect:v.bounds toView:container];
    CGFloat W = container.bounds.size.width;
    // 右上角两个圆钮：y 约 50~110，x 靠近右缘，直径约 30~44
    if (af.origin.y >= 40 && af.origin.y < 130 &&
        af.origin.x > W - 190 && af.size.width >= 20 && af.size.width <= 60 &&
        af.size.height >= 20 && af.size.height <= 60) {
        BOOL clickable = [v isKindOfClass:[UIControl class]] ||
                         v.userInteractionEnabled ||
                         [v gestureRecognizers].count > 0;
        if (clickable) {
            [out addObject:v];
            qqna_log("TOPRIGHT-CAND cls=%s x=%.0f y=%.0f w=%.0f h=%.0f dress=%s close=%s",
                     class_getName([v class]), af.origin.x, af.origin.y,
                     af.size.width, af.size.height,
                     qqna_is_dress(v) ? "Y" : "N", qqna_is_close(v) ? "Y" : "N");
        }
    }
    for (UIView *sub in v.subviews) qqna_collect_topright(container, sub, out, depth + 1);
}

static void qqna_scan_topright(UIView *container, UIView *root, int depth) {
    NSMutableArray *cands = [NSMutableArray array];
    qqna_collect_topright(container, root, cands, 0);
    if (cands.count == 0) return;
    // 按 x 升序：最右那个是关闭叉，保留；其余（装扮钮）全隐藏
    [cands sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGRect ra = [a convertRect:a.bounds toView:container];
        CGRect rb = [b convertRect:b.bounds toView:container];
        if (ra.origin.x < rb.origin.x) return NSOrderedAscending;
        if (ra.origin.x > rb.origin.x) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    for (int i = 0; i < (int)cands.count - 1; i++) {   // 注意：留最后一个（关闭叉）
        UIView *v = cands[i];
        if (qqna_is_close(v)) continue;               // 双重保险：识别为关闭的也放过
        gHitButton++;
        qqna_hide(v, "TOPRIGHT-DRESS");
    }
}

%hook DrawerViewController
- (void)viewDidLayoutSubviews {
    %orig;
    if (!gDisabled) {
        UIView *root = [(UIViewController *)self view];
        qqna_scan_topright(root, root, 0);
    }
}
- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    if (!gDisabled) {
        UIView *root = [(UIViewController *)self view];
        qqna_scan_topright(root, root, 0);
    }
}
%end

// ===========================================================================
// 构造期
// ===========================================================================
%ctor {
    qqna_init();
    if (gForceTest) {
        qqna_log("FORCE_TEST active — delayed scan of all windows");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            for (UIWindow *w in [UIApplication sharedApplication].windows) {
                NSMutableArray *hits = [NSMutableArray array];
                qqna_scan_text(w, @[@"会员中心", @"个性装扮"], hits, 0);
                qqna_log("FORCE_TEST drawer labels found: %d", (int)hits.count);
                qqna_scan_topright(w, w, 0);
            }
            qqna_log("FORCE_TEST done. hits banner=%d cell=%d button=%d",
                     gHitBanner, gHitCell, gHitButton);
        });
    }
}
