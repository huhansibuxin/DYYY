//
//  DYYY
//
//  Copyright (c) 2024 huami. All rights reserved.
//  Channel: @huamidev
//  Created on: 2024/10/04
//
#import <QuartzCore/QuartzCore.h>
#include <unistd.h>   // getpid()（v75：日志每行带 pid）
#include <string.h>   // strlen/memcmp（v86：预加载方法名关键字匹配）
#include <execinfo.h> // backtrace()（v94：创建点反查，替代被 dispatch 截断的 callStackReturnAddresses）
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <float.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <substrate.h>
#include <sys/stat.h>   // stat()（v98：日志轮转判大小）
#include <fcntl.h>      // open()/O_APPEND（v116：日志常驻句柄 + 标记文件轻量读）
#import <syslog.h>

#import "AwemeHeaders.h"
#import "CityManager.h"
#import "DYYYBottomAlertView.h"
#import "DYYYConfirmCloseView.h"
#import "DYYYManager.h"

#import "AWMSafeDispatchTimer.h"
#import "DYYYConstants.h"
#import "DYYYFloatClearButton.h"
#import "DYYYFloatSpeedButton.h"
#import "DYYYSettingViewController.h"
#import "DYYYToast.h"
#import "DYYYUtils.h"

static CGFloat gStartY = 0.0;
static CGFloat gStartVal = 0.0;
static DYEdgeMode gMode = DYEdgeModeNone;
static __weak UICollectionView *gFeedCV = nil;

static const CGFloat kInvalidAlpha = -1.0;
static const CGFloat kInvalidHeight = -1.0;
static CGFloat gGlobalTransparency = kInvalidAlpha;
static CGFloat gCurrentTabBarHeight = kInvalidHeight;
static CGFloat originalTabBarHeight = kInvalidHeight;
static NSString *const kDYYYGlobalTransparencyKey = @"DYYYGlobalTransparency";
static NSString *const kDYYYGlobalTransparencyDidChangeNotification = @"DYYYGlobalTransparencyDidChangeNotification";
static char kDYYYGlobalTransparencyBaseAlphaKey;
static NSInteger dyyyGlobalTransparencyMutationDepth = 0;

static void updateGlobalTransparencyCache() {
    NSString *transparentValue = DYYYGetString(kDYYYGlobalTransparencyKey);
    if (transparentValue.length > 0) {
        float alphaValue;
        NSScanner *scanner = [NSScanner scannerWithString:transparentValue];
        if ([scanner scanFloat:&alphaValue] && scanner.isAtEnd) {
            gGlobalTransparency = MIN(MAX(alphaValue, 0.0), 1.0);
            return;
        }
    }
    gGlobalTransparency = kInvalidAlpha;
}

static NSDictionary<NSString *, NSString *> *DYYYTopTabTitleMapping(void) {
    static NSString *cachedRawValue = nil;
    static NSDictionary<NSString *, NSString *> *cachedMapping = nil;

    NSString *currentValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYModifyTopTabText"];
    BOOL rawValueChanged = (cachedRawValue != currentValue) && ![cachedRawValue isEqualToString:currentValue];

    if (!rawValueChanged) {
        return cachedMapping;
    }

    cachedRawValue = [currentValue copy];

    if (currentValue.length == 0) {
        cachedMapping = nil;
        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *mapping = [NSMutableDictionary dictionary];
    NSArray<NSString *> *titlePairs = [currentValue componentsSeparatedByString:@"#"];
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    for (NSString *pair in titlePairs) {
        NSArray<NSString *> *components = [pair componentsSeparatedByString:@"="];
        if (components.count != 2) {
            continue;
        }

        NSString *originalTitle = [components[0] stringByTrimmingCharactersInSet:whitespace];
        NSString *newTitle = [components[1] stringByTrimmingCharactersInSet:whitespace];

        if (originalTitle.length == 0 || newTitle.length == 0) {
            continue;
        }

        mapping[originalTitle] = newTitle;
    }

    cachedMapping = mapping.count > 0 ? [mapping copy] : nil;
    return cachedMapping;
}

static NSString *DYYYCustomAssetsDirectory(void) {
    static NSString *customDirectory = nil;
    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
      NSString *documentsPath = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
      customDirectory = [documentsPath stringByAppendingPathComponent:@"DYYY"];
      [[NSFileManager defaultManager] createDirectoryAtPath:customDirectory withIntermediateDirectories:YES attributes:nil error:nil];
    });

    return customDirectory;
}

static NSString *DYYYCustomIconFileNameForButtonName(NSString *nameString) {
    if (nameString.length == 0) {
        return nil;
    }

    static NSDictionary<NSString *, NSString *> *prefixMapping = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      prefixMapping = @{
          @"icon_home_like_after" : @"like_after.png",
          @"icon_home_like_before" : @"like_before.png",
          @"icon_home_comment" : @"comment.png",
          @"icon_home_unfavorite" : @"unfavorite.png",
          @"icon_home_favorite" : @"favorite.png",
          @"iconHomeShareRight" : @"share.png"
      };
    });

    for (NSString *prefix in prefixMapping) {
        if ([nameString hasPrefix:prefix]) {
            return prefixMapping[prefix];
        }
    }

    if ([nameString containsString:@"_comment"]) {
        return @"comment.png";
    }
    if ([nameString containsString:@"_like"]) {
        BOOL isLikedState = [nameString containsString:@"_after"] || [nameString containsString:@"_liked"];
        return isLikedState ? @"like_after.png" : @"like_before.png";
    }
    if ([nameString containsString:@"_collect"]) {
        return @"unfavorite.png";
    }
    if ([nameString containsString:@"_share"]) {
        return @"share.png";
    }

    return nil;
}

static UIImage *DYYYLoadCustomImage(NSString *fileName, CGSize targetSize) {
    if (fileName.length == 0) {
        return nil;
    }

    static NSCache<NSString *, UIImage *> *imageCache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      imageCache = [[NSCache alloc] init];
      imageCache.name = @"com.dyyy.customIcons.cache";
    });

    NSString *cacheKey = (targetSize.width > 0.0 && targetSize.height > 0.0) ? [NSString stringWithFormat:@"%@_%0.1f_%0.1f", fileName, targetSize.width, targetSize.height] : fileName;

    UIImage *cachedImage = [imageCache objectForKey:cacheKey];
    if (cachedImage) {
        return cachedImage;
    }

    NSString *fullPath = [DYYYCustomAssetsDirectory() stringByAppendingPathComponent:fileName];
    UIImage *sourceImage = [UIImage imageWithContentsOfFile:fullPath];
    if (!sourceImage) {
        return nil;
    }

    if (targetSize.width <= 0.0 || targetSize.height <= 0.0) {
        [imageCache setObject:sourceImage forKey:cacheKey];
        return sourceImage;
    }

    CGSize originalSize = sourceImage.size;
    if (originalSize.width <= 0.0 || originalSize.height <= 0.0) {
        return sourceImage;
    }

    CGFloat widthScale = targetSize.width / originalSize.width;
    CGFloat heightScale = targetSize.height / originalSize.height;
    CGFloat scale = fmin(widthScale, heightScale);

    if (fabs(1.0 - scale) <= FLT_EPSILON) {
        [imageCache setObject:sourceImage forKey:cacheKey];
        return sourceImage;
    }

    CGSize newSize = CGSizeMake(originalSize.width * scale, originalSize.height * scale);
    UIGraphicsBeginImageContextWithOptions(newSize, NO, 0.0);
    [sourceImage drawInRect:CGRectMake(0, 0, newSize.width, newSize.height)];
    UIImage *resizedImage = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();

    UIImage *resultImage = resizedImage ?: sourceImage;
    [imageCache setObject:resultImage forKey:cacheKey];
    return resultImage;
}

static BOOL DYYYShouldHandleSpeedFeatures(void) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYEnableFloatSpeedButton"]) {
        return YES;
    }

    float defaultSpeed = [[NSUserDefaults standardUserDefaults] floatForKey:@"DYYYDefaultSpeed"];
    if (defaultSpeed <= 0.0f) {
        return NO;
    }

    return fabsf(defaultSpeed - 1.0f) > FLT_EPSILON;
}

static __weak AWEPlayInteractionViewController *dyyyActiveSpeedInteractionController = nil;
static __weak AWEAwemeModel *dyyyCurrentSpeedAweme = nil;
static NSString *dyyyLastAutoRestoredSpeedAwemeIdentifier = nil;
static BOOL dyyyLongPressFastSpeedActive = NO;
static BOOL dyyyLongPressLockedSpeedActive = NO;

// VexCove: 抖音原生倍速控制器引用（用于全屏/横屏倍速稳定）
static __weak AWEDPlayerSpeedController *dyyyActiveDPlayerSpeedController = nil;
static __weak AWEDPlayerSpeedController *dyyyLongPressDPlayerSpeedController = nil;

static void DYYYClearLongPressSpeedState(void) {
    dyyyLongPressFastSpeedActive = NO;
    dyyyLongPressLockedSpeedActive = NO;
}

static CGFloat DYYYViewControllerVisibilityScore(UIViewController *viewController) {
    if (!viewController || !viewController.isViewLoaded) {
        return -1.0;
    }

    UIView *view = viewController.view;
    UIWindow *window = view.window;
    if (!window || view.hidden || view.alpha <= 0.01 || CGRectIsEmpty(view.bounds)) {
        return -1.0;
    }

    CGRect frameInWindow = [view convertRect:view.bounds toView:window];
    CGRect visibleFrame = CGRectIntersection(frameInWindow, window.bounds);
    if (CGRectIsNull(visibleFrame) || CGRectIsEmpty(visibleFrame)) {
        return -1.0;
    }

    CGFloat visibleArea = CGRectGetWidth(visibleFrame) * CGRectGetHeight(visibleFrame);
    CGFloat totalArea = CGRectGetWidth(frameInWindow) * CGRectGetHeight(frameInWindow);
    CGFloat visibleRatio = totalArea > 0.0 ? visibleArea / totalArea : 0.0;
    CGPoint windowCenter = CGPointMake(CGRectGetMidX(window.bounds), CGRectGetMidY(window.bounds));
    CGFloat centerBonus = CGRectContainsPoint(visibleFrame, windowCenter) ? 1000000000.0 : 0.0;
    return centerBonus + visibleRatio * 1000000.0 + visibleArea;
}

static BOOL DYYYAwemeModelsMatch(AWEAwemeModel *lhs, AWEAwemeModel *rhs) {
    if (!lhs || !rhs) {
        return NO;
    }
    if (lhs == rhs) {
        return YES;
    }

    NSString *lhsItemID = lhs.itemID;
    NSString *rhsItemID = rhs.itemID;
    return lhsItemID.length > 0 && rhsItemID.length > 0 && [lhsItemID isEqualToString:rhsItemID];
}

static NSString *DYYYSpeedAwemeIdentifier(AWEAwemeModel *aweme) {
    if (!aweme) {
        return nil;
    }
    if (aweme.itemID.length > 0) {
        return aweme.itemID;
    }
    return [NSString stringWithFormat:@"%p", aweme];
}

static AWEAwemeModel *DYYYSpeedAwemeFromObject(id object) {
    Class awemeClass = NSClassFromString(@"AWEAwemeModel");
    if (!object || !awemeClass) {
        return nil;
    }
    if ([object isKindOfClass:awemeClass]) {
        return (AWEAwemeModel *)object;
    }

    for (NSString *key in @[ @"model", @"awemeModel", @"currentAweme" ]) {
        @try {
            id value = [object valueForKey:key];
            if ([value isKindOfClass:awemeClass]) {
                return (AWEAwemeModel *)value;
            }
        } @catch (NSException *exception) {
        }
    }
    return nil;
}

static double DYYYDefaultPlaybackSpeed(void) {
    double defaultSpeed = [[NSUserDefaults standardUserDefaults] doubleForKey:@"DYYYDefaultSpeed"];
    if (isfinite(defaultSpeed) && defaultSpeed > 0.0) {
        return defaultSpeed;
    }
    return 1.0;
}

static void DYYYRestoreFloatSpeedButtonForAwemeIfNeeded(AWEAwemeModel *aweme) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL shouldAutoRestore = [defaults boolForKey:@"DYYYEnableFloatSpeedButton"] && [defaults boolForKey:@"DYYYAutoRestoreSpeed"];
    if (!shouldAutoRestore) {
        dyyyLastAutoRestoredSpeedAwemeIdentifier = nil;
        return;
    }

    NSString *awemeIdentifier = DYYYSpeedAwemeIdentifier(aweme);
    if (awemeIdentifier.length == 0 || [awemeIdentifier isEqualToString:dyyyLastAutoRestoredSpeedAwemeIdentifier]) {
        return;
    }

    dyyyLastAutoRestoredSpeedAwemeIdentifier = [awemeIdentifier copy];
    if (!setCurrentSpeedValue((float)DYYYDefaultPlaybackSpeed())) {
        setCurrentSpeedIndex(0);
    }
    updateSpeedButtonUI();
}

static NSArray<AWEPlayInteractionViewController *> *DYYYSpeedInteractionControllers(AWEPlayInteractionViewController *preferredController) {
    NSMutableArray<AWEPlayInteractionViewController *> *controllers = [NSMutableArray array];
    Class interactionControllerClass = NSClassFromString(@"AWEPlayInteractionViewController");
    UIWindow *window = [DYYYUtils getActiveWindow];
    UIViewController *rootViewController = window.rootViewController;
    while (rootViewController.presentedViewController) {
        rootViewController = rootViewController.presentedViewController;
    }

    for (UIViewController *viewController in rootViewController ? findViewControllersInHierarchy(rootViewController) : @[]) {
        if (interactionControllerClass && [viewController isKindOfClass:interactionControllerClass]) {
            [controllers addObject:(AWEPlayInteractionViewController *)viewController];
        }
    }

    if (preferredController && ![controllers containsObject:preferredController]) {
        [controllers addObject:preferredController];
    }
    return controllers;
}

static AWEPlayInteractionViewController *DYYYResolveSpeedInteractionController(AWEPlayInteractionViewController *preferredController, AWEAwemeModel *targetAweme, BOOL allowVisibleFallback) {
    AWEPlayInteractionViewController *bestModelMatch = nil;
    AWEPlayInteractionViewController *bestVisibleController = nil;
    CGFloat bestModelMatchScore = -1.0;
    CGFloat bestVisibleScore = -1.0;

    for (AWEPlayInteractionViewController *controller in DYYYSpeedInteractionControllers(preferredController)) {
        CGFloat visibilityScore = DYYYViewControllerVisibilityScore(controller);
        if (visibilityScore < 0.0) {
            continue;
        }

        if (visibilityScore > bestVisibleScore) {
            bestVisibleScore = visibilityScore;
            bestVisibleController = controller;
        }
        if (targetAweme && DYYYAwemeModelsMatch(controller.model, targetAweme) && visibilityScore > bestModelMatchScore) {
            bestModelMatchScore = visibilityScore;
            bestModelMatch = controller;
        }
    }

    return bestModelMatch ?: (allowVisibleFallback ? bestVisibleController : nil);
}

static AWEPlayInteractionViewController *DYYYResolveCurrentSpeedInteractionController(AWEPlayInteractionViewController *preferredController) {
    return DYYYResolveSpeedInteractionController(preferredController, dyyyCurrentSpeedAweme, YES);
}

id DYYYCurrentSpeedInteractionController(void) {
    return DYYYResolveCurrentSpeedInteractionController(dyyyActiveSpeedInteractionController);
}

static void DYYYEnsureFloatSpeedButton(AWEPlayInteractionViewController *interactionController) {
    [FloatingSpeedButton reloadConfiguration];
    AWEAwemeModel *targetAweme = dyyyCurrentSpeedAweme;
    BOOL allowVisibleFallback = !targetAweme || (interactionController && DYYYAwemeModelsMatch(interactionController.model, targetAweme));
    AWEPlayInteractionViewController *currentController = DYYYResolveSpeedInteractionController(interactionController, targetAweme, allowVisibleFallback);
    if (!currentController) {
        updateSpeedButtonVisibility();
        return;
    }

    if ((dyyyLongPressFastSpeedActive || dyyyLongPressLockedSpeedActive) &&
        currentController.model &&
        !DYYYAwemeModelsMatch(dyyyCurrentSpeedAweme, currentController.model)) {
        DYYYClearLongPressSpeedState();
    }

    dyyyActiveSpeedInteractionController = currentController;
    dyyyCurrentSpeedAweme = currentController.model;
    dyyyInteractionViewVisible = YES;

    if (!isFloatSpeedButtonEnabled) {
        updateSpeedButtonVisibility();
        return;
    }

    UIWindow *keyWindow = [DYYYUtils getActiveWindow];
    if (!keyWindow) {
        return;
    }

    DYYYRestoreFloatSpeedButtonForAwemeIfNeeded(currentController.model);

    if (!speedButton) {
        CGRect windowBounds = keyWindow.bounds;
        CGRect initialFrame = CGRectMake((windowBounds.size.width - speedButtonSize) / 2.0, (windowBounds.size.height - speedButtonSize) / 2.0, speedButtonSize, speedButtonSize);
        speedButton = [[FloatingSpeedButton alloc] initWithFrame:initialFrame];
        speedButton.interactionController = currentController;
        updateSpeedButtonUI();
    } else if (speedButton.interactionController != currentController) {
        speedButton.interactionController = currentController;
        [speedButton resetButtonState];
    }

    if (![speedButton isDescendantOfView:keyWindow]) {
        [keyWindow addSubview:speedButton];
        [speedButton loadSavedPosition];
        [speedButton resetFadeTimer];
    }

    [keyWindow bringSubviewToFront:speedButton];
    updateSpeedButtonVisibility();
}

// 提供给跨文件调用的刷新入口：根据当前可见 PlayInteractionVC 重新评估并恢复倍速按钮，
// 用于清屏退出等场景，避免清屏期间 viewDidDisappear 把 dyyyInteractionViewVisible 置 NO 后状态卡住。
void DYYYRefreshFloatSpeedButton(void) {
    void (^applyBlock)(void) = ^{
        AWEPlayInteractionViewController *currentController = (AWEPlayInteractionViewController *)DYYYCurrentSpeedInteractionController();
        DYYYEnsureFloatSpeedButton(currentController);
    };
    if ([NSThread isMainThread]) {
        applyBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), applyBlock);
    }
}

static BOOL DYYYSetPlaybackRateOnTarget(id target, double speed) {
    if (!target || ![target respondsToSelector:@selector(setVideoControllerPlaybackRate:)]) {
        return NO;
    }

    @try {
        [(AWEAwemePlayVideoViewController *)target setVideoControllerPlaybackRate:speed];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

static BOOL DYYYApplyPlaybackSpeed(AWEPlayInteractionViewController *interactionController, double speed) {
    interactionController = DYYYResolveCurrentSpeedInteractionController(interactionController);
    if (!interactionController) {
        return NO;
    }

    Protocol *speedControllerProtocol = NSProtocolFromString(@"AWEFastSpeedControllerProtocol");
    if (speedControllerProtocol && [interactionController respondsToSelector:@selector(controllerByProtocol:)]) {
        @try {
            id speedController = [interactionController controllerByProtocol:speedControllerProtocol];
            if ([speedController respondsToSelector:@selector(playVideoViewController)]) {
                id playVideoViewController = [(AWEPlayInteractionSpeedController *)speedController playVideoViewController];
                if (DYYYSetPlaybackRateOnTarget(playVideoViewController, speed)) {
                    return YES;
                }
            }
        } @catch (NSException *exception) {
        }
    }

    if ([interactionController respondsToSelector:@selector(videoDelegate)] && DYYYSetPlaybackRateOnTarget([interactionController videoDelegate], speed)) {
        return YES;
    }

    UIWindow *window = [DYYYUtils getActiveWindow];
    UIViewController *rootViewController = window.rootViewController;
    while (rootViewController.presentedViewController) {
        rootViewController = rootViewController.presentedViewController;
    }

    UIViewController *bestPlayerViewController = nil;
    CGFloat bestPlayerVisibilityScore = -1.0;
    for (UIViewController *viewController in rootViewController ? findViewControllersInHierarchy(rootViewController) : @[]) {
        if ([viewController isKindOfClass:NSClassFromString(@"AWEAwemePlayVideoViewController")] ||
            [viewController isKindOfClass:NSClassFromString(@"AWEDPlayerFeedPlayerViewController")] ||
            [viewController isKindOfClass:NSClassFromString(@"AWEDPlayerViewController_Merge")]) {
            CGFloat visibilityScore = DYYYViewControllerVisibilityScore(viewController);
            if (visibilityScore > bestPlayerVisibilityScore) {
                bestPlayerVisibilityScore = visibilityScore;
                bestPlayerViewController = viewController;
            }
        }
    }

    return DYYYSetPlaybackRateOnTarget(bestPlayerViewController, speed);
}

static double DYYYConfiguredPlaybackSpeed(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"DYYYEnableFloatSpeedButton"]) {
        return getCurrentSpeed();
    }

    if ([defaults boolForKey:@"DYYYUserAgreementAccepted"]) {
        return DYYYDefaultPlaybackSpeed();
    }
    return 1.0;
}

static BOOL DYYYShouldPrepareDefaultPlaybackSpeedForPlayer(id playerViewController) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults boolForKey:@"DYYYEnableFloatSpeedButton"] || ![defaults boolForKey:@"DYYYAutoRestoreSpeed"]) {
        return NO;
    }

    AWEAwemeModel *targetAweme = DYYYSpeedAwemeFromObject(playerViewController) ?: dyyyCurrentSpeedAweme;
    NSString *awemeIdentifier = DYYYSpeedAwemeIdentifier(targetAweme);
    return awemeIdentifier.length > 0 && ![awemeIdentifier isEqualToString:dyyyLastAutoRestoredSpeedAwemeIdentifier];
}

static double DYYYPreparedPlaybackSpeedForPlayer(id playerViewController) {
    // Auto-restore belongs to aweme transitions; current-video refreshes should keep the selected quick speed.
    if (DYYYShouldPrepareDefaultPlaybackSpeedForPlayer(playerViewController)) {
        return DYYYDefaultPlaybackSpeed();
    }
    return DYYYConfiguredPlaybackSpeed();
}

// 最小范围倍速诊断：仅记录 speed-apply / 全屏横屏进入时的播放器类名，写文件供真机读取
// （frida 不可用、dylib NSLog 不被 oslog 捕获，只能写文件拿证据）
// 性能：文件打开/写入/关闭全部丢到后台串行队列，主线程只做一次字符串拼接；
// 串行队列保证日志顺序与调用顺序一致，时间戳在调用时刻取。
// 门控：设置页"诊断日志"开关（DYYYDiagLog，默认开）——关掉后 DYYY 全部日志零输出：
//   ① 本函数（speed_diag.log 文件行）；② 姊妹函数 DYYYFSDiag（DYYYLongPressPanel.xm，同一文件）；
//   ③ 系统日志 NSLog —— 全部统一走 AwemeHeaders.h 的 DYYYLog 宏，同一开关。
//   ④ 【v62】两级门控：宏在【调用点】判一次（关闭时连拼接都不求值），
//      写盘 block 在【落盘前】再判一次（兜住"关开关时队列里还压着几行"的异步窗口）。
//      ⇒ 开关一关，后续一行都不会再落盘。全工程无裸 NSLog / 无旁路写文件（已 grep 核验）。
//   开关判断放在【宏】最前面 → 关闭时连调用点的 [NSString stringWithFormat:] 都不求值，
//   零拼接、零文件 IO、零开销。
// 【优化】v55~v58 里本接口是"函数"，而 41 处调用写在【调用方主线程】先
//   [NSString stringWithFormat:...] 拼好字符串再传进来 ⇒ 函数体内的开关判断【挡不住拼接】，
//   与上面"关闭时零开销"的承诺不符。现改为变参宏包一层：C 语义保证 if 为假时实参表达式
//   不求值；宏同名（Impl 后缀区分），调用点一行都不用改。
//   注意必须用 (...) + __VA_ARGS__：预处理器只跟踪圆括号，写成单参数宏的话
//   `[NSString stringWithFormat:@"x", a, b]` 里方括号内的逗号会被误当成参数分隔符。
// 【优化】日志目录解析 + 创建只做一次（原先每写一行都重新走一遍 NSFileManager）。
//
// 【v87】目录从 tmp 迁到 Library —— 2026-10-30 实测教训：
//   tmp/DYYY 连同 speed_diag.log 被系统整目录清掉过，导致「日志一条都没有」被误判成
//   「插件没加载」（白查半小时）。tmp 天生就是系统随时可清的空地，日志绝不能放那儿。
//   也**不放 Documents**（老板要求）：Documents 会走 iCloud 备份、也可能被 App 自身的
//   清理逻辑扫到；Library 下才是 App 自己的私有数据区，系统不碰。
//   落点：Library/DYYY/speed_diag.log
static NSString *DYYYSpeedDiagDirectory(void) {
    static NSString *dir = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *lib = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES)
            firstObject];
        if (lib.length == 0) {
            lib = NSTemporaryDirectory();   // 极端兜底，正常走不到
        }
        dir = [lib stringByAppendingPathComponent:@"DYYY"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    });
    return dir;
}

// ============================================================================
// 【v75】日志总开关：唯一真相 DYYYDiagOn()，三层铁门控（详见 AwemeHeaders.h 说明）
//   ① dyyyDiagHardOff —— 设置页点关闭那一刻立刻置 YES，纯内存、零 I/O、零延迟
//   ② defaults DYYYDiagLog —— 每次仍读（外部改库 / 旧版本写入也认）
//   ③ Library/DYYY/diag.state（v87 起在 Library 下，不再放 tmp/Documents）—— 跨进程标记文件，0.3s 缓存
// 为什么不在"只读 defaults"上再加猜：v74 实测关掉后还写了 100 秒，
//   而 slow path 只有一个可能——某个写入方读到的不是我们以为的那份值。
//   所以把状态同时落到"任何进程都能 stat 到"的文件，从根上消除歧义。
// ⚠️ 硬开关一旦置位，只能由 DYYYDiagSetEnabled(YES) 解除（外部改库后需重启抖音）。
// ============================================================================
static volatile BOOL dyyyDiagHardOff = NO;

static void DYYYSpeedDiagImpl(NSString *msg);

static NSString *DYYYDiagMarkerPath(void) {
    return [DYYYSpeedDiagDirectory() stringByAppendingPathComponent:@"diag.state"];
}

// 【v116】跨进程标记检查降本：0.3s 整文件 stringWithContentsOfFile → 1.0s 一次 open/read(1 字节)。
//   原方案每 0.3s 在主线程（DYYYSpeedDiag 的调用方线程）同步读整个小文件并建 NSString；
//   现只需一个 open+read+close，且节流到 1s。开关切换由 DYYYDiagSetEnabled 重置缓存，立即生效。
static NSTimeInterval dyyyDiagMarkerAt = 0;
static BOOL dyyyDiagMarkerOff = NO;

static BOOL DYYYDiagMarkerIsOffNow(void) {
    int fd = open(DYYYDiagMarkerPath().fileSystemRepresentation, O_RDONLY);
    if (fd < 0) {
        return NO;   // 文件不存在 = 未关闭
    }
    char c = 0;
    ssize_t n = read(fd, &c, 1);
    close(fd);
    return (n > 0 && c == '0');
}

extern "C" BOOL DYYYDiagOn(void) {
    if (dyyyDiagHardOff) {
        return NO;
    }
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYDiagLog"]) {
        dyyyDiagHardOff = YES;   // defaults 已关 ⇒ 顺手把硬开关也压上，后续零 defaults 读
        return NO;
    }
    // ③ 跨进程标记：1s 缓存（乐观并发，读的都是同一个小文件，无需加锁）
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - dyyyDiagMarkerAt > 1.0) {
        dyyyDiagMarkerAt = now;
        dyyyDiagMarkerOff = DYYYDiagMarkerIsOffNow();
    }
    return !dyyyDiagMarkerOff;
}

extern "C" void DYYYDiagSetEnabled(BOOL on) {
    // 顺序有讲究：先写标记文件（让别的进程也能立刻看到），再改 defaults，最后动内存开关。
    [[NSString stringWithFormat:@"%d\n", (int)on] writeToFile:DYYYDiagMarkerPath()
                                                    atomically:YES
                                                      encoding:NSUTF8StringEncoding
                                                         error:nil];
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"DYYYDiagLog"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    dyyyDiagHardOff = !on;
    dyyyDiagMarkerAt = 0;   // v116：让下一次 DYYYDiagOn 立刻重读标记，不依赖 1s 缓存过期
}

// 切换开关前落一条"取证行"：这是"关闭"这个事件本身的记录（不是功能日志），所以【故意绕过门控】
// 直接同步写盘 —— 必须绕过的原因：紧接着 DYYYDiagSetEnabled(NO) 会把硬开关压死，
// 若走队列异步写，block 里的复检会把这一行也丢掉，就永远不知道用户几点关的。
// 每行带 pid，能一眼看出是哪台进程写的（v74 排查时就卡在这个歧义上）。
extern "C" void DYYYDiagMarkSwitchChange(BOOL on) {
    @try {
        NSString *line = [NSString stringWithFormat:
            @"%@ [p%d] [diag] 设置页：诊断日志开关 → %@（本行之后不再写盘）\n",
            [NSDate date], (int)getpid(), on ? @"开启" : @"关闭"];
        NSString *path = [DYYYSpeedDiagDirectory() stringByAppendingPathComponent:@"speed_diag.log"];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        } else {
            NSString *old = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            [(old ? [old stringByAppendingString:line] : line) writeToFile:path
                                                               atomically:YES
                                                                 encoding:NSUTF8StringEncoding
                                                                    error:nil];
        }
    } @catch (__unused NSException *e) {}
}

static void DYYYSpeedDiagImpl(NSString *msg);

// ============================================================================
// 【v98】日志轮转：单文件封顶 2MB，超了把旧的滚成 speed_diag.1.log（只保留一份旧档）。
//   为什么现在才加：实测增速约 17KB/小时，一天 ~400KB，正常用半年才到 2MB；
//   但抖音在多 webview / 全屏反排等场景会短时爆发，长期挂着也必须有个上界。
//   为什么这样做：
//     · 不启定时器、不轮询（本项目铁律：event-driven，不做 heartbeat 写盘）；
//       只在真正要写盘那一刻、每 32 行判一次 stat —— 代价可忽略。
//     · 用 stat 而不是 NSFileManager 属性：少一次对象创建，热路径上更省。
//     · 轮转必须是「先删旧档再 rename」，否则 rename 会因目标存在失败，
//       结果是文件无限长大（这类坑在别的项目上踩过）。
//   ⚠️ 轮转本身也在门控之内：关掉日志开关后连这个函数都不会被调到。
// ============================================================================
// 【v116】轮转阈值 2MB→8MB，旧档保留 2 份（speed_diag.2.log 最旧 / .1.log 次旧）：
//   v114 日志 2MB 约 40 分钟滚完一份、只留一份旧档，崩溃前后的证据很容易被下一轮滚掉。
//   代价：每 32 行一次 stat + 轮转时两次 rename，关闭日志开关后完全不执行。
extern "C" void DYYYDiagRotateIfNeeded(NSString *path) {
    @try {
        static volatile int32_t tick = 0;
        if ((__sync_add_and_fetch(&tick, 1) & 31) != 1) {
            return;   // 每 32 行才真判一次
        }
        struct stat st;
        if (stat([path fileSystemRepresentation], &st) != 0) {
            return;    // 文件还不存在，没什么可轮转的
        }
        if (st.st_size < (size_t)(8 * 1024 * 1024)) {
            return;
        }
        NSString *base = [path stringByDeletingPathExtension];
        NSString *old1 = [base stringByAppendingPathExtension:@"1.log"];
        NSString *old2 = [base stringByAppendingPathExtension:@"2.log"];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:old2 error:nil];
        [fm moveItemAtPath:old1 toPath:old2 error:nil];   // 目标不存在时才成功；没有 .1 也无妨
        [fm removeItemAtPath:old1 error:nil];
        [fm moveItemAtPath:path toPath:old1 error:nil];
    } @catch (__unused NSException *e) {}
}

#define DYYYSpeedDiag(...) do { if (DYYYDiagOn()) DYYYSpeedDiagImpl(__VA_ARGS__); } while (0)

// 【v116】高频重复抑制：完全相同的消息 0.8s 内只落盘一次（内存小表，最多 8 条，自旋锁保护）。
//   实测素材：同一秒 [speed-apply]/[speed-done] 连打 2 次、[npv] 暂停检测空信息 3 秒内重复 4 次、
//   [revnext] 双引擎同时打「引擎表/新引擎」两行同内容。这些重复对排查无信息增量，纯烧写盘与磁盘。
//   只压「文本完全一致且相距 <0.8s」，不同文本/带不同数值（rem、try 等）的消息一律不受影响。
#define DYYY_DIAG_DEDUP_SLOTS 8
static NSString *dyyyDiagDedupMsg[DYYY_DIAG_DEDUP_SLOTS];
static NSTimeInterval dyyyDiagDedupAt[DYYY_DIAG_DEDUP_SLOTS];
static volatile int dyyyDiagDedupLock = 0;

static BOOL DYYYDiagShouldDropDuplicate(NSString *msg) {
    if (msg.length == 0) {
        return NO;
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL drop = NO;
    while (__sync_lock_test_and_set(&dyyyDiagDedupLock, 1)) {}
    for (int i = 0; i < DYYY_DIAG_DEDUP_SLOTS; i++) {
        NSString *m = dyyyDiagDedupMsg[i];
        if (m && now - dyyyDiagDedupAt[i] < 0.8 && [m isEqualToString:msg]) {
            drop = YES;
            break;
        }
    }
    if (!drop) {
        int slot = 0;
        for (int i = 0; i < DYYY_DIAG_DEDUP_SLOTS; i++) {
            if (!dyyyDiagDedupMsg[i]) {
                slot = i;
                break;
            }
            if (dyyyDiagDedupAt[i] < dyyyDiagDedupAt[slot]) {
                slot = i;
            }
        }
        dyyyDiagDedupMsg[slot] = [msg copy];
        dyyyDiagDedupAt[slot] = now;
    }
    __sync_lock_release(&dyyyDiagDedupLock);
    return drop;
}

// 【v116】写盘常驻句柄：原先每行 open/seek/write/close 四次 syscall；现在常驻一个 O_APPEND fd +
//   每行一次 stat 校验（文件被轮转/被清掉/被替换时 dev+ino 变化 → 关旧 fd 重开，句柄不会写到
//   已删除的旧 inode 上，清日志后新文件照常生成）。出错退回原「整文件重写」兜底。
static void DYYYDiagWriteLine(NSString *path, NSString *line) {
    static int fd = -1;
    static dev_t fdDev = 0;
    static ino_t fdIno = 0;
    const char *cpath = path.fileSystemRepresentation;
    struct stat pst;
    BOOL exists = (stat(cpath, &pst) == 0);
    if (fd >= 0 && (!exists || pst.st_dev != fdDev || pst.st_ino != fdIno)) {
        close(fd);
        fd = -1;
    }
    if (fd < 0) {
        fd = open(cpath, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd < 0) {
            NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            NSString *combined = existing ? [existing stringByAppendingString:line] : line;
            [combined writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }
        struct stat fst;
        if (fstat(fd, &fst) == 0) {
            fdDev = fst.st_dev;
            fdIno = fst.st_ino;
        }
    }
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    const char *bytes = (const char *)data.bytes;
    size_t len = data.length;
    size_t off = 0;
    while (off < len) {
        ssize_t w = write(fd, bytes + off, len - off);
        if (w <= 0) {
            break;
        }
        off += (size_t)w;
    }
}

static void DYYYSpeedDiagImpl(NSString *msg) {
    // 开关判断已由上面的 DYYYSpeedDiag 宏完成（调用点连同参数拼接一起被短路，
    // 关闭时零字符串拼接、零队列投递）。所以进到这里的调用，必然是"发起那一刻开关是开的"。
    @try {
        if (DYYYDiagShouldDropDuplicate(msg)) {
            return;   // v116：同文本 0.8s 内的重复直接丢，不建时间戳、不投递
        }
        // 【v75】每行带 pid：日志若被别的进程/子进程写也能一眼看出来（v74 排查时就卡在这个歧义上）
        NSString *line = [NSString stringWithFormat:@"%@ [p%d] %@\n", [NSDate date], (int)getpid(), msg];
        static dispatch_queue_t dyyyDiagWriteQueue;
        static dispatch_once_t dyyyDiagOnce;
        dispatch_once(&dyyyDiagOnce, ^{
            dyyyDiagWriteQueue = dispatch_queue_create("com.dyyy.speeddiag", DISPATCH_QUEUE_SERIAL);
        });
        dispatch_async(dyyyDiagWriteQueue, ^{
            // 【v62 门控加固 / v75 换用铁门控】落盘前复检。
            // 必须复检的原因：写盘是异步的，从"投递"到"真正写"之间有一个队列窗口；
            // 老板关掉日志开关的那一刻，此前已投递但还没写的行仍会写进去 ⇒
            // 表现为"开关关了日志还在长"，违背「关闭后所有日志都不写」。
            // v75：复检从"读 defaults"升级为 DYYYDiagOn()（内存硬开关 + defaults + 跨进程标记文件），
            //   三层任一为关即丢弃 ⇒ 关开关后队列里残留的行也绝不会落盘。
            if (!DYYYDiagOn()) {
                return;
            }
            @try {
                NSString *path = [DYYYSpeedDiagDirectory() stringByAppendingPathComponent:@"speed_diag.log"];
                DYYYDiagRotateIfNeeded(path);   // 【v98】超上限滚成 .1/.2.log，防止无上界增长
                DYYYDiagWriteLine(path, line);  // 【v116】常驻 fd + stat 校验，替代每行 open/seek/write/close
            } @catch (__unused NSException *e) {}
        });
    } @catch (__unused NSException *e) {}
}

// 前向声明（定义在下方）：避免全屏/横屏重焊函数反向引用未声明
static void DYYYApplyPreparedPlaybackSpeedToPlayer(id playerViewController);

// 【v58】"当前播放器 VC"精确引用（weak，防悬挂）。
// 为什么需要它：reapply 过去靠"遍历窗口找白名单类"，实测横屏/前台场景常得
//   `[reapply:xxx] players=() handle=0` —— 纯粹空转（这条兜底一次都没焊上过东西）。
// 而抖音每次起播 / 恢复播放都会自己走到
//   AWEAwemePlayVideoViewController / AWEDPlayerFeedPlayerViewController /
//   AWEDPlayerViewController_Merge 的 setIsAutoPlay: / prepareForDisplay，
// 我们也在同一处施速 ⇒ 那一刻的 self 就是"真正在播的那个"。
// 把它记下来，reapply 就能一次到位；__weak 让 VC 释放后自动置 nil，绝不会拿到野指针。
static __weak UIViewController *dyyyCurrentPlayerVC = nil;

static void DYYYRememberCurrentPlayerVC(id vc) {
    // 【优化】__weak 赋值 = objc_storeWeak = 全局弱引用表加锁 + 哈希查找，而本函数挂在
    // 抖音起播流上、被高频调用。绝大多数情况"当前 VC"并没有变 ⇒ 先读比较（同对象直接返回），
    // 省掉这次数以万计的原子写。注意比较的读也要走弱表，但读远轻于写。
    if (dyyyCurrentPlayerVC == vc) {
        return;
    }
    if ([vc isKindOfClass:[UIViewController class]]) {
        dyyyCurrentPlayerVC = (UIViewController *)vc;
    }
}


// ===== 37.5 倍速引擎层探针 + 钳制 =====
// 实证链：AVPlayer.setRate: 0 次调用、原生 setPlaybackRate: 无重置、setVideoControllerPlaybackRate:
// 是空操作；af034f3 已证实 TTVideoEngine.setPlaybackSpeed: 是真实入口之一（req=1.000 重置
// 10 次全被钳回 1.5），但用户实测速率仍回不到 1.5 → 引擎内部还有第二条重置路径绕过该选择器。
// 本版三管齐下：① dump 各引擎类所有含 speed/rate 的方法名；② 自动钩住 TTVideoEngine/
// TTVideoEngineOwnPlayer 上所有单参数数值型 speed setter，全部钳回目标倍速（按真实
// encoding 分派 f/d，arm64 CGFloat=double 混用会读错寄存器）；③ 钩 speed getter，
// 仅在值变化时记 [engine-state]，区分「另一条 setter 路径」vs「引擎内部自行回退」。
typedef struct {
    SEL sel;
    IMP origF; // float 变体原始实现
    IMP origD; // double 变体原始实现
} DYYYEngineSpeedHookEntry;

static DYYYEngineSpeedHookEntry dyyyEngineSpeedSetHooks[16];
static int dyyyEngineSpeedSetHookCount = 0;
static DYYYEngineSpeedHookEntry dyyyEngineSpeedGetHooks[8];
static int dyyyEngineSpeedGetHookCount = 0;

static IMP DYYYEngineHookOrigFor(DYYYEngineSpeedHookEntry *table, int count, SEL sel, BOOL wantDouble) {
    for (int i = 0; i < count; i++) {
        if (sel_isEqual(table[i].sel, sel)) {
            return wantDouble ? table[i].origD : table[i].origF;
        }
    }
    return NULL;
}

static void dyyyEngineSetSpeedThunkF(id self, SEL _cmd, float speed) {
    IMP orig = DYYYEngineHookOrigFor(dyyyEngineSpeedSetHooks, dyyyEngineSpeedSetHookCount, _cmd, NO);
    float out = speed;
    if (DYYYShouldHandleSpeedFeatures() && !dyyyLongPressFastSpeedActive && !dyyyLongPressLockedSpeedActive && speed > 0.01f) {
        double target = DYYYConfiguredPlaybackSpeed();
        if (target > 0.0 && fabs((double)speed - target) > 0.001) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[engine-speed] <%p> %@.%@ req=%.3f -> %.3f", self, NSStringFromClass([self class]), NSStringFromSelector(_cmd), (double)speed, target]);
            out = (float)target;
        }
    }
    if (orig) {
        ((void (*)(id, SEL, float))orig)(self, _cmd, out);
    }
}

static void dyyyEngineSetSpeedThunkD(id self, SEL _cmd, double speed) {
    IMP orig = DYYYEngineHookOrigFor(dyyyEngineSpeedSetHooks, dyyyEngineSpeedSetHookCount, _cmd, YES);
    double out = speed;
    if (DYYYShouldHandleSpeedFeatures() && !dyyyLongPressFastSpeedActive && !dyyyLongPressLockedSpeedActive && speed > 0.01) {
        double target = DYYYConfiguredPlaybackSpeed();
        if (target > 0.0 && fabs(speed - target) > 0.001) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[engine-speed] <%p> %@.%@ req=%.3f -> %.3f", self, NSStringFromClass([self class]), NSStringFromSelector(_cmd), speed, target]);
            out = target;
        }
    }
    if (orig) {
        ((void (*)(id, SEL, double))orig)(self, _cmd, out);
    }
}

// getter 只做状态记录（值变化才写），用于判断引擎真实速率何时回退。
// 性能：getter 会被 UI/播放器高频轮询——热路径只做一次 double 比较，值没变直接返回。
// 【v116】按引擎指针分别记 last：旧版用单个全局 last，双引擎（预加载 1.0 / 在播 1.5）交替轮询时
//   每次读都判成「变化」，日志里 [engine-state] 占了 90%（18905/21121 行）。改为每引擎一槽（8 槽，
//   满了轮转替换）后，同批数据只剩几百行以内，且每引擎的状态回退仍能如实记录。
#define DYYY_ENG_READ_SLOTS 8
typedef struct {
    uintptr_t ptr;
    double value;
} DYYYEngReadSlot;
static DYYYEngReadSlot dyyyEngReadSlots[DYYY_ENG_READ_SLOTS];
static volatile int dyyyEngReadLock = 0;

static void DYYYReportEngineSpeedRead(id self, SEL _cmd, double value) {
    uintptr_t ptr = (uintptr_t)self;
    BOOL changed = YES;
    while (__sync_lock_test_and_set(&dyyyEngReadLock, 1)) {}
    int hit = -1;
    for (int i = 0; i < DYYY_ENG_READ_SLOTS; i++) {
        if (dyyyEngReadSlots[i].ptr == ptr) {
            hit = i;
            break;
        }
    }
    if (hit >= 0) {
        if (fabs(value - dyyyEngReadSlots[hit].value) <= 0.001) {
            changed = NO;
        } else {
            dyyyEngReadSlots[hit].value = value;
        }
    } else {
        static int nextSlot = 0;
        int slot = -1;
        for (int i = 0; i < DYYY_ENG_READ_SLOTS; i++) {
            if (dyyyEngReadSlots[i].ptr == 0) {
                slot = i;
                break;
            }
        }
        if (slot < 0) {
            slot = nextSlot++ % DYYY_ENG_READ_SLOTS;
        }
        dyyyEngReadSlots[slot].ptr = ptr;
        dyyyEngReadSlots[slot].value = value;
    }
    __sync_lock_release(&dyyyEngReadLock);
    if (!changed) {
        return;
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[engine-state] <%p> %@.%@=%.3f", self, NSStringFromClass([self class]), NSStringFromSelector(_cmd), value]);
}

static float dyyyEngineGetSpeedThunkF(id self, SEL _cmd) {
    IMP orig = DYYYEngineHookOrigFor(dyyyEngineSpeedGetHooks, dyyyEngineSpeedGetHookCount, _cmd, NO);
    float v = orig ? ((float (*)(id, SEL))orig)(self, _cmd) : 0.0f;
    DYYYReportEngineSpeedRead(self, _cmd, (double)v);
    return v;
}

static double dyyyEngineGetSpeedThunkD(id self, SEL _cmd) {
    IMP orig = DYYYEngineHookOrigFor(dyyyEngineSpeedGetHooks, dyyyEngineSpeedGetHookCount, _cmd, YES);
    double v = orig ? ((double (*)(id, SEL))orig)(self, _cmd) : 0.0;
    DYYYReportEngineSpeedRead(self, _cmd, v);
    return v;
}

// 引擎上报速率变化回调（player:didChangePlaybackRate: / awePlayer:didChangePlaybackRate:）
// —— 事件驱动兜底：引擎速率被内部路径重置回非目标值时立即重焊，不用轮询。
// 重焊入口优先级（探针实证）：TTVideoEngineOwnPlayer.setPlayerPlaybackSpeed: 是唯一
// 被证实真正驱动内核速率的入口（钳它之后 getter 立刻读到 1.5）；engine 包装层的
// setPlaybackSpeed: 在 37.5 是死方法（钳后 getter 仍读 1.0）。回调的 player 参数就是
// 播放器对象本身，直接对它重焊，不需要全局引用。
static DYYYEngineSpeedHookEntry dyyyEngineRateChangedHooks[4];
static int dyyyEngineRateChangedHookCount = 0;

// 对 target 按 setPlayerPlaybackSpeed: > setPlaybackSpeed: > setPlaybackRate: 优先级
// 施加速率，按真实 encoding 分派 float/double
static void DYYYApplySpeedToObject(id target, double speed) {
    if (!target) {
        return;
    }
    @try {
        SEL sels[3] = {
            NSSelectorFromString(@"setPlayerPlaybackSpeed:"),
            NSSelectorFromString(@"setPlaybackSpeed:"),
            NSSelectorFromString(@"setPlaybackRate:")
        };
        for (int i = 0; i < 3; i++) {
            if (![target respondsToSelector:sels[i]]) {
                continue;
            }
            Method m = class_getInstanceMethod([target class], sels[i]);
            if (!m) {
                continue;
            }
            char *at = method_copyArgumentType(m, 2);
            BOOL isF = at && at[0] == 'f';
            if (at) {
                free(at);
            }
            if (isF) {
                ((void (*)(id, SEL, float))objc_msgSend)(target, sels[i], (float)speed);
            } else {
                ((void (*)(id, SEL, double))objc_msgSend)(target, sels[i], (double)speed);
            }
            DYYYSpeedDiag([NSString stringWithFormat:@"[reapply-via] <%p> %@ %@ -> %.3f", target, NSStringFromClass([target class]), NSStringFromSelector(sels[i]), speed]);
            return;
        }
    } @catch (__unused NSException *e) {}
}

static void DYYYHandleRateChangedReport(id self, id player, double rate, NSString *selName) {
    if (!DYYYShouldHandleSpeedFeatures() || dyyyLongPressFastSpeedActive || dyyyLongPressLockedSpeedActive || rate <= 0.01) {
        return;
    }
    double target = DYYYConfiguredPlaybackSpeed();
    if (target <= 0.0 || fabs(rate - target) <= 0.001) {
        return; // 已是目标速率（含我们钳制后的 1.5 上报），直接放行，防回环
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[rate-changed] <%p> %@ 上报 %.3f，重焊 %.3f", self, selName, rate, target]);
    DYYYApplySpeedToObject(player, target);
    // player 对象三条入口都不响应时，退回 Merge VC 自己的 setPlaybackRate:
    if (player && !([player respondsToSelector:NSSelectorFromString(@"setPlayerPlaybackSpeed:")] ||
                    [player respondsToSelector:NSSelectorFromString(@"setPlaybackSpeed:")] ||
                    [player respondsToSelector:NSSelectorFromString(@"setPlaybackRate:")])) {
        DYYYApplySpeedToObject(self, target);
    }
}

static void dyyyEngineRateChangedThunkF(id self, SEL _cmd, id player, float rate) {
    IMP orig = DYYYEngineHookOrigFor(dyyyEngineRateChangedHooks, dyyyEngineRateChangedHookCount, _cmd, NO);
    if (orig) {
        ((void (*)(id, SEL, id, float))orig)(self, _cmd, player, rate);
    }
    DYYYHandleRateChangedReport(self, player, (double)rate, NSStringFromSelector(_cmd));
}

static void dyyyEngineRateChangedThunkD(id self, SEL _cmd, id player, double rate) {
    IMP orig = DYYYEngineHookOrigFor(dyyyEngineRateChangedHooks, dyyyEngineRateChangedHookCount, _cmd, YES);
    if (orig) {
        ((void (*)(id, SEL, id, double))orig)(self, _cmd, player, rate);
    }
    DYYYHandleRateChangedReport(self, player, rate, NSStringFromSelector(_cmd));
}

static void DYYYProbeEngineSpeedEntry(void) {
    @try {
        // 只列真正装 hook 的类（Internal/Abstrator 实测 class=nil；SpeedController 由 Logos hook 负责）
        NSArray *classNames = @[
            @"TTVideoEngine",
            @"TTVideoEngineOwnPlayer",
            @"AWEDPlayerViewController_Merge"
        ];
        // 【v57 加固①】沿 superclass 链逐层扫。
        // class_copyMethodList() 只列【本类自己】定义的方法 —— 若速率 setter 定义在父类上，
        // 原实现永远扫不到 → 该 setter 漏钩 → 它设的 1.0 会真的生效（1.5 掉一帧）。
        // 去重按 Method 指针：子类未 override 时 class_getInstanceMethod 返回的就是父类 Method，
        // 同一个 Method 二次 MSHookFunction 会把 orig 串成嵌套 trampoline，必须去重。
        NSMutableSet<NSValue *> *dyyyHookedMethods = [NSMutableSet set];
        for (NSString *clsName in classNames) {
            Class cls = NSClassFromString(clsName);
            if (!cls) {
                continue;
            }
            for (Class dyyyCls = cls; dyyyCls && dyyyCls != [NSObject class]; dyyyCls = class_getSuperclass(dyyyCls)) {
            unsigned int count = 0;
            Method *methods = class_copyMethodList(dyyyCls, &count);
            if (!methods) {
                continue;
            }
            for (unsigned int i = 0; i < count; i++) {
                Method m = methods[i];
                SEL s = method_getName(m);
                NSString *name = NSStringFromSelector(s);
                NSString *lower = name.lowercaseString;
                unsigned int nargs = method_getNumberOfArguments(m);
                NSValue *dyyyMethodKey = [NSValue valueWithPointer:m];

                // ① 速率 setter 白名单：只钳这三个真实速率入口（探针实证），
                //    严禁用 containsString("speed") 泛匹配——setSpeedModeStartNewTimestamp:
                //    / setSpeedStartTimestamp: 这类时间戳 setter 会被误钳成 1.5 破坏抖音计时。
                //    ⚠️ setter 返回 void('v')，不能用返回值过滤——上上版就是这里写错导致全部漏钩。
                if (nargs == 3 && dyyyEngineSpeedSetHookCount < 16 &&
                    ([lower isEqualToString:@"setplaybackspeed:"] ||
                     [lower isEqualToString:@"setplayerplaybackspeed:"] ||
                     [lower isEqualToString:@"setplaybackrate:"])) {
                    if ([dyyyHookedMethods containsObject:dyyyMethodKey]) {
                        continue;
                    }
                    char *argType = method_copyArgumentType(m, 2);
                    char arg0 = argType ? argType[0] : 0;
                    if (argType) {
                        free(argType);
                    }
                    if (arg0 != 'f' && arg0 != 'd') {
                        continue; // 参数非浮点（BOOL/int/对象）一律不碰
                    }
                    [dyyyHookedMethods addObject:dyyyMethodKey];
                    BOOL isFloat = arg0 == 'f';
                    DYYYEngineSpeedHookEntry entry = {s, NULL, NULL};
                    if (isFloat) {
                        MSHookMessageEx(dyyyCls, s, (IMP)dyyyEngineSetSpeedThunkF, &entry.origF);
                    } else {
                        MSHookMessageEx(dyyyCls, s, (IMP)dyyyEngineSetSpeedThunkD, &entry.origD);
                    }
                    dyyyEngineSpeedSetHooks[dyyyEngineSpeedSetHookCount++] = entry;
                    DYYYSpeedDiag([NSString stringWithFormat:@"[probe] 钳 %@ %@ (%s)", NSStringFromClass(dyyyCls), name, isFloat ? "float" : "double"]);
                }
                // ② 速率变化回调：事件驱动兜底（参数含 f/d 才钩）
                else if ([lower containsString:@"didchangeplaybackrate"] && nargs == 4 && dyyyEngineRateChangedHookCount < 4) {
                    if ([dyyyHookedMethods containsObject:dyyyMethodKey]) {
                        continue;
                    }
                    char *argType = method_copyArgumentType(m, 3); // 0=self 1=_cmd 2=player 3=rate
                    BOOL isFloat = argType && argType[0] == 'f';
                    BOOL isDouble = argType && argType[0] == 'd';
                    if (argType) {
                        free(argType);
                    }
                    if (!isFloat && !isDouble) {
                        continue;
                    }
                    [dyyyHookedMethods addObject:dyyyMethodKey];
                    DYYYEngineSpeedHookEntry entry = {s, NULL, NULL};
                    if (isFloat) {
                        MSHookMessageEx(dyyyCls, s, (IMP)dyyyEngineRateChangedThunkF, &entry.origF);
                    } else {
                        MSHookMessageEx(dyyyCls, s, (IMP)dyyyEngineRateChangedThunkD, &entry.origD);
                    }
                    dyyyEngineRateChangedHooks[dyyyEngineRateChangedHookCount++] = entry;
                    DYYYSpeedDiag([NSString stringWithFormat:@"[probe] 监变化 %@ %@", NSStringFromClass(dyyyCls), name]);
                }
                // ③ 速率 getter 白名单：只看真实播放速率，避免网络速率等统计量刷屏
                else if (nargs == 2 && dyyyEngineSpeedGetHookCount < 8 &&
                         ([lower isEqualToString:@"playbackspeed"] || [lower isEqualToString:@"getplayspeed"] ||
                          [lower isEqualToString:@"currentrate"] || [lower isEqualToString:@"playbackrate"])) {
                    if ([dyyyHookedMethods containsObject:dyyyMethodKey]) {
                        continue;
                    }
                    char *retType = method_copyReturnType(m);
                    char ret0 = retType ? retType[0] : 0;
                    if (retType) {
                        free(retType);
                    }
                    if (ret0 != 'f' && ret0 != 'd') {
                        continue;
                    }
                    [dyyyHookedMethods addObject:dyyyMethodKey];
                    DYYYEngineSpeedHookEntry entry = {s, NULL, NULL};
                    if (ret0 == 'f') {
                        MSHookMessageEx(dyyyCls, s, (IMP)dyyyEngineGetSpeedThunkF, &entry.origF);
                    } else {
                        MSHookMessageEx(dyyyCls, s, (IMP)dyyyEngineGetSpeedThunkD, &entry.origD);
                    }
                    dyyyEngineSpeedGetHooks[dyyyEngineSpeedGetHookCount++] = entry;
                    DYYYSpeedDiag([NSString stringWithFormat:@"[probe] 监 %@ %@ (%s)", NSStringFromClass(dyyyCls), name, ret0 == 'f' ? "float" : "double"]);
                }
            }
            free(methods);
            }
        }
    } @catch (__unused NSException *e) {
        DYYYSpeedDiag(@"[probe] exception");
    }
}

// 进全屏/横屏时，按已知三个播放器类在视图层级里找当前播放器并把默认倍速重新焊上（幂等）
static void DYYYReapplySpeedToCurrentPlayer(NSString *context) {
    if (!DYYYShouldHandleSpeedFeatures()) {
        return;
    }
    // 重入守卫：setVideoControllerPlaybackRate: 若间接触发 viewDidAppear 重入本函数会死循环
    static BOOL dyyyReapplyingSpeed = NO;
    if (dyyyReapplyingSpeed) {
        return;
    }
    dyyyReapplyingSpeed = YES;

    // 【v58】精确命中，不再盲遍历。
    // v56 曾是"全窗口全树遍历 + 能力探针"，v57 回退成"活动窗口 presented 上溯"，
    // 两者实测都常得 `players=() handle=0`（空转，一次也没焊上东西）——遍历这条路是空集。
    // 现在直接用 dyyyCurrentPlayerVC：它由 setIsAutoPlay: / prepareForDisplay 里
    // 抖音自己的起播流程（我们已挂在那里施速）实时写入，拿到的就是"真正在播的那个 VC"。
    UIViewController *hot = dyyyCurrentPlayerVC;
    if (hot && hot.isViewLoaded) {
        DYYYApplyPreparedPlaybackSpeedToPlayer(hot);
        DYYYSpeedDiag([NSString stringWithFormat:@"[reapply:%@] 精确命中 %@（缓存）", context, NSStringFromClass([hot class])]);
    } else {
        // 缓存失效（VC 尚未起播过 / 已被释放）——明确记一笔，不再假遍历冒充实命中。
        DYYYSpeedDiag([NSString stringWithFormat:@"[reapply:%@] 无缓存目标（尚未捕获到播放器 VC）", context]);
    }
    dyyyReapplyingSpeed = NO;
}

// 【v63 诊断】起播施速次数。
// 每一次「新视频上岗」都会经过 DYYYApplyPreparedPlaybackSpeedToPlayer（抖音 setIsAutoPlay: /
// prepareForDisplay 起播流必到），所以这个计数就是"已经换过多少条"的可靠代理指标。
// 用途：end-of-video 时记一次值，2.5s 后再看有没有涨 —— 没涨 = 没自动切（老板报的反向全屏问题）。
// 只在开着 1.5 倍速时有效（那正是老板的常开配置），诊断记录里会带 rev/cur 一起看。
static NSUInteger gDYYYApplySpeedCount = 0;

static void DYYYApplyPreparedPlaybackSpeedToPlayer(id playerViewController) {
    if (!DYYYShouldHandleSpeedFeatures() || !playerViewController || dyyyLongPressFastSpeedActive || dyyyLongPressLockedSpeedActive) {
        return;
    }
    gDYYYApplySpeedCount++;

    // 【v58】记下"真正在播的那个 VC"，供 reapply 精确命中（见 dyyyCurrentPlayerVC 的注释）。
    // 本函数被抖音起播流（setIsAutoPlay: / prepareForDisplay）频繁调到，缓存在这里永远新鲜。
    DYYYRememberCurrentPlayerVC(playerViewController);

    // 【优化】原先用 `static BOOL + if` 做一次性：非线程安全，两个线程同时首入会把
    // DYYYProbeEngineSpeedEntry 跑两遍（重复 MSHookFunction 会叠加 trampoline）。改 dispatch_once。
    static dispatch_once_t dyyySpeedDiagOnceToken;
    dispatch_once(&dyyySpeedDiagOnceToken, ^{
        DYYYSpeedDiag([NSString stringWithFormat:@"[diag] nativeSpeedClass=%d merge=%d avplayer=%d target=%.3f",
            NSClassFromString(@"AWEDPlayerSpeedController") != nil,
            NSClassFromString(@"AWEDPlayerViewController_Merge") != nil,
            NSClassFromString(@"AVPlayer") != nil,
            DYYYConfiguredPlaybackSpeed()]);
        // 引擎层探针：dump 速率相关方法 + 安装 TTVideoEngine.setPlaybackSpeed: 钳制（仅一次）
        DYYYProbeEngineSpeedEntry();

        // 【v57 加固③】前后台复核（仅装一次，事件驱动、零轮询）：
        // 切出去再回来时，抖音可能按"重新起播"把速率重置回 1.0；激活通知本身不保证落在主线程，
        // 所以 queue 指定主队列。reapply 是幂等的，重复施速无害。
        static id dyyySpeedBecomeActiveToken = nil;
        if (!dyyySpeedBecomeActiveToken) {
            dyyySpeedBecomeActiveToken = [[NSNotificationCenter defaultCenter]
                addObserverForName:UIApplicationDidBecomeActiveNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(__unused NSNotification *note) {
                DYYYReapplySpeedToCurrentPlayer(@"foreground");
            }];
            DYYYSpeedDiag(@"[speed-guard] 前后台复核观察者已装（DidBecomeActive）");
        }
    });

    double speed = DYYYPreparedPlaybackSpeedForPlayer(playerViewController);
    DYYYSpeedDiag([NSString stringWithFormat:@"[speed-apply] %@ speed=%.3f lp=%d lock=%d", NSStringFromClass([playerViewController class]), speed, dyyyLongPressFastSpeedActive, dyyyLongPressLockedSpeedActive]);
    void (^applyBlock)(void) = ^{
      BOOL ok = DYYYSetPlaybackRateOnTarget(playerViewController, speed);
      DYYYSpeedDiag([NSString stringWithFormat:@"[speed-done] %@ rate=%.3f applied=%d", NSStringFromClass([playerViewController class]), speed, ok]);
    };
    if ([NSThread isMainThread]) {
        applyBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), applyBlock);
    }
}

static void DYYYBindAndApplyCurrentPlaybackSpeed(void) {
    if (!DYYYShouldHandleSpeedFeatures() || dyyyLongPressFastSpeedActive || dyyyLongPressLockedSpeedActive) {
        return;
    }

    AWEAwemeModel *targetAweme = dyyyCurrentSpeedAweme;
    AWEPlayInteractionViewController *currentController = DYYYResolveSpeedInteractionController(nil, targetAweme, targetAweme == nil);
    if (!currentController) {
        return;
    }

    DYYYEnsureFloatSpeedButton(currentController);
    DYYYApplyPlaybackSpeed(currentController, DYYYConfiguredPlaybackSpeed());
}

static void DYYYScheduleConfiguredPlaybackSpeedRestoreAfterDelay(NSTimeInterval delay) {
    dispatch_block_t restoreBlock = ^{
      DYYYBindAndApplyCurrentPlaybackSpeed();
    };
    if (delay <= 0.0) {
        dispatch_async(dispatch_get_main_queue(), restoreBlock);
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), restoreBlock);
    }
}

static void DYYYScheduleConfiguredPlaybackSpeedRestore(void) {
    DYYYScheduleConfiguredPlaybackSpeedRestoreAfterDelay(0.0);
    DYYYScheduleConfiguredPlaybackSpeedRestoreAfterDelay(0.2);
}

static void DYYYEndLockedLongPressSpeedAndRestoreIfNeeded(void) {
    if (!dyyyLongPressLockedSpeedActive) {
        return;
    }
    dyyyLongPressLockedSpeedActive = NO;
    DYYYScheduleConfiguredPlaybackSpeedRestore();
}

// 前置声明：这两个的真身定义在文件后段（[eov]/AutoPlay 区块），这里先用
static UIInterfaceOrientation DYYYDiagInterfaceOrientation(void);
extern BOOL gDYYYFSReverseActive;

static void DYYYHandleCurrentSpeedAwemeChanged(id aweme) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
          DYYYHandleCurrentSpeedAwemeChanged(aweme);
        });
        return;
    }

    Class awemeClass = NSClassFromString(@"AWEAwemeModel");
    if (awemeClass && [aweme isKindOfClass:awemeClass]) {
        dyyyCurrentSpeedAweme = (AWEAwemeModel *)aweme;
    }

    // ===== 【v68】重播探针 =====
    // 【历史】这里原本挂了一个「起播 id=…（新视频 / 重播本条）」探针，已删除。
    // 原因：它依赖 dyyyCurrentSpeedAweme，而后者只在竖屏 feed 容器
    // （AWEFeedContainerViewController -aweme:currentIndexDidChange:）里更新；
    // 横屏 feed 走 AWEDPlayerFeedPlayerViewController 那一套，根本不经过这里，
    // 实测在横屏场景命中 0 次。横屏与竖屏是两套独立的容器/回调链，别拿竖屏锚点做横屏诊断。

    if (!DYYYShouldHandleSpeedFeatures()) {
        return;
    }

    DYYYClearLongPressSpeedState();
    DYYYRestoreFloatSpeedButtonForAwemeIfNeeded(dyyyCurrentSpeedAweme);

    DYYYBindAndApplyCurrentPlaybackSpeed();
    DYYYScheduleConfiguredPlaybackSpeedRestore();
}

@interface AWEFeedProgressSlider (DYYYProgressLabel)
- (NSString *)dyyy_formatTimeFromSeconds:(CGFloat)seconds;
- (CGFloat)dyyy_modelDurationInSeconds;
- (CGFloat)dyyy_scheduleVerticalOffset;
- (void)dyyy_removeScheduleLabels;
- (void)dyyy_updateScheduleLabelsWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration;
@end

@interface AWEPlayInteractionProgressController (DYYYProgressLabel)
- (void)dyyy_syncScheduleLabelsWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration;
@end

@interface AWEDProgressCoreContainer (DYYYProgressLabel)
- (void)dyyy_syncScheduleLabelsWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration;
@end

@interface UIView (DYYYProgressLabelLegacy)
- (void)dyyy_updateScheduleLabelsLegacyWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration model:(id)model;
@end

@implementation UIView (DYYYProgressLabelLegacy)

- (NSString *)dyyy_legacyFormatTimeFromSeconds:(CGFloat)seconds {
    CGFloat safeSeconds = seconds;
    if (safeSeconds < 0) {
        safeSeconds = 0;
    }

    NSInteger total = (NSInteger)floor(safeSeconds);
    NSInteger hours = total / 3600;
    NSInteger minutes = (total % 3600) / 60;
    NSInteger secs = total % 60;

    if (hours > 0) {
        return [NSString stringWithFormat:@"%02ld:%02ld:%02ld", (long)hours, (long)minutes, (long)secs];
    }
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)minutes, (long)secs];
}

- (CGFloat)dyyy_legacyScheduleVerticalOffset {
    CGFloat verticalOffset = -12.5;
    NSString *offsetValueString = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYTimelineVerticalPosition"];
    if (offsetValueString.length > 0) {
        CGFloat configuredOffset = [offsetValueString floatValue];
        if (configuredOffset != 0) {
            verticalOffset = configuredOffset;
        }
    }
    return verticalOffset;
}

- (CGFloat)dyyy_legacyModelDurationInSeconds:(id)model {
    if (!model || ![model respondsToSelector:@selector(videoDuration)]) {
        return 0;
    }

    CGFloat videoDurationMs = [[model valueForKey:@"videoDuration"] doubleValue];
    if (videoDurationMs <= 0) {
        return 0;
    }
    return videoDurationMs / 1000.0;
}

- (void)dyyy_updateScheduleLabelsLegacyWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration model:(id)model {
    if (!DYYYGetBool(@"DYYYShowScheduleDisplay")) {
        UIView *parentView = self.superview;
        if (parentView) {
            [[parentView viewWithTag:10001] removeFromSuperview];
            [[parentView viewWithTag:10002] removeFromSuperview];
        }
        return;
    }

    if (![NSThread isMainThread]) {
        __weak __typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
          [weakSelf dyyy_updateScheduleLabelsLegacyWithCurrentTime:currentTime totalDuration:totalDuration model:model];
        });
        return;
    }

    UIView *parentView = self.superview;
    if (!parentView) {
        return;
    }
    [parentView layoutIfNeeded];
    [self layoutIfNeeded];

    NSString *scheduleStyle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYScheduleStyle"];
    BOOL showRightRemainingTime = [scheduleStyle isEqualToString:@"进度条右侧剩余"];
    BOOL showRightCompleteTime = [scheduleStyle isEqualToString:@"进度条右侧完整"];
    BOOL showLeftRemainingTime = [scheduleStyle isEqualToString:@"进度条左侧剩余"];
    BOOL showLeftCompleteTime = [scheduleStyle isEqualToString:@"进度条左侧完整"];

    BOOL shouldShowLeftLabel = !showRightRemainingTime && !showRightCompleteTime;
    BOOL shouldShowRightLabel = !showLeftRemainingTime && !showLeftCompleteTime;

    CGFloat modelDuration = [self dyyy_legacyModelDurationInSeconds:model];
    CGFloat effectiveTotalDuration = totalDuration > 0 ? totalDuration : modelDuration;
    if (effectiveTotalDuration < 0) {
        effectiveTotalDuration = 0;
    }

    CGFloat effectiveCurrentTime = currentTime;
    if (effectiveCurrentTime < 0) {
        effectiveCurrentTime = 0;
    }
    if (effectiveTotalDuration > 0 && effectiveCurrentTime > effectiveTotalDuration) {
        effectiveCurrentTime = effectiveTotalDuration;
    }

    CGRect sliderFrameInParent = [self convertRect:self.bounds toView:parentView];
    if (CGRectGetWidth(sliderFrameInParent) <= 1.0 || CGRectGetHeight(sliderFrameInParent) <= 1.0) {
        return;
    }
    CGFloat labelYPosition = CGRectGetMinY(sliderFrameInParent) + [self dyyy_legacyScheduleVerticalOffset];
    CGFloat labelHeight = 15.0;
    UIFont *labelFont = [UIFont systemFontOfSize:8];
    NSString *labelColorHex = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYProgressLabelColor"];

    UILabel *leftLabel = (UILabel *)[parentView viewWithTag:10001];
    if (leftLabel && ![leftLabel isKindOfClass:[UILabel class]]) {
        [leftLabel removeFromSuperview];
        leftLabel = nil;
    }

    if (shouldShowLeftLabel) {
        if (!leftLabel) {
            leftLabel = [[UILabel alloc] init];
            leftLabel.backgroundColor = [UIColor clearColor];
            leftLabel.tag = 10001;
            [parentView addSubview:leftLabel];
        }
        leftLabel.font = labelFont;

        NSString *newLeftText = nil;
        if (showLeftRemainingTime) {
            newLeftText = [self dyyy_legacyFormatTimeFromSeconds:MAX(effectiveTotalDuration - effectiveCurrentTime, 0)];
        } else if (showLeftCompleteTime) {
            newLeftText = [NSString stringWithFormat:@"%@/%@", [self dyyy_legacyFormatTimeFromSeconds:effectiveCurrentTime], [self dyyy_legacyFormatTimeFromSeconds:effectiveTotalDuration]];
        } else {
            newLeftText = [self dyyy_legacyFormatTimeFromSeconds:effectiveCurrentTime];
        }

        if (![leftLabel.text isEqualToString:newLeftText]) {
            leftLabel.text = newLeftText;
        }
        [leftLabel sizeToFit];
        leftLabel.frame = CGRectMake(CGRectGetMinX(sliderFrameInParent), labelYPosition, CGRectGetWidth(leftLabel.bounds), labelHeight);
        [DYYYUtils applyColorSettingsToLabel:leftLabel colorHexString:labelColorHex];
    } else {
        [leftLabel removeFromSuperview];
    }

    UILabel *rightLabel = (UILabel *)[parentView viewWithTag:10002];
    if (rightLabel && ![rightLabel isKindOfClass:[UILabel class]]) {
        [rightLabel removeFromSuperview];
        rightLabel = nil;
    }

    if (shouldShowRightLabel) {
        if (!rightLabel) {
            rightLabel = [[UILabel alloc] init];
            rightLabel.backgroundColor = [UIColor clearColor];
            rightLabel.tag = 10002;
            [parentView addSubview:rightLabel];
        }
        rightLabel.font = labelFont;

        NSString *newRightText = nil;
        if (showRightRemainingTime) {
            newRightText = [self dyyy_legacyFormatTimeFromSeconds:MAX(effectiveTotalDuration - effectiveCurrentTime, 0)];
        } else if (showRightCompleteTime) {
            newRightText = [NSString stringWithFormat:@"%@/%@", [self dyyy_legacyFormatTimeFromSeconds:effectiveCurrentTime], [self dyyy_legacyFormatTimeFromSeconds:effectiveTotalDuration]];
        } else {
            newRightText = [self dyyy_legacyFormatTimeFromSeconds:effectiveTotalDuration];
        }

        if (![rightLabel.text isEqualToString:newRightText]) {
            rightLabel.text = newRightText;
        }
        [rightLabel sizeToFit];
        CGFloat rightLabelX = MAX(CGRectGetMaxX(sliderFrameInParent) - CGRectGetWidth(rightLabel.bounds), CGRectGetMinX(sliderFrameInParent));
        rightLabel.frame = CGRectMake(rightLabelX, labelYPosition, CGRectGetWidth(rightLabel.bounds), labelHeight);
        [DYYYUtils applyColorSettingsToLabel:rightLabel colorHexString:labelColorHex];
    } else {
        [rightLabel removeFromSuperview];
    }
}

@end

// 关闭不可见水印
%hook AWEHPChannelInvisibleWaterMarkModel

- (BOOL)isEnter {
    return NO;
}

- (BOOL)isAppear {
    return NO;
}

%end

// 长按复制个人简介
%hook AWEProfileMentionLabel

- (void)layoutSubviews {
    %orig;

    if (!DYYYGetBool(@"DYYYBioCopyText")) {
        return;
    }

    BOOL hasLongPressGesture = NO;
    for (UIGestureRecognizer *gesture in self.gestureRecognizers) {
        if ([gesture isKindOfClass:[UILongPressGestureRecognizer class]]) {
            hasLongPressGesture = YES;
            break;
        }
    }

    if (!hasLongPressGesture) {
        UILongPressGestureRecognizer *longPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        longPressGesture.minimumPressDuration = 0.5;
        [self addGestureRecognizer:longPressGesture];
        self.userInteractionEnabled = YES;
    }
}

%new
- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        NSString *bioText = self.text;
        if (bioText && bioText.length > 0) {
            [[UIPasteboard generalPasteboard] setString:bioText];
            [DYYYToast showSuccessToastWithMessage:@"个人简介已复制"];
        }
    }
}

%end

// 抖音 39.1.0 访问他人主页时会由详情组件直接上传访客记录
%hook AWEProfileUserDetailComponent

- (void)reportUserDetailVisitIfNeeded:(id)user {
    if (DYYYGetBool(@"DYYYDisableProfileVisitRecordUpload")) {
        return;
    }

    %orig;
}

%end

// 兼容旧版访客记录上传路径
%hook AWEProfileRecordHelper

+ (void)postProfileRecordWithParams:(id)params completionBlock:(id)completionBlock {
    if (DYYYGetBool(@"DYYYDisableProfileVisitRecordUpload")) {
        return;
    }

    %orig;
}

%end

@interface AWENowPlayingInfoCenter : NSObject
@property(nonatomic, weak) id playingPlayer;
@end

@interface MPNowPlayingInfoCenter : NSObject
@property(nonatomic, copy) NSDictionary *nowPlayingInfo;
@property(nonatomic, assign) NSInteger playbackState;
+ (instancetype)defaultCenter;
@end

// 探针用最小接口声明（不 import MediaPlayer 头，避免和上面的 stub 重复声明冲突）
@interface MPRemoteCommand : NSObject
- (void)addTarget:(id)target action:(SEL)action;
- (void)addTargetWithHandler:(id)handler;
- (void)removeTarget:(id)target action:(SEL)action;
@end

@interface MPRemoteCommandCenter : NSObject
+ (instancetype)sharedCommandCenter;
@end

// 【已移除】原「信息流不显示播放信息」开关（DYYYDisableFeedNowPlayingInfo）全部代码：
// 它会主动把系统 nowPlayingInfo 清成 nil，与「暂停后保留控制中心控件」目标相反，
// 且实测就是导致卡片挂不上的干扰源之一。整块删除，不再保留任何分支。

// ===== 后台保留控制中心播放控件（把抖音当音乐 App 用）=====
// 实测根因（探针版日志，对照组在手）：抖音在【退后台瞬间】自己主动"收摊"——
//   ① AWENowPlayingInfoCenter setPlayingPlayer:(nil)   放弃"正在播放"身份
//   ② AWENowPlayingInfoCenter setNowPlayingInfo:(nil)  清空抖音侧信息
//   ③ MPNowPlayingInfoCenter  setNowPlayingInfo:(nil)  清空系统侧 → 卡片被系统撤走
//   ④ MPRemoteCommand setEnabled:0 + removeTarget:     摘掉全部远程命令 → 播放按钮消失
// 而【播放态退后台】这一组动作一个都不出现（同一份日志的对照组）→ 所以只有暂停态退后台卡片才掉。
// 会话层排除项：setActive:0 全程零次，根本不是 AVAudioSession 被 deactivate。
//
// 方案：非前台窗口内挡住①~④，让抖音以为一切照旧。第④条是钥匙——只要不让它 removeTarget，
// 抖音自己注册的 play/pause handler 就还挂着，控制中心点播放会直接回调抖音原生逻辑，
// 不需要我们去猜它内部怎么恢复播放（等价于音乐 App "暂停后仍持有控制权"的模型）。
// 回前台/恢复播放即解除托管，一切交还抖音；别的 App 要抢卡片就让它抢（不做抢占仲裁）。
//
// 【v2 补强 → v7 已废除】v2 曾用"暂存信息回写 + 声明 Paused"来补偿，v7 判定它是【污染源】并整块移除：
// 上游源头（setNeedClean / setNeedResign / resignPlayingPlayer / clearNowPlayingInfo / clearCommand /
// removeRemoteCommandTarget / endReceiving）如今已全部 return，卡片根本不再被清，回写纯属多余；
// 而且回写会用旧的暂存信息覆盖系统侧内容、强行把 playbackState 写成 Paused，直接造成
// "控制中心控制的是上一条视频 / 点暂停不暂停"。**不要再恢复任何形式的回写。**
//
// 判据：用 applicationState != Active（Inactive 即命中），**不依赖通知投递时序**——
// block 形式的通知观察者挂 mainQueue 是异步投递，可能晚于抖音的清空动作；
// 而系统在 applicationWillResignActive 回调之前就已经把 state 置成 Inactive，必定命中。
// 托管判据：只要开关开着就全程托管（不再要求"非前台"）。
// 实测教训：抖音是【暂停那一刻、还在前台】就把 nowPlayingInfo 清成 nil 的
//（日志统计：nil 写入 26 次 vs 非空写入 8 次），等退后台才开托管窗口，
// 系统里早就是空的，回天乏术。目标 = 暂停前后控制中心卡片内容保持一致。
// 重入标记：我们自己声明 playbackState 时置位，避免被自己的调用再次触发
static BOOL dyyyNpSelfWrite = NO;

// 【v17 根治】前置声明：定义在下方的横屏区块。用途见 DYYYShouldHoldNowPlaying。
static BOOL DYYYIsLandscapeFullscreenNow(void);

static BOOL DYYYShouldHoldNowPlaying(void) {
    if (!DYYYGetBool(@"DYYYKeepNowPlayingInBackground")) {
        return NO;
    }
    // 【v17 根治·横屏放行】前台横屏全屏期间，整块 NowPlaying 托管一律不生效。
    // 理由（2026-10-16 设备日志实锤）—— 抖音在【本条播完自动切下一条】与【进/出横屏重建播放器】
    // 时走的收摊链与"用户暂停"完全同形。日志同一簇（07:12:33）：
    //   [npv] 暂停检测：setCurrentNowPlayingInfo 空信息（吞掉）
    //   [npv] 拦 setPlayingPlayer:nil            ← 吞掉了"旧播放器下岗"
    //   [npv] 拦 AWENPC setNowPlayingInfo:nil
    //   [npv] Boost 已发 update=1 resign=1       ← 往抖音状态机灌"App 即将退非活跃"
    //   紧跟着 → [fs-rev] 反向全屏：进横屏后翻到另一侧
    // = 我们把抖音自己的播放器交接打断了，表现为"横屏下偶尔不会自动播放下一条"。
    // 横屏全屏时用户正在看画面，控制中心卡片毫无意义 → 放行零代价，
    // 收益是抖音的交接链在横屏下 100% 干净（一次都不被触碰）。
    if (DYYYIsLandscapeFullscreenNow()) {
        return NO;
    }
    return YES;
}

// 运行时取系统当前 nowPlayingInfo 的键数。
// ⚠️ 必须走 NSClassFromString + objc_msgSend，**绝不能写 [MPNowPlayingInfoCenter defaultCenter]**：
// 本工程 Makefile 没链接 MediaPlayer.framework（`%hook` 是动态的所以一直没暴露），
// 一旦静态发消息就会产生未定义符号 `_OBJC_CLASS_$_MPNowPlayingInfoCenter` → 链接失败
// （CI run 35503704907 实测 exit code 2："ld: symbol(s) not found for architecture arm64/arm64e"）。
static NSInteger DYYYCurrentNowPlayingInfoCount(void) {
    Class npc = NSClassFromString(@"MPNowPlayingInfoCenter");
    if (!npc) {
        return 0;
    }
    id center = ((id (*)(id, SEL))objc_msgSend)(npc, NSSelectorFromString(@"defaultCenter"));
    if (!center) {
        return 0;
    }
    id info = ((id (*)(id, SEL))objc_msgSend)(center, NSSelectorFromString(@"nowPlayingInfo"));
    return [info isKindOfClass:[NSDictionary class]] ? (NSInteger)[info count] : 0;
}

// 【v10 关键判定】ApplicationState 有三个值，必须区分 Inactive 与 Background：
//   0 = Active     → 用户在抖音里操作，交接链，必须放行
//   1 = Inactive   → **控制中心/通知中心覆盖在抖音之上**（也包括来电/Siri/切换器预览）。
//                    此刻用户正在【看卡片】，抖音的 resign/doExit 是"前台控制器让位"的正常交接，
//                    **必须放行**，否则卡片刷不出来 —— 这正是老板"打开一次控制中心才接收到
//                    下一条信息 / 第一次点开不上"的嫌疑点。
//   2 = Background → 真正切走（回到桌面），收摊链，此时才拦下保住卡片
// v9 曾把 `st != 0` 当后台 → 把 Inactive 也拦了（等于用户一打开控制中心就把抖音交接掐断）。
// 用运行时取值（NSClassFromString + objc_msgSend），避免 [UIApplication sharedApplication]
// 静态发消息带来的 _OBJC_CLASS_$_UIApplication 链接依赖（本工程未链接 MediaPlayer 的教训）。
static NSInteger DYYYAppStateRaw(void) {
    // 【优化】NSClassFromString 每次都要走"字符串→类"的带锁查找，而本函数是高频调用点
    //（setPlayingPlayer:/setNowPlayingInfo: hook 每次调 1~2 次、Boost 每次调）。
    // UIApplication 在进程生命周期内绝不会卸载，dispatch_once 缓存后后续调用零查找开销。
    static Class dyyyUIApplicationClass = nil;
    static dispatch_once_t dyyyUIAppOnce;
    dispatch_once(&dyyyUIAppOnce, ^{
        dyyyUIApplicationClass = NSClassFromString(@"UIApplication");
    });
    Class cls = dyyyUIApplicationClass;
    if (!cls) {
        return 0;
    }
    id app = ((id (*)(Class, SEL))objc_msgSend)(cls, @selector(sharedApplication));
    if (!app) {
        return 0;
    }
    return ((NSInteger (*)(id, SEL))objc_msgSend)(app, @selector(applicationState));
}

// 判定函数：调用处统一用 `DYYYAppStateRaw() == 2` 表示"真正切走、该收摊了"。

// ===== 【v11】补上"暂停后不拉控制中心就不上"的缺口 =====
// 老板实测（2026-09-20）：暂停后【不切后台、直接把控制中心拉出来】→ 卡片会上；
//   【不拉控制中心】→ 卡片不上。退一次桌面也能上。
//
// 根因（抖音方法表铁证，diag/v10.log 第 309~360 行 dump 出来的）：
//   抖音的 now playing 发布**不是"暂停时"做的，而是由【App 失去活跃 resignActive】驱动** ——
//   AWEAwemeBackgroundPlayModule 方法表里有:
//       appWillResignActiveNotification       ← 收到"即将失去活跃"通知时的处理
//       updateNowPlayingInfoWhenResiginActive ← 在 resignActive 时更新 now playing 信息
//   于是：
//     · 拉控制中心 → App 变 Inactive  → 这条链触发 → 抖音重新组装并发布当前视频信息 → 卡片出现 ✓
//     · 不拉控制中心 → App 一直 Active → 这条链永不触发 → 没有新发布 → 卡片不上 ✗
//     · 退到主界面也能上，同理（Background 之前也经过 resignActive）✓
//
// 对策：暂停那一刻，主动替抖音【补一次 resignActive 事件】，让它自己的原逻辑跑一遍。
//   ⭐ 关键：仍然是**抖音自己**组装并发布（内容一定是当前视频），我们只换触发时机 ——
//     不自造内容、不写系统侧 nowPlayingInfo，因此不违背老板定的"不要拦清空→回写拉锯"原则。
//   ⭐ 前提已具备：AWENowPlayingInfoCenter.setPlayingPlayer:(nil) 一直被我们挡下，
//     抖音内部的播放器引用还在 → 它的 update 仍能组装出完整信息（diag/v10.log 10:44:11 实证：
//     清空 3 秒后抖音仍能发布《翻龙之下九门》cnt=6/7 的完整内容）。
static __weak id dyyyBGPlayModuleInstance = nil;   // AWEAwemeBackgroundPlayModule 实例（hook 里缓存）
static BOOL dyyyNpPublishedSinceBoost = NO;   // Boost 后系统侧是否出现过非空发布（0 次重试的判据）
// 抖音最后一次非空"当前播放信息"副本。仅用于 Boost 兜底【单发】一次——与 v7 被禁的
// "回写拉锯"本质不同：不循环、只在原生发布链确认不动作时发一次、发布内容是暂停瞬间的
// 最新缓存（不会出现"上一条视频"）、rate 按投票补齐。
static NSDictionary *dyyyLastGoodCurrentNPInfo = nil;

// 【v16 根治·切视频识别】"本次疑似暂停"观察窗内，抖音是否又重新填入了【非空】的当前播放信息。
// 用途：区分【真暂停】与【切视频】——
//   切视频：先清空旧信息 → 随后立刻填入新视频信息；
//   真暂停：清空后不再填回（直到用户重新播放）。
// Boost 靠它避免在切视频时误介入抖音状态机（详见 DYYYBoostNowPlayingAfterPause）。
// ⚠️ 定义必须在本变量区（Boost 与 hook 都要用），不能挪到后面的 v12 播放态镜像区。
static BOOL dyyyNpSawNonEmptySinceEmpty = NO;

// 前置声明（实现在下方 v12 播放态镜像区，Boost 兜底单发要用）
static NSInteger DYYYReadDouyinPlayState(void);
static NSDictionary *DYYYRateCorrectedNowPlayingInfo(NSDictionary *info, NSInteger state);
static void DYYYDeclarePlaybackState(NSInteger state);

// 【已移除】v15.4/v15.5 的"自建最小字典"兜底（DYYYBuildMinimalNPInfoFromPlayer）。
// 四轮实机（2026-09-20 16:50~16:54）统计：该函数命中 0 次——v15.3 吞掉空 store 写入后，
// 抖音的 store 再也没被清过，原生链每次暂停都能发布（系统发布 38 次、缓存永远有货），
// 兜底永远走"用抖音缓存信息直发"那条路（命中 8 次），自建这条路彻底成为死代码。

// 主动声明"本 App 继续接收远程控制"——抖音在拉控制中心时自己也会调这一步（实测 19 次）。
// 该方法是幂等的（抖音自己反复调没事），且它内部就是 MRMediaRemoteSetCanBeNowPlayingApplication(1)。
static void DYYYForceBeginReceivingRemoteControlEvents(void) {
    Class cls = NSClassFromString(@"UIApplication");
    if (!cls) {
        return;
    }
    id app = ((id (*)(Class, SEL))objc_msgSend)(cls, @selector(sharedApplication));
    if (!app) {
        return;
    }
    SEL sel = NSSelectorFromString(@"beginReceivingRemoteControlEvents");
    if ([app respondsToSelector:sel]) {
        ((void (*)(id, SEL))objc_msgSend)(app, sel);
    }
}

// 暂停后补一次 resignActive：让抖音把"当前视频 + 暂停态"发布到控制中心，卡片当场挂上，
// 不必等用户去拉控制中心。节流 1.5s，避免抖音那条链被重复触发成抖动。
// 【v15 稳定性】Boost 发出 1.2s 后检查系统侧是否真的出现过非空发布（dyyyNpPublishedSinceBoost，
// 在 MPNowPlayingInfoCenter 非空 setNowPlayingInfo: 时置位）；没落地就绕过节流补一轮
//（有界一次，事件驱动，非常驻轮询）——修"第一次暂停有时上有时不上"。
static void DYYYBoostNowPlayingAfterPause(void) {
    static NSTimeInterval lastBoost = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastBoost < 1.5) {
        DYYYSpeedDiag(@"[npv] Boost 节流跳过");
        return;
    }
    lastBoost = now;

    // ===== 【v58 根治】前台一律不 Boost（老板 2026-10-16 拍板）=====
    // 缺陷根因（实机日志 + 代码对锁，2026-10-16 16:28/16:34 两轮）：
    //   切视频瞬间抖音的状态机会短暂进入【交接态】—— 旧播放器已下岗、新的还没起 ——
    //   此时 backgroundIsPlaying=NO + canPlayForRemoteControl=YES
    //   ⇒ DYYYReadDouyinPlayState() 算出 score<=-2 ⇒ 返回 2（"暂停"）。
    //   同一瞬间 store 也被清空（`模块 store 为空(cnt=0)`）⇒ 观察窗的 sawNonEmpty 也是 0。
    //   于是 v16 的两道门控【一个都不满足】：`sawNonEmpty || vote == 1` 双双为假
    //   ⇒ 这个"切视频交接态"被当成"真暂停" ⇒ 我们主动往抖音模块灌 appWillResignActiveNotification。
    //   而抖音收到 resignActive 会走【重新激活】路径 ⇒ 实机表现正是老板描述的
    //   「不自动切下一条，而是【当前视频从头重播】」。
    // 为什么不能用"双窗口确认"救：前台真暂停与切条交接在信号层【完全同形】（vote 都是 2、
    //   store 都被清空），任何基于单点/短窗的判据都是在赌，赌输就是重播本条。
    // 决策：前台根本不介入 —— 后台才是本功能的主战场（后台暂停/锁屏时接管卡片）。
    //   代价：前台点暂停后卡片不再立即挂到控制中心（拉一下控制中心即可，抖音自己的链会跑）。
    if (DYYYAppStateRaw() == 0) {
        DYYYSpeedDiag(@"[npv] Boost 跳过（前台：严防把「切视频交接态」误判为暂停后重播本条）");
        return;
    }

    dyyyNpPublishedSinceBoost = NO;
    dyyyNpSawNonEmptySinceEmpty = NO;   // 【v16】开观察窗：0.25s 内若抖音填回非空信息 = 切视频
    DYYYSpeedDiag(@"[npv] Boost 触发(暂停检测)");

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        // 【v61】入口门控反映的是"调用那一刻"的 App 状态；0.25s 内用户完全可能已切回前台。
        // 实机日志 2026-10-27 05:07:29 / 05:25:04 出现过
        //   `[npv] Boost 已发 update=1 resign=1 st=0 vote=2`
        // —— st=0 说明执行时已在前台，却仍然注入了 resignActive。这里补一次执行时校验。
        if (DYYYAppStateRaw() == 0) {
            DYYYSpeedDiag(@"[npv] Boost 放弃（执行时已回前台：不注入 resignActive）");
            return;
        }
        if (!DYYYShouldHoldNowPlaying()) {
            return;
        }
        id m = dyyyBGPlayModuleInstance;
        if (!m) {
            return;
        }

        // ===== 【v16 根治】介入抖音状态机之前，必须先确认"这真的是暂停"。 =====
        // 缺陷（v15 及以前）：真正危险的两步 —— updateNowPlayingInfoWhenResiginActive 与
        //   appWillResignActiveNotification（= 抖音"App 即将退到非活跃"的处理入口）——
        //   没有任何校验，而触发条件只是"setCurrentNowPlayingInfo: 收到空信息"。
        //   可抖音【切下一条视频时同样先清空旧信息】→ 被误判为暂停 →
        //   我们主动往它的模块灌"退非活跃"，打断前台 feed 的接力与自动切下一条。
        //   （日志实测：暂停检测 98 次 vs 系统发布 72 次，误判量很大；现象正是"偶尔"失效。）
        // 注意：1.2s 后的"兜底单发"本来就有 vote != 2 的门控，说明作者知道"切视频不能介入"，
        //   只是漏在了这两步上。本版把同一判据前移到介入动作之前。
        // 判据（任一命中即不介入）：
        //   ① 观察窗内抖音已填回非空信息 → 是切视频（新视频已上岗）；
        //   ② 多信号投票明确"在播"(1) → 不是在暂停。
        //   证据不足(0) 时保持原行为，避免真暂停场景漏补卡片。
        NSInteger dyyyBoostVote = DYYYReadDouyinPlayState();
        if (dyyyNpSawNonEmptySinceEmpty || dyyyBoostVote == 1) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[npv] Boost 不介入（%@）sawNonEmpty=%d vote=%ld",
                           dyyyNpSawNonEmptySinceEmpty ? @"切视频：已填回非空信息" : @"仍在播放",
                           (int)dyyyNpSawNonEmptySinceEmpty, (long)dyyyBoostVote]);
            return;
        }

        SEL resignSel = NSSelectorFromString(@"appWillResignActiveNotification");
        SEL updateSel = NSSelectorFromString(@"updateNowPlayingInfoWhenResiginActive");
        // 【v15.2】催发布前先从模块现读一份当前信息缓存。实测（16:04 会话）：抖音填充
        // currentNowPlayingInfo store 不走 setter（全程无一次非空 setCurrentNowPlayingInfo:），
        // 只在清空时走 → 我们的 setter 缓存永远为空、兜底无弹药。getter 读 store 是另一条路。
        SEL getterSel = NSSelectorFromString(@"currentNowPlayingInfo");
        @try {
            if ([m respondsToSelector:getterSel]) {
                NSDictionary *live = ((id (*)(id, SEL))objc_msgSend)(m, getterSel);
                if ([live isKindOfClass:[NSDictionary class]] && live.count > 0) {
                    dyyyLastGoodCurrentNPInfo = live;
                    DYYYSpeedDiag([NSString stringWithFormat:@"[npv] 缓存模块 store cnt=%lu", (unsigned long)live.count]);
                } else {
                    DYYYSpeedDiag(@"[npv] 模块 store 为空(cnt=0)，无缓存可用");
                }
            }
        } @catch (NSException *e) {
            DYYYSpeedDiag(@"[npv] 读模块 store exception");
        }
        @try {
            // ① 先声明继续接收远程控制（拉控制中心时抖音走的第一步）
            DYYYForceBeginReceivingRemoteControlEvents();
            // ② 让抖音重新组装并发布当前视频的 now playing 信息
            //    注：日志显示前台这一步常"发不出去"（抖音内部有闸门），但保留原行为 ——
            //    它不影响抖音的播放交接（交接被 v17 的横屏放行与 setPlayingPlayer 放行保护），
            //    且后台场景确实靠它生效，不做行为改动。
            BOOL didUpdate = [m respondsToSelector:updateSel];
            BOOL didResign = [m respondsToSelector:resignSel];
            if (didUpdate) {
                ((void (*)(id, SEL))objc_msgSend)(m, updateSel);
            }
            if (didResign) {
                ((void (*)(id, SEL))objc_msgSend)(m, resignSel);
            }
            DYYYSpeedDiag([NSString stringWithFormat:@"[npv] Boost 已发 update=%d resign=%d st=%ld vote=%ld",
                           didUpdate, didResign, (long)DYYYAppStateRaw(), (long)dyyyBoostVote]);
        } @catch (NSException *e) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[npv] Boost exception: %@", e.reason ?: @"unknown"]);
        }

        // 1.2s 后确认发布是否落地；没落地先再催一轮原生链，仍无则【单发兜底】
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            // 【v61】同 0.25s 处的道理：1.2s 窗口更长，用户切回前台的概率更大。
            if (DYYYAppStateRaw() == 0) {
                DYYYSpeedDiag(@"[npv] Boost 补轮放弃（已回前台）");
                return;
            }
            if (!DYYYShouldHoldNowPlaying() || dyyyNpPublishedSinceBoost) {
                if (dyyyNpPublishedSinceBoost) {
                    DYYYSpeedDiag(@"[npv] Boost 确认：发布已落地 ✓");
                }
                return;
            }
            // 【v16 根治】补一轮同样是"往抖音模块灌退非活跃"，必须先排除切视频/在播。
            // （这里的判断取代了原先只有最后"兜底单发"才做的门控，语义一致、位置前移。）
            if (dyyyNpSawNonEmptySinceEmpty || DYYYReadDouyinPlayState() == 1) {
                DYYYSpeedDiag([NSString stringWithFormat:@"[npv] Boost 补一轮不介入（%@）sawNonEmpty=%d",
                               dyyyNpSawNonEmptySinceEmpty ? @"切视频：已填回非空信息" : @"仍在播放",
                               (int)dyyyNpSawNonEmptySinceEmpty]);
                return;
            }
            // ① 原生链再催一轮
            @try {
                id m2 = dyyyBGPlayModuleInstance;
                if (m2) {
                    DYYYSpeedDiag(@"[npv] Boost 后 1.2s 未见发布，补一轮");
                    if ([m2 respondsToSelector:updateSel]) {
                        ((void (*)(id, SEL))objc_msgSend)(m2, updateSel);
                    }
                    if ([m2 respondsToSelector:resignSel]) {
                        ((void (*)(id, SEL))objc_msgSend)(m2, resignSel);
                    }
                }
            } @catch (NSException *e) {
                DYYYSpeedDiag([NSString stringWithFormat:@"[npv] Boost 补发 exception: %@", e.reason ?: @"unknown"]);
            }

            // ② 【v15.1】原生链兜底单发。15:54 实测定案：抖音的
            //    updateNowPlayingInfoWhenResiginActive 内部有闸门——不在后台播放模式/没在播
            //    就【自己决定不发布】，前台暂停时怎么催都没用（连续 4 次"已发→未见发布"），
            //    只有"播放中退后台"的原生链才肯发 → 老板手感"非要在后台播放过音频才挂上"。
            //    对策：用抖音自己刚缓存的当前信息单发一次系统侧。与 v7 被禁的"回写拉锯"区别：
            //    只发一次（不循环）、信息是暂停瞬间的最新缓存、仅强证据"已暂停"(投票=2)才动作。
            NSInteger vote = DYYYReadDouyinPlayState();
            if (vote != 2) {
                return;   // 投票非强暂停（切视频/在播）→ 不介入，避免误伤交接
            }
            NSDictionary *cached = dyyyLastGoodCurrentNPInfo;
            if (cached.count == 0) {
                // 缓存仍空 → 最后再试一次模块 getter
                id m3 = dyyyBGPlayModuleInstance;
                SEL gs = NSSelectorFromString(@"currentNowPlayingInfo");
                @try {
                    if (m3 && [m3 respondsToSelector:gs]) {
                        NSDictionary *live = ((id (*)(id, SEL))objc_msgSend)(m3, gs);
                        if ([live isKindOfClass:[NSDictionary class]] && live.count > 0) {
                            cached = live;
                        }
                    }
                } @catch (__unused NSException *e) {
                }
            }
            if (cached.count == 0) {
                DYYYSpeedDiag(@"[npv] 兜底跳过(无缓存信息)");
                return;
            }
            @try {
                Class mpCls = NSClassFromString(@"MPNowPlayingInfoCenter");
                id center = mpCls ? ((id (*)(Class, SEL))objc_msgSend)(mpCls, @selector(defaultCenter)) : nil;
                if (center && [center respondsToSelector:@selector(setNowPlayingInfo:)]) {
                    NSDictionary *fixed = DYYYRateCorrectedNowPlayingInfo(cached, 2);
                    ((void (*)(id, SEL, id))objc_msgSend)(center, @selector(setNowPlayingInfo:), fixed);
                    DYYYDeclarePlaybackState(2);
                    DYYYSpeedDiag(@"[npv] 兜底单发：原生链不发布，用抖音缓存信息直发系统侧(暂停态 rate=0)");
                }
            } @catch (NSException *e) {
                DYYYSpeedDiag([NSString stringWithFormat:@"[npv] 兜底单发 exception: %@", e.reason ?: @"unknown"]);
            }
        });
    });
}

// ===== ❌【v7 已整块移除】"回写/补发"机制（DYYYReassertNowPlayingState + ...Reassert）=====
// 它曾在 v3 扮演"抖音清空后把暂存信息顶回系统"的角色，但那是【下游拉锯】。上游源头
// （setNeedCleanNowPlayingInfo: / setNeedResignPlayingPlayer: / resignPlayingPlayer: /
// clearNowPlayingInfo / clearCommand / removeRemoteCommandTarget / endReceivingRemoteControlEvents）
// 如今已全部 return 掐死，回写不但无用，还是【污染源】，实测三个恶果：
//   ① 每 1 秒最多连排两次、每次强行 setNowPlayingInfo(暂存信息) + setPlaybackState(Paused)，
//      与抖音自身状态机高频打架 → 老板实测"开头点暂停它不会暂停 / 时好时坏"；
//   ② 把【上一份暂存信息】顶回系统（dyyyLastGoodNowPlayingInfo 是全局单份），
//      切到下一条视频后系统侧仍是旧内容 → 控制中心"又是上一条，只播放记录的第一条视频"；
//   ③ 强行把 playbackState 写成 Paused，覆盖抖音真实播放态。
// 老板定的原则："不要拦清空→回写拉锯，要在源头让它 return"。现在源头已 return，回写删除。
//（DYYYStashNowPlayingInfo / dyyyLastGoodNowPlayingInfo 已随本机制一并删除，无任何引用）

// 只保 play/pause/toggle 三条命令（用命令中心实例判等，最可靠）：
// stop/close 必须放行——用户点卡片上的"关闭"是明确要关，不能也被挡住。
static BOOL DYYYIsPreservedPlaybackCommand(id cmd) {
    if (!cmd) {
        return NO;
    }
    Class centerClass = NSClassFromString(@"MPRemoteCommandCenter");
    if (!centerClass) {
        return NO;
    }
    @try {
        id center = ((id (*)(id, SEL))objc_msgSend)(centerClass, @selector(sharedCommandCenter));
        if (!center) {
            return NO;
        }
        id play = ((id (*)(id, SEL))objc_msgSend)(center, NSSelectorFromString(@"playCommand"));
        id pause = ((id (*)(id, SEL))objc_msgSend)(center, NSSelectorFromString(@"pauseCommand"));
        id toggle = ((id (*)(id, SEL))objc_msgSend)(center, NSSelectorFromString(@"togglePlayPauseCommand"));
        return (cmd == play || cmd == pause || cmd == toggle);
    } @catch (__unused NSException *e) {
    }
    return NO;
}

// ===== 【v12】播放态镜像：让控制中心知道"抖音现在到底是播放还是暂停" =====
// 症结（已联网核实，不是猜的）：控制中心那个按钮画的是"暂停键"还是"播放键"，由 nowPlayingInfo
// 里的 MPNowPlayingInfoPropertyPlaybackRate 决定 ——
//   1.0（>0）= 系统认为在播 → 显示【暂停键】；0.0 = 系统知道已暂停 → 显示【播放键】。
// 抖音【从不写这个键】，也从不调 MPNowPlayingInfoCenter.setPlaybackState:
//（本机实测 setPlaybackState: 调用 0 次，日志里 [np2] STATE 一次都没出现）
// → 系统永远当它在播放 → 老板实测"暂停后退到主界面，控制中心显示的是暂停按钮"。
// 对策：内容一个字节都不改，只在【同一次调用内】把正确的 rate 值补进字典副本再交给 %orig。
//   没有异步回写、没有全局暂存、不和其他调用打架 —— 与"不要回写拉锯"的原则不冲突。
// 状态来源：抖音自己的 getter 多信号投票（缺哪个都不影响）：
//   backgroundIsPlaying      = 后台播放模块"当前是否在播"
//   canPauseForRemoteControl = 现在允许暂停 → 说明在播
//   canPlayForRemoteControl  = 现在允许播放 → 说明已暂停
static BOOL dyyyNpRatePatching = NO;   // 重入保护：读 getter 若又触发发布，不二次修正

// 返回：1 = 正在播放，2 = 已暂停，0 = 证据不足（此时绝不改动字典，保持抖音原样）
// 阈值 |score| >= 2 是刻意的"保守档"：证据打架时一律判"不确定"→ 不动作、不产生回归。
static NSInteger DYYYReadDouyinPlayState(void) {
    id m = dyyyBGPlayModuleInstance;
    if (!m) {
        return 0;
    }
    NSInteger score = 0;
    @try {
        SEL s1 = NSSelectorFromString(@"backgroundIsPlaying");
        if ([m respondsToSelector:s1]) {
            score += ((BOOL (*)(id, SEL))objc_msgSend)(m, s1) ? 3 : -3;
        }
        SEL s2 = NSSelectorFromString(@"canPauseForRemoteControl");
        if ([m respondsToSelector:s2]) {
            score += ((BOOL (*)(id, SEL))objc_msgSend)(m, s2) ? 1 : -1;
        }
        SEL s3 = NSSelectorFromString(@"canPlayForRemoteControl");
        if ([m respondsToSelector:s3]) {
            score += ((BOOL (*)(id, SEL))objc_msgSend)(m, s3) ? -1 : 1;
        }
    } @catch (__unused NSException *e) {
        return 0;
    }
    if (score >= 2) {
        return 1;
    }
    if (score <= -2) {
        return 2;
    }
    return 0;
}

// ============================================================
// 【后台播放定时关闭】后台播放中累计到设定时长 → 复用手动定时的确认弹窗退出抖音。
// 规则（老板 2026-12-02 确认）：
//   ① 触发：抖音进后台（锁屏/切 App 都算，统一 DidEnterBackground），且此刻仍在播放
//      （不看"听视频"标志，直接切后台但照样在播的普通视频也能命中）。
//   ② 计时：从进后台那一刻起累计，时长取设置页自定义分钟数（key DYYYAutoCloseMinutes）。
//   ③ 清零：回前台（DidBecomeActive）立即撤销计时；下次进后台从头计，不累计、不续接。
//   ④ 到期：复用 DYYYConfirmCloseView（和手动定时同一个弹窗，带 N 秒倒计时可取消），
//      倒计时结束走它自己的 exit(0)。
// 事件驱动：只有 2 个通知观察者 + 1 个到期单次 timer，无轮询、无写盘。
// 鲁棒性：重复进后台/前台幂等；时长非法值兜底 120 分钟；开关关闭时不启动。
// 【v107】判定收紧过渡态，兼顾"不漏启动"与"不误退"：
//   ① 状态只否"确定前台(0)"，锁屏/切 App 的 Inactive 过渡态不会被误判成回前台；
//   ② 播放只否"确定暂停(2)"；投票 0(读不准) 时最多补判 2 次（4 秒/次），
//      确认在播才起计时、确认暂停就放弃 —— 既补上锁屏那一瞬读不准的漏判，
//      也不会在"真没播放"时误起计时把抖音退掉。
// ============================================================
static NSTimer *dyyyAutoCloseTimer = nil;
static NSTimer *dyyyAutoCloseArmRetryTimer = nil;
static BOOL dyyyAutoCloseRunning = NO;
static int dyyyAutoCloseArmRetryCount = 0;

static void DYYYArmAutoCloseTimer(void);

static void DYYYCancelAutoCloseTimer(void) {
    if (dyyyAutoCloseTimer) {
        [dyyyAutoCloseTimer invalidate];
        dyyyAutoCloseTimer = nil;
    }
    if (dyyyAutoCloseArmRetryTimer) {
        [dyyyAutoCloseArmRetryTimer invalidate];
        dyyyAutoCloseArmRetryTimer = nil;
    }
    dyyyAutoCloseArmRetryCount = 0;
    dyyyAutoCloseRunning = NO;
}

static void DYYYAutoCloseFire(void) {
    [dyyyAutoCloseTimer invalidate];
    dyyyAutoCloseTimer = nil;
    dyyyAutoCloseRunning = NO;
    // 到期再确认一次：仍关闭开关 / 已回前台 / 已确定暂停 → 本次不退出（期间状态可能已变）
    if (!DYYYGetBool(@"DYYYAutoCloseEnabled")) return;
    // 【v107】只有【确定在前台(0)】才放弃——不用 !=2：锁屏/切 App 的过渡瞬间
    //   applicationState 可能是 Inactive(1)，严格比 2 会把这种瞬间误判成"回前台"，白白丢掉本次退出。
    if (DYYYAppStateRaw() == 0) return;
    // 【v107】只有【确定暂停(2)】才放弃。投票 0 表示"读不准"（模块未捕获/交接中），
    //   旧写法要求 ==1 会把读不准当成"没在播"直接吞掉本次退出 ⇒ 表现为到点不退。
    //   这里放宽是安全的：能走到这一步，说明起计时那一刻已确认过在播放。
    if (DYYYReadDouyinPlayState() == 2) return;
    DYYYConfirmCloseView *confirmView = [[DYYYConfirmCloseView alloc]
        initWithTitle:@"后台播放定时关闭"
              message:@"后台播放已达到设定时长，是否关闭抖音？"];
    [confirmView show];
}

// 真正起计时（只在确认"后台 + 在播"之后调用）
static void DYYYArmAutoCloseTimer(void) {
    if (dyyyAutoCloseRunning) return;
    NSInteger minutes = DYYYGetInteger(@"DYYYAutoCloseMinutes");
    if (minutes <= 0) minutes = 120;                 // 非法值兜底
    dyyyAutoCloseRunning = YES;
    // 用 timerWithTimeInterval + CommonModes（和现有定时关闭一致），后台 runloop 切 mode 也能触发
    dyyyAutoCloseTimer = [NSTimer timerWithTimeInterval:(minutes * 60.0)
                                              repeats:NO
                                                block:^(NSTimer *timer) {
        DYYYAutoCloseFire();
    }];
    [[NSRunLoop mainRunLoop] addTimer:dyyyAutoCloseTimer forMode:NSRunLoopCommonModes];
}

// 播放投票读不准时的补判（最多 2 次，间隔 4 秒）。不做轮询，只在真出现模糊态时才补。
static void DYYYAutoCloseArmRetry(void) {
    dyyyAutoCloseArmRetryTimer = nil;
    if (dyyyAutoCloseRunning) return;
    if (!DYYYGetBool(@"DYYYAutoCloseEnabled")) return;
    if (DYYYAppStateRaw() == 0) return;              // 已回前台，放弃
    NSInteger vote = DYYYReadDouyinPlayState();
    if (vote == 1) {                                  // 确认在播 → 起计时
        DYYYArmAutoCloseTimer();
        return;
    }
    if (vote == 2) return;                            // 确认暂停 → 不计时
    if (++dyyyAutoCloseArmRetryCount >= 2) return;    // 补判两次仍读不准 → 放弃
    dyyyAutoCloseArmRetryTimer = [NSTimer timerWithTimeInterval:4.0
                                                        repeats:NO
                                                          block:^(NSTimer *timer) {
        DYYYAutoCloseArmRetry();
    }];
    [[NSRunLoop mainRunLoop] addTimer:dyyyAutoCloseArmRetryTimer forMode:NSRunLoopCommonModes];
}

static void DYYYOnEnterBackgroundForAutoClose(void) {
    if (!DYYYGetBool(@"DYYYAutoCloseEnabled")) return;
    if (dyyyAutoCloseRunning) return;                // 已在计时，幂等
    // 【v107】只要不是"确定在前台(0)"就算进了后台 —— 锁屏 / 切 App / 过渡态全部覆盖
    if (DYYYAppStateRaw() == 0) return;
    NSInteger vote = DYYYReadDouyinPlayState();
    if (vote == 1) {                                 // 确认在播 → 立即起计时
        DYYYArmAutoCloseTimer();
        return;
    }
    if (vote == 2) return;                           // 确认暂停 → 不计时（老板规则：不播放不计时）
    // vote == 0：锁屏/切后台那一瞬模块可能还没交出状态，补判 2 次再决定，避免整轮计时漏启动
    dyyyAutoCloseArmRetryCount = 0;
    DYYYAutoCloseArmRetry();
}

static void DYYYInstallAutoCloseObservers(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *note) {
            DYYYOnEnterBackgroundForAutoClose();
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *note) {
            DYYYCancelAutoCloseTimer();              // 回前台清零
        }];
    });
}

// 只在 rate 的"符号"不对时才改字典（系统只看符号），改动最小、不抖动
static NSDictionary *DYYYRateCorrectedNowPlayingInfo(NSDictionary *info, NSInteger state) {
    if (!info || state == 0) {
        return info;
    }
    BOOL playing = (state == 1);
    id cur = info[@"MPNowPlayingInfoPropertyPlaybackRate"];
    if ([cur isKindOfClass:[NSNumber class]] && (([cur floatValue] > 0.0f) == playing)) {
        return info;   // 已经正确，一个字节都不动
    }
    NSMutableDictionary *d = [info mutableCopy];
    d[@"MPNowPlayingInfoPropertyPlaybackRate"] = @(playing ? 1.0f : 0.0f);
    if (!d[@"MPNowPlayingInfoPropertyDefaultPlaybackRate"]) {
        d[@"MPNowPlayingInfoPropertyDefaultPlaybackRate"] = @(1.0f);
    }
    return d;
}

// 第二条通道：显式声明 playbackState（抖音从不调，本机实测 0 次）
static void DYYYDeclarePlaybackState(NSInteger state) {
    if (state == 0) {
        return;
    }
    Class cls = NSClassFromString(@"MPNowPlayingInfoCenter");
    if (!cls) {
        return;
    }
    @try {
        id center = ((id (*)(Class, SEL))objc_msgSend)(cls, @selector(defaultCenter));
        if (!center) {
            return;
        }
        NSInteger cur = ((NSInteger (*)(id, SEL))objc_msgSend)(center, NSSelectorFromString(@"playbackState"));
        if (cur == state) {
            return;
        }
        dyyyNpSelfWrite = YES;
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(center, NSSelectorFromString(@"setPlaybackState:"), state);
        dyyyNpSelfWrite = NO;
    } @catch (__unused NSException *e) {
        dyyyNpSelfWrite = NO;
    }
}

// 【已移除】AWEAwemeBackgroundPlayModule / AWEFeedBackgroundPlayManager 两个 hook 块：
// 它们只服务于已删除的「信息流不显示播放信息」开关（清空系统 nowPlayingInfo），
// 与保留卡片的目标冲突，整块删除。抖音的播放信息走 AWENowPlayingInfoCenter，
// 下面的托管逻辑直接在那里接管。
%hook AWENowPlayingInfoCenter

// playingPlayer 被置 nil = 抖音主动放弃"正在播放"角色（收摊第①步）→ 托管中吞掉。
// 关键：这一步在【前台点暂停】时同样发生（老板实测：不退界面卡片就没了），
// 所以判据不能要求"非前台"，否则永远晚一步。
- (void)setPlayingPlayer:(id)player {
    if (!player && DYYYShouldHoldNowPlaying()) {
        // 【v17 根治】前台 + 抖音自己报告"仍在播放" → 放行这个 nil。
        // 这是抖音【播放器交接链】的第一步：切下一条 / 进出横屏时它先把旧播放器置 nil，
        // 新播放器随后才上岗。吞掉这个 nil 会让它内部状态停在"旧播放器还在"，
        // 新视频接不上 → 表现就是"偶尔不自动切下一条"。
        // 边界：后台托管照旧（那才是本功能主战场，暂停态退后台卡片不能掉）；
        //      前台真暂停时投票为负（不在播）→ 照拦，卡片保活完全不受影响。
        NSInteger dyyySt = DYYYAppStateRaw();
        NSInteger dyyyVote = DYYYReadDouyinPlayState();
        if (dyyySt == 0 && dyyyVote == 1) {
            DYYYSpeedDiag(@"[npv] 放行 setPlayingPlayer:nil（前台在播=抖音交接链）");
            %orig;
            return;
        }
        DYYYSpeedDiag([NSString stringWithFormat:@"[npv] 拦 setPlayingPlayer:nil st=%ld vote=%ld",
                       (long)dyyySt, (long)dyyyVote]);
        return;
    }
    // 【v16 诊断】非 nil"上岗"同样记录（限流 0.5s）。缺了这条，就无法判断
    // "nil 被我们吞掉之后，抖音的新播放器到底有没有接上来"，
    // 也就无法证伪/证实"吞 nil 会不会掐断切下一条的接力"。
    if (player) {
        static NSTimeInterval dyyyLastSetPlayerLog = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - dyyyLastSetPlayerLog > 0.5) {
            dyyyLastSetPlayerLog = now;
            DYYYSpeedDiag([NSString stringWithFormat:@"[npv] setPlayingPlayer=非nil(%@) st=%ld",
                           NSStringFromClass([player class]), (long)DYYYAppStateRaw()]);
        }
        // 【v57 加固②】新播放器此刻"上岗" = 「每个视频都 1.5」最精准的时机：
        //   比 viewDidAppear 早，比 didChangePlaybackRate 更贴近起播，而且【完全不依赖 VC 树】
        //   ——实测证明横屏里根本找不到独立播放器 VC（候选恒 vis=-1），VC 树这条路是空集。
        // DYYYApplySpeedToObject 内部按 respondsToSelector 依次试
        //   setPlayerPlaybackSpeed: > setPlaybackSpeed: > setPlaybackRate:，
        //   并自动适配 float/double 编码；三条都不响应时直接 return，绝不误伤。
        // 0.3s 限流：setPlayingPlayer: 在交接链里可能连着来好几次，幂等但也别刷日志。
        static NSTimeInterval dyyyLastSetPlayerSpeed = 0;
        if (now - dyyyLastSetPlayerSpeed > 0.3 &&
            DYYYShouldHandleSpeedFeatures() && !dyyyLongPressFastSpeedActive && !dyyyLongPressLockedSpeedActive) {
            dyyyLastSetPlayerSpeed = now;
            DYYYApplySpeedToObject(player, DYYYConfiguredPlaybackSpeed());
        }
    }
    %orig;
}

- (void)setNowPlayingInfo:(id)nowPlayingInfo {
    // 清空抖音侧信息（收摊第②步）→ 托管中吞掉。暂停那一刻就会来，必须挡。
    if (!nowPlayingInfo && DYYYShouldHoldNowPlaying()) {
        DYYYSpeedDiag(@"[npv] 拦 AWENPC setNowPlayingInfo:nil");
        return;
    }

    %orig;
}

// 【v4 定位】resignPlayingPlayer: = "辞去正在播放身份"。
// 【v8】入参有三种，实测分布：Foreground 15 / (nil) 15 / AwemeBackgroundPlayModule 7：
//   AWEPlayVideoForegroundRemoteControlManager ← 前台远程控制管理器
//   AWEAwemeBackgroundPlayModule              ← 后台播放模块
//   (nil)                                     ← 通用清理
// 【v9 定案】不再按"入参类名"分流，改为按【App 前后台】分流，与 doExitBackgroundPlayMode 同一判据：
//   前台 = 用户在抖音里滑视频，抖音走【旧的下岗 → 新的上岗 → 发布新信息】的交接链，必须放行；
//   后台 = 用户退回桌面，抖音走【收摊停播】链，此时才拦。
// 反证：v8 只放行 Foreground、其余照拦，实测（diag/v8.log）滑视频后系统侧 SET info 仍彻底停摆
// （最后一条 10:25:10），说明掐住"后台模块辞职"同样会打断前台交接。
// 另：b8e4fdf 版日志显示拦下 51 次 resignPlayingPlayer 卡片依然照掉 → 拦它既无收益又有害。
- (void)resignPlayingPlayer:(id)player {
    if (DYYYShouldHoldNowPlaying() && DYYYAppStateRaw() == 2) {
        DYYYSpeedDiag(@"[npv] 拦 resignPlayingPlayer(后台)");
        return;
    }
    %orig;
}

// 【v4】removeRemoteCommandTarget = 摘掉远程命令（播放/暂停按钮消失）。托管中不让摘。
- (void)removeRemoteCommandTarget {
    if (DYYYShouldHoldNowPlaying()) {
        return;
    }

    %orig;
}

%end

// 【v4 真凶重点】AWEFeedBackgroundPlayManager 里有两个明确的"清空"方法：
//   clearNowPlayingInfo / clearCommand —— 之前这个 hook 块因服务于已删的"信息流"开关被我整块删掉，
//   结果真凶一直没被盖住。现在按老板思路：记录 + 直接 return，让它永远不主动清空。
%hook AWEFeedBackgroundPlayManager

- (void)clearNowPlayingInfo {
    if (DYYYShouldHoldNowPlaying()) {
        DYYYSpeedDiag(@"[npv] 拦 clearNowPlayingInfo");
        return;
    }

    %orig;
}

- (void)clearCommand {
    if (DYYYShouldHoldNowPlaying()) {
        DYYYSpeedDiag(@"[npv] 拦 clearCommand");
        return;
    }

    %orig;
}

- (void)resetNowPlayingInfo:(id)model {
    if (DYYYShouldHoldNowPlaying()) {
        return;
    }

    %orig;
}

%end

// 【v4 真正的老巢】AWEAwemeBackgroundPlayModule —— dump 出来的方法表显示它才是 Now Playing 中枢：
//   currentNowPlayingInfo / setCurrentNowPlayingInfo:（信息本体）
//   setNeedCleanNowPlayingInfo:（"决定清空"标志位）
//   setNeedResignPlayingPlayer:（"决定辞去播放身份"标志位）
//   doExitBackgroundPlayMode / updateNowPlayingInfoWhenResiginActive（退后台收摊动作）
// 按老板思路：在这些"决定"上直接 return，比在下游拦清空干净得多。
%hook AWEAwemeBackgroundPlayModule

// 内容来源：抖音每次更新"当前播放信息"时暂存一份（比系统的 setNowPlayingInfo: 靠谱，
// 实测系统那条通道抖音根本不走）
- (void)setCurrentNowPlayingInfo:(id)info {
    dyyyBGPlayModuleInstance = self;   // 缓存实例，供"暂停后补 resignActive"调用（v11）
    BOOL isEmpty = (![info isKindOfClass:[NSDictionary class]] || [(NSDictionary *)info count] == 0);
    if (!isEmpty) {
        dyyyLastGoodCurrentNPInfo = info;   // 非空即刷新缓存（Boost 兜底单发用，v15.1）
        dyyyNpSawNonEmptySinceEmpty = YES;  // 【v16】清空后又填回非空 = 切视频，不是暂停
    }
    // 【v11】抖音把"当前播放信息"清空 = 用户暂停了。它的发布链此刻还没跑（要等 resignActive），
    // 我们主动替它补一次，让卡片当场挂上 —— 不必等用户去拉控制中心。
    // 【v15.3】空信息写入【吞掉不落盘】：实测（16:15 重启会话）暂停时 %orig 会把模块 store
    // 清成 cnt=0，Boost 读 getter 无弹药、兜底单发没货 → 重启后第一次暂停必失败
    //（第一次能成功只因播放时退过后台、原生链闸门开过）。"决定清空"(setNeedClean=YES)
    // 已吞，"执行清空"同步吞掉语义才一致；store 保留的正是暂停那一刻的当前视频信息。
    if (isEmpty && DYYYShouldHoldNowPlaying()) {
        DYYYSpeedDiag(@"[npv] 暂停检测：setCurrentNowPlayingInfo 空信息（吞掉，保 store 弹药）");
        DYYYBoostNowPlayingAfterPause();
        return;
    }
    %orig;
}

// "决定清空"：YES 时吞掉 → 抖音永远不会决定清空
// 【v15 稳定性】这里同样是暂停信号（v12 日志证明暂停时必来）——之前 Boost 只挂在
// setCurrentNowPlayingInfo 空信息这一条路上，若抖音某些暂停路径只发标志位不发空信息，
// Boost 就永远不触发 → "第一次暂停有时上有时不上"。两条信号都挂上，节流兜底去重。
- (void)setNeedCleanNowPlayingInfo:(BOOL)value {
    if (value && DYYYShouldHoldNowPlaying()) {
        dyyyBGPlayModuleInstance = self;
        DYYYSpeedDiag(@"[npv] 拦 setNeedClean=YES → Boost");
        DYYYBoostNowPlayingAfterPause();
        return;
    }

    %orig;
}

// "决定辞去播放身份"：YES 时吞掉
- (void)setNeedResignPlayingPlayer:(BOOL)value {
    if (value && DYYYShouldHoldNowPlaying()) {
        DYYYSpeedDiag(@"[npv] 拦 setNeedResign=YES");
        return;
    }

    %orig;
}

// 【v9 关键修正】doExitBackgroundPlayMode：同一条方法、两种语义，必须按前后台区分。
// 之前无差别拦下，把"切视频"这条链一起掐了 —— 铁证（diag/v8.log）：
//   10:25:12 起老板每滑一条视频，抖音必调 doExitBackgroundPlayMode **连中 3 次**，全被我们拦；
//   此后 setCurrentNowPlayingInfo 再没出现过非空值（cnt=0 一路到底）、MPNowPlayingInfoCenter
//   的 SET info 彻底停摆（最后一条 10:25:10）→ 系统侧永远停在那条视频 → 老板实测
//   "滑到下一条，控制中心还是上一个视频的文字、点击没反应"。
// 抖音的滑视频流程是【退出旧视频的后台播放态 → 进入新视频的后台播放态 → 发布新信息】，
// 我们把"退出"拦了，状态机卡住，"进入+发布"就再也不会执行。
// 判定依据（v10 修正）：只有 ApplicationState == Background(2) 才算收摊、才拦；
// Inactive(1) = 控制中心/通知中心覆盖在抖音之上，用户正在看卡片 → 放行（否则卡片刷不出来）。
- (void)doExitBackgroundPlayMode {
    NSInteger st = DYYYAppStateRaw();
    if (DYYYShouldHoldNowPlaying() && st == 2) {
        DYYYSpeedDiag(@"[npv] 拦 doExitBackgroundPlayMode(后台)");
        return;
    }
    %orig;
}

// 【v7 已移除】forbidResumePlayFromBackground 的强制改写。
// v5 曾把它的 YES 强改 NO，理由是"让后台点播放真能续播"——纯推测，实测有害：
// 抖音把它置 YES 是它自己状态机的决定，我们越权改写只会把控制中心的播放命令引到错误的恢复路径上
//（老板实测"只播放记录的第一条视频"）。恢复原样，不再干预抖音的播放状态机。

%end

// 耳机或系统媒体会话可能绕过抖音播放中心，最终都要写入 MPNowPlayingInfoCenter。
%hook MPNowPlayingInfoCenter

- (void)setNowPlayingInfo:(NSDictionary *)nowPlayingInfo {
    // 清空系统侧信息 = 卡片被撤的直接原因。托管中【直接吞掉】不调 %orig，
    // 但**不再做"将暂存信息顶回"的下游拉锯**——那正是导致"控制中心控制的是上一条视频 /
    // 播放态被强行写成 Paused / 时好时坏"的根源（详见上方 v7 移除说明）。
    // 上游源头已经全部 return，这里只需安静地不让清空落地。
    if (nowPlayingInfo.count == 0 && DYYYShouldHoldNowPlaying()) {
        return;
    }

    // 【v12】非空发布 → 按抖音真实播放态补上 MPNowPlayingInfoPropertyPlaybackRate。
    // 这个键就是控制中心"画播放键还是暂停键"的开关（1.0=暂停键 / 0.0=播放键），抖音从不写它，
    // 所以卡片永远停在"暂停键"。我们只补这一个键，标题/封面/时长等内容一字不改。
    // 重入保护：读抖音 getter 若又触发一次发布，那次直接放行、不做二次修正。
    if (nowPlayingInfo.count > 0) {
        dyyyLastGoodCurrentNPInfo = nowPlayingInfo;   // 【v15.2】系统侧非空发布也刷新兜底缓存
    }
    if (nowPlayingInfo.count > 0 && !dyyyNpRatePatching && DYYYShouldHoldNowPlaying()) {
        dyyyNpRatePatching = YES;
        NSInteger ps = DYYYReadDouyinPlayState();
        NSDictionary *fixed = DYYYRateCorrectedNowPlayingInfo(nowPlayingInfo, ps);
        DYYYDeclarePlaybackState(ps);
        dyyyNpRatePatching = NO;
        dyyyNpPublishedSinceBoost = YES;   // 【v15】Boost 重试判据：系统侧出现过非空发布
        DYYYSpeedDiag([NSString stringWithFormat:@"[npv] 系统发布 cnt=%lu 投票=%ld 补键=%d title=%@",
            (unsigned long)nowPlayingInfo.count, (long)ps, fixed != nowPlayingInfo ? 1 : 0,
            nowPlayingInfo[@"title"] ?: @"-"]);
        if (fixed != nowPlayingInfo) {
            %orig(fixed);
            return;
        }
    }

    %orig;
}

%end

// 【v5】环境音类判定：Ambient / SoloAmbient 表示"我不打算当主音频"，
// 一旦切到这两类，系统立刻不再把该 App 视作 Now Playing App。
static BOOL DYYYIsAmbientCategory(NSString *c) {
    return [c isEqualToString:AVAudioSessionCategoryAmbient] ||
           [c isEqualToString:AVAudioSessionCategorySoloAmbient];
}

%hook AVAudioSession

// ===== 【v5 定位+保护】audio session 类别层 =====
// WWDC2019-501 原话：App 成为 Now Playing App 有两个硬条件——① 至少支持一条远程命令
//（我们已保住）② 用【非 mixable 的播放类别】激活 audio session。
// 抖音暂停后若把类别从 Playback 降到 Ambient/SoloAmbient（或给 Playback 挂上 MixWithOthers），
// 系统立刻撤销其 Now Playing 资格 → 卡片消失。这条路【完全绕过】我们 hook 的全部 ObjC 清空方法，
// 正好解释铁证里的悖论：拦下 110 次 setPlayingPlayer:nil、系统 nowPlayingInfo 始终 7 键非空，卡片照样掉。
// 保护范围刻意收紧：只在【当前是 Playback 且要降级】时拦（这是"主动放弃播放身份"的明确语义），
// PlayAndRecord/Record 等一律原样放行 —— 绝不碰抖音的拍摄、直播、语音输入。
- (BOOL)setCategory:(AVAudioSessionCategory)category error:(NSError **)outError {
    NSString *cur = [self category];
    BOOL downgrade = [cur isEqualToString:AVAudioSessionCategoryPlayback] && DYYYIsAmbientCategory(category);
    if (downgrade && DYYYShouldHoldNowPlaying()) {
        return %orig(AVAudioSessionCategoryPlayback, outError);
    }
    return %orig;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category withOptions:(AVAudioSessionCategoryOptions)options error:(NSError **)outError {
    NSString *cur = [self category];
    BOOL downgrade = [cur isEqualToString:AVAudioSessionCategoryPlayback] && DYYYIsAmbientCategory(category);
    AVAudioSessionCategoryOptions clean = options & ~AVAudioSessionCategoryOptionMixWithOthers;
    if (DYYYShouldHoldNowPlaying() && (downgrade || clean != options)) {
        return %orig(downgrade ? AVAudioSessionCategoryPlayback : category, clean, outError);
    }
    return %orig;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category mode:(AVAudioSessionMode)mode options:(AVAudioSessionCategoryOptions)options error:(NSError **)outError {
    NSString *cur = [self category];
    BOOL downgrade = [cur isEqualToString:AVAudioSessionCategoryPlayback] && DYYYIsAmbientCategory(category);
    AVAudioSessionCategoryOptions clean = options & ~AVAudioSessionCategoryOptionMixWithOthers;
    if (DYYYShouldHoldNowPlaying() && (downgrade || clean != options)) {
        return %orig(downgrade ? AVAudioSessionCategoryPlayback : category, mode, clean, outError);
    }
    return %orig;
}

%end

// ===== 收摊第④步拦截：远程命令层 =====
// 只有 play/pause/toggle 三条命令在托管窗口内被"禁用/解绑"时挡下——
// 抖音自己注册的 handler 因此还挂着，控制中心点播放直接回调抖音原生逻辑。
// stop/close 一律放行（用户点卡片"关闭"要真能关）。
%hook MPRemoteCommand

- (void)removeTarget:(id)target action:(SEL)action {
    if (DYYYShouldHoldNowPlaying() && DYYYIsPreservedPlaybackCommand(self)) {
        return;
    }

    %orig;
}

- (void)removeTarget:(id)target {
    if (DYYYShouldHoldNowPlaying() && DYYYIsPreservedPlaybackCommand(self)) {
        return;
    }

    %orig;
}

- (void)setEnabled:(BOOL)enabled {
    if (!enabled && DYYYShouldHoldNowPlaying() && DYYYIsPreservedPlaybackCommand(self)) {
        return;
    }

    %orig;
}

%end

static BOOL DYYYShouldDisableAllHDR(void);
static NSArray *DYYYFilteredSDRBitrateModels(NSArray *models);
static NSArray *DYYYFilteredSDRRawBitrateData(NSArray *rawData);
static void DYYYStripHDRHintsFromBitrateModels(NSArray *models);

// 默认视频流最高画质
%hook AWEVideoModel

- (AWEURLModel *)playURL {
    if (!DYYYGetBool(@"DYYYEnableVideoHighestQuality")) {
        return %orig;
    }

    // 获取比特率模型数组
    NSArray *bitrateModels = [self bitrateModels];
    if (!bitrateModels || bitrateModels.count == 0) {
        return %orig;
    }

    // 查找比特率最高的模型
    id highestBitrateModel = nil;
    NSInteger highestBitrate = 0;

    for (id model in bitrateModels) {
        NSInteger bitrate = 0;
        BOOL validModel = NO;

        if ([model isKindOfClass:NSClassFromString(@"AWEVideoBSModel")]) {
            id bitrateValue = [model bitrate];
            if (bitrateValue) {
                bitrate = [bitrateValue integerValue];
                validModel = YES;
            }
        }

        if (validModel && bitrate > highestBitrate) {
            highestBitrate = bitrate;
            highestBitrateModel = model;
        }
    }

    // 如果找到了最高比特率模型，获取其播放地址
    if (highestBitrateModel) {
        id playAddr = [highestBitrateModel valueForKey:@"playAddr"];
        if (playAddr && [playAddr isKindOfClass:%c(AWEURLModel)]) {
            return playAddr;
        }
    }

    return %orig;
}

- (NSArray *)bitrateModels {

    NSArray *originalModels = %orig;

    if (DYYYShouldDisableAllHDR()) {
        NSArray *filteredModels = DYYYFilteredSDRBitrateModels(originalModels);
        DYYYStripHDRHintsFromBitrateModels(filteredModels);
        originalModels = filteredModels;
    }

    if (!DYYYGetBool(@"DYYYEnableVideoHighestQuality")) {
        return originalModels;
    }

    if (originalModels.count == 0) {
        return originalModels;
    }

    // 查找比特率最高的模型
    id highestBitrateModel = nil;
    NSInteger highestBitrate = 0;

    for (id model in originalModels) {

        NSInteger bitrate = 0;
        BOOL validModel = NO;

        if ([model isKindOfClass:NSClassFromString(@"AWEVideoBSModel")]) {
            id bitrateValue = [model bitrate];
            if (bitrateValue) {
                bitrate = [bitrateValue integerValue];
                validModel = YES;
            }
        }

        if (validModel) {
            if (bitrate > highestBitrate) {
                highestBitrate = bitrate;
                highestBitrateModel = model;
            }
        }
    }

    if (highestBitrateModel) {
        return @[ highestBitrateModel ];
    }

    return originalModels;
}

- (void)setBitrateModels:(NSArray *)bitrateModels {
    if (DYYYShouldDisableAllHDR()) {
        NSArray *filteredModels = DYYYFilteredSDRBitrateModels(bitrateModels);
        DYYYStripHDRHintsFromBitrateModels(filteredModels);
        %orig(filteredModels);
        return;
    }
    %orig;
}

- (void)setManualBitrateModels:(NSArray *)manualBitrateModels {
    if (DYYYShouldDisableAllHDR()) {
        NSArray *filteredModels = DYYYFilteredSDRBitrateModels(manualBitrateModels);
        DYYYStripHDRHintsFromBitrateModels(filteredModels);
        %orig(filteredModels);
        return;
    }
    %orig;
}

- (NSArray *)manualBitrateModels {
    NSArray *models = %orig;
    if (DYYYShouldDisableAllHDR()) {
        models = DYYYFilteredSDRBitrateModels(models);
        DYYYStripHDRHintsFromBitrateModels(models);
    }
    return models;
}

- (void)setBitrateRawData:(NSArray *)bitrateRawData {
    if (DYYYShouldDisableAllHDR()) {
        %orig(DYYYFilteredSDRRawBitrateData(bitrateRawData));
        return;
    }
    %orig;
}

- (NSArray *)bitrateRawData {
    NSArray *rawData = %orig;
    if (DYYYShouldDisableAllHDR()) {
        rawData = DYYYFilteredSDRRawBitrateData(rawData);
    }
    return rawData;
}

- (void)setHasFilterHDR:(BOOL)hasFilterHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : hasFilterHDR);
}

- (BOOL)hasFilterHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setIsSourceHDR:(NSInteger)isSourceHDR {
    %orig(DYYYShouldDisableAllHDR() ? 0 : isSourceHDR);
}

- (NSInteger)isSourceHDR {
    if (DYYYShouldDisableAllHDR()) {
        return 0;
    }
    return %orig;
}

%end

static NSString *const kDYYYHDRModeKey = @"DYYYHDRMode";
static NSString *const kDYYYHDRModeOff = @"关闭";
static NSString *const kDYYYHDRModeDisable = @"全局屏蔽HDR效果";
static NSString *const kDYYYHDRModeFilter = @"全局过滤HDR作品";
static char kDYYYHDRStrippedAwemeModelKey;
static char kDYYYHDRStrippedVideoModelKey;
static char kDYYYHDROnlyAwemeModelKey;
static char kDYYYHDROnlyVideoModelKey;

static void DYYYMigrateCombinedHDRModeIfNeeded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if ([defaults boolForKey:@"DYYYHDRModeMigratedV1"]) {
            return;
        }

        NSString *mode = [defaults stringForKey:kDYYYHDRModeKey];
        BOOL hasValidMode = [mode isEqualToString:kDYYYHDRModeOff] ||
                            [mode isEqualToString:kDYYYHDRModeDisable] ||
                            [mode isEqualToString:kDYYYHDRModeFilter];
        if (!hasValidMode) {
            if ([defaults boolForKey:@"DYYYDisableAllHDR"]) {
                mode = kDYYYHDRModeDisable;
            } else if ([defaults boolForKey:@"DYYYFilterFeedHDR"]) {
                mode = kDYYYHDRModeFilter;
            } else {
                mode = kDYYYHDRModeOff;
            }
        }

        [defaults setObject:mode forKey:kDYYYHDRModeKey];
        [defaults removeObjectForKey:@"DYYYDisableAllHDR"];
        [defaults removeObjectForKey:@"DYYYFilterFeedHDR"];
        [defaults setBool:YES forKey:@"DYYYHDRModeMigratedV1"];
    });
}

static BOOL DYYYShouldDisableAllHDR(void) {
    return [[[NSUserDefaults standardUserDefaults] stringForKey:kDYYYHDRModeKey] isEqualToString:kDYYYHDRModeDisable];
}

static BOOL DYYYShouldFilterGlobalHDR(void) {
    return [[[NSUserDefaults standardUserDefaults] stringForKey:kDYYYHDRModeKey] isEqualToString:kDYYYHDRModeFilter];
}

static id DYYYKVCValueIfPossible(id object, NSString *key) {
    if (!object || key.length == 0) {
        return nil;
    }

    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void DYYYSetKVCValueIfPossible(id object, NSString *key, id value) {
    if (!object || key.length == 0) {
        return;
    }

    @try {
        [object setValue:value forKey:key];
    } @catch (__unused NSException *exception) {
    }
}

static id DYYYIvarValueIfPossible(id object, const char *ivarName) {
    if (!object || !ivarName) {
        return nil;
    }

    Class cls = object_getClass(object);
    while (cls) {
        Ivar ivar = class_getInstanceVariable(cls, ivarName);
        if (ivar) {
            return object_getIvar(object, ivar);
        }
        cls = class_getSuperclass(cls);
    }

    return nil;
}

static id DYYYValuePreferringIvar(id object, const char *ivarName, NSString *key) {
    id ivarValue = DYYYIvarValueIfPossible(object, ivarName);
    if (ivarValue) {
        return ivarValue;
    }
    return DYYYKVCValueIfPossible(object, key);
}

static NSInteger DYYYIntegerValueForKeyIfPossible(id object, NSString *key, NSInteger fallback) {
    id value = DYYYKVCValueIfPossible(object, key);
    if ([value respondsToSelector:@selector(integerValue)]) {
        return [value integerValue];
    }
    return fallback;
}

static BOOL DYYYStringValueLooksHDR(id value) {
    if (![value isKindOfClass:[NSString class]]) {
        return NO;
    }

    NSString *lowercaseValue = [(NSString *)value lowercaseString];
    return [lowercaseValue containsString:@"hdr"] ||
           [lowercaseValue containsString:@"hlg"] ||
           [lowercaseValue containsString:@"dolby"] ||
           [lowercaseValue containsString:@"vivid"] ||
           [lowercaseValue isEqualToString:@"pq"] ||
           [lowercaseValue containsString:@"_pq"] ||
           [lowercaseValue containsString:@"pq_"];
}

static BOOL DYYYRawBitrateDictionaryLooksHDR(NSDictionary *dictionary);

static BOOL DYYYBitrateModelLooksHDR(id bitrateModel) {
    if (!bitrateModel) {
        return NO;
    }

    if ([bitrateModel isKindOfClass:[NSDictionary class]]) {
        return DYYYRawBitrateDictionaryLooksHDR((NSDictionary *)bitrateModel);
    }

    id hdrTypeValue = DYYYKVCValueIfPossible(bitrateModel, @"hdrType");
    id hdrBitValue = DYYYKVCValueIfPossible(bitrateModel, @"hdrBit");
    NSInteger hdrType = DYYYIntegerValueForKeyIfPossible(bitrateModel, @"hdrType", 0);
    NSInteger hdrBit = DYYYIntegerValueForKeyIfPossible(bitrateModel, @"hdrBit", 0);
    BOOL hasHdrType = DYYYIntegerValueForKeyIfPossible(bitrateModel, @"hasHdrType", 0) > 0;
    BOOL hasHdrBit = DYYYIntegerValueForKeyIfPossible(bitrateModel, @"hasHdrBit", 0) > 0;

    return hdrType > 0 ||
           hdrBit >= 10 ||
           hasHdrType ||
           hasHdrBit ||
           DYYYStringValueLooksHDR(hdrTypeValue) ||
           DYYYStringValueLooksHDR(hdrBitValue);
}

static BOOL DYYYStringKeyLooksVideoBitrateList(NSString *key) {
    NSString *lowercaseKey = key.lowercaseString;
    if (lowercaseKey.length == 0 || [lowercaseKey containsString:@"audio"]) {
        return NO;
    }

    return [lowercaseKey containsString:@"bit_rate"] ||
           [lowercaseKey containsString:@"bitrate"] ||
           [lowercaseKey containsString:@"bit_rate_model"] ||
           [lowercaseKey containsString:@"bitratemodel"];
}

static BOOL DYYYRawBitrateDictionaryLooksHDR(NSDictionary *dictionary) {
    if (![dictionary isKindOfClass:[NSDictionary class]]) {
        return NO;
    }

    for (id rawKey in dictionary) {
        id value = dictionary[rawKey];
        NSString *key = [[rawKey description] lowercaseString];
        NSInteger numericValue = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;

        if (([key isEqualToString:@"hdr_type"] ||
             [key isEqualToString:@"hdrtype"] ||
             [key isEqualToString:@"videohdrtype"] ||
             [key isEqualToString:@"video_hdr_type"] ||
             [key isEqualToString:@"source_hdr_type"]) && numericValue > 0) {
            return YES;
        }

        if (([key isEqualToString:@"hdr_bit"] ||
             [key isEqualToString:@"hdrbit"] ||
             [key isEqualToString:@"bit_depth"] ||
             [key isEqualToString:@"bitdepth"]) && numericValue >= 10) {
            return YES;
        }

        if (([key isEqualToString:@"is_source_hdr"] ||
             [key isEqualToString:@"source_hdr"] ||
             [key isEqualToString:@"is_hdr"] ||
             [key isEqualToString:@"ishdr"] ||
             [key isEqualToString:@"has_hdr"] ||
             [key isEqualToString:@"hashdr"] ||
             [key isEqualToString:@"has_filter_hdr"] ||
             [key isEqualToString:@"filter_hdr"] ||
             [key isEqualToString:@"has_hdr_type"] ||
             [key isEqualToString:@"hashdrtype"] ||
             [key isEqualToString:@"has_hdr_bit"] ||
             [key isEqualToString:@"hashdrbit"]) && numericValue > 0) {
            return YES;
        }

        if (DYYYStringValueLooksHDR(value)) {
            return YES;
        }
    }

    return NO;
}

static void DYYYCollectRawBitrateHDRStatus(id object, NSUInteger depth, BOOL *foundHDRBitrate, BOOL *foundSDRBitrate) {
    if (!object || depth > 8 || (foundSDRBitrate && *foundSDRBitrate)) {
        return;
    }

    if ([object isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dictionary = (NSDictionary *)object;
        for (id rawKey in dictionary) {
            id value = dictionary[rawKey];
            NSString *key = [rawKey description];

            if (DYYYStringKeyLooksVideoBitrateList(key) && [value isKindOfClass:[NSArray class]]) {
                for (id entry in (NSArray *)value) {
                    if (![entry isKindOfClass:[NSDictionary class]]) {
                        continue;
                    }

                    if (DYYYRawBitrateDictionaryLooksHDR((NSDictionary *)entry)) {
                        if (foundHDRBitrate) {
                            *foundHDRBitrate = YES;
                        }
                    } else if (foundSDRBitrate) {
                        *foundSDRBitrate = YES;
                        return;
                    }
                }
                continue;
            }

            if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) {
                DYYYCollectRawBitrateHDRStatus(value, depth + 1, foundHDRBitrate, foundSDRBitrate);
            }
        }
    } else if ([object isKindOfClass:[NSArray class]]) {
        for (id value in (NSArray *)object) {
            DYYYCollectRawBitrateHDRStatus(value, depth + 1, foundHDRBitrate, foundSDRBitrate);
        }
    }
}

static BOOL DYYYRawObjectHasOnlyHDRBitrateModels(id object) {
    BOOL foundHDRBitrate = NO;
    BOOL foundSDRBitrate = NO;
    DYYYCollectRawBitrateHDRStatus(object, 0, &foundHDRBitrate, &foundSDRBitrate);
    return foundHDRBitrate && !foundSDRBitrate;
}

static BOOL DYYYVideoModelHasOnlyHDRBitrateModels(id video) {
    if (!video) {
        return NO;
    }

    NSNumber *cachedResult = objc_getAssociatedObject(video, &kDYYYHDROnlyVideoModelKey);
    if (cachedResult) {
        return cachedResult.boolValue;
    }

    NSMutableArray *models = [NSMutableArray array];
    NSArray *bitrateModels = DYYYValuePreferringIvar(video, "_bitrateModels", @"bitrateModels");
    if ([bitrateModels isKindOfClass:[NSArray class]]) {
        [models addObjectsFromArray:bitrateModels];
    }

    NSArray *manualBitrateModels = DYYYValuePreferringIvar(video, "_manualBitrateModels", @"manualBitrateModels");
    if ([manualBitrateModels isKindOfClass:[NSArray class]]) {
        [models addObjectsFromArray:manualBitrateModels];
    }

    NSArray *bitrateRawData = DYYYValuePreferringIvar(video, "_bitrateRawData", @"bitrateRawData");
    if ([bitrateRawData isKindOfClass:[NSArray class]]) {
        [models addObjectsFromArray:bitrateRawData];
    }

    if (models.count == 0) {
        return NO;
    }

    BOOL onlyHDR = YES;
    for (id model in models) {
        if (!DYYYBitrateModelLooksHDR(model)) {
            onlyHDR = NO;
            break;
        }
    }

    objc_setAssociatedObject(video, &kDYYYHDROnlyVideoModelKey, @(onlyHDR), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return onlyHDR;
}

static BOOL DYYYAwemeModelHasOnlyHDRBitrateModels(id aweme) {
    if (!aweme) {
        return NO;
    }

    NSNumber *cachedResult = objc_getAssociatedObject(aweme, &kDYYYHDROnlyAwemeModelKey);
    if (cachedResult) {
        return cachedResult.boolValue;
    }

    BOOL onlyHDR = NO;
    BOOL shouldCacheResult = NO;
    id video = DYYYValuePreferringIvar(aweme, "_video", @"video");
    if (video) {
        shouldCacheResult = YES;
    }
    if (DYYYVideoModelHasOnlyHDRBitrateModels(video)) {
        onlyHDR = YES;
    } else {
        NSArray *albumImages = DYYYValuePreferringIvar(aweme, "_albumImages", @"albumImages");
        if ([albumImages isKindOfClass:[NSArray class]]) {
            shouldCacheResult = shouldCacheResult || albumImages.count > 0;
            for (id imageModel in albumImages) {
                id clipVideo = DYYYValuePreferringIvar(imageModel, "_clipVideo", @"clipVideo");
                if (DYYYVideoModelHasOnlyHDRBitrateModels(clipVideo)) {
                    onlyHDR = YES;
                    break;
                }
            }
        }
    }

    if (shouldCacheResult || onlyHDR) {
        objc_setAssociatedObject(aweme, &kDYYYHDROnlyAwemeModelKey, @(onlyHDR), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return onlyHDR;
}

static NSArray *DYYYFilteredSDRRawBitrateData(NSArray *rawData) {
    if (![rawData isKindOfClass:[NSArray class]] || rawData.count == 0) {
        return rawData;
    }

    NSMutableArray *sdrData = [NSMutableArray arrayWithCapacity:rawData.count];
    NSUInteger hdrCount = 0;
    for (id entry in rawData) {
        if ([entry isKindOfClass:[NSDictionary class]] && DYYYRawBitrateDictionaryLooksHDR((NSDictionary *)entry)) {
            hdrCount++;
            continue;
        }
        [sdrData addObject:entry];
    }

    if (hdrCount == 0 || sdrData.count == 0) {
        return rawData;
    }

    return [sdrData copy];
}

static NSArray *DYYYFilteredSDRBitrateModels(NSArray *models) {
    if (![models isKindOfClass:[NSArray class]] || models.count == 0) {
        return models;
    }

    NSMutableArray *sdrModels = [NSMutableArray arrayWithCapacity:models.count];
    NSUInteger hdrCount = 0;
    for (id model in models) {
        if (DYYYBitrateModelLooksHDR(model)) {
            hdrCount++;
            continue;
        }
        [sdrModels addObject:model];
    }

    // 只有 HDR 档的作品在模型层过滤；这里不清空列表，避免播放器拿不到可播档导致有声黑屏。
    if (hdrCount == 0 || sdrModels.count == 0) {
        return models;
    }

    return [sdrModels copy];
}

static void DYYYStripHDRHintsFromBitrateModels(NSArray *models) {
    if (![models isKindOfClass:[NSArray class]]) {
        return;
    }

    for (id model in models) {
        DYYYSetKVCValueIfPossible(model, @"hdrType", @0);
        DYYYSetKVCValueIfPossible(model, @"hdrBit", @8);
        DYYYSetKVCValueIfPossible(model, @"hasHdrType", @NO);
        DYYYSetKVCValueIfPossible(model, @"hasHdrBit", @NO);
    }
}

static void DYYYStripHDRHintsFromVideoModel(id video) {
    if (!DYYYShouldDisableAllHDR() || !video) {
        return;
    }

    if (objc_getAssociatedObject(video, &kDYYYHDRStrippedVideoModelKey)) {
        return;
    }
    objc_setAssociatedObject(video, &kDYYYHDRStrippedVideoModelKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if ([video respondsToSelector:@selector(setIsSourceHDR:)]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(video, @selector(setIsSourceHDR:), 0);
    }
    if ([video respondsToSelector:@selector(setHasFilterHDR:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(video, @selector(setHasFilterHDR:), NO);
    }

    NSArray *bitrateModels = DYYYKVCValueIfPossible(video, @"bitrateModels");
    NSArray *filteredBitrateModels = DYYYFilteredSDRBitrateModels(bitrateModels);
    if (filteredBitrateModels && filteredBitrateModels != bitrateModels) {
        DYYYSetKVCValueIfPossible(video, @"bitrateModels", filteredBitrateModels);
        bitrateModels = filteredBitrateModels;
    }
    DYYYStripHDRHintsFromBitrateModels(bitrateModels);

    NSArray *manualBitrateModels = DYYYKVCValueIfPossible(video, @"manualBitrateModels");
    NSArray *filteredManualBitrateModels = DYYYFilteredSDRBitrateModels(manualBitrateModels);
    if (filteredManualBitrateModels && filteredManualBitrateModels != manualBitrateModels) {
        DYYYSetKVCValueIfPossible(video, @"manualBitrateModels", filteredManualBitrateModels);
        manualBitrateModels = filteredManualBitrateModels;
    }
    DYYYStripHDRHintsFromBitrateModels(manualBitrateModels);

    NSArray *bitrateRawData = DYYYValuePreferringIvar(video, "_bitrateRawData", @"bitrateRawData");
    NSArray *filteredBitrateRawData = DYYYFilteredSDRRawBitrateData(bitrateRawData);
    if (filteredBitrateRawData && filteredBitrateRawData != bitrateRawData) {
        DYYYSetKVCValueIfPossible(video, @"bitrateRawData", filteredBitrateRawData);
    }
}

static void DYYYStripHDRHintsFromAwemeModel(id aweme) {
    if (!DYYYShouldDisableAllHDR() || !aweme) {
        return;
    }

    if (objc_getAssociatedObject(aweme, &kDYYYHDRStrippedAwemeModelKey)) {
        return;
    }
    objc_setAssociatedObject(aweme, &kDYYYHDRStrippedAwemeModelKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    id video = DYYYValuePreferringIvar(aweme, "_video", @"video");
    DYYYStripHDRHintsFromVideoModel(video);

    NSArray *albumImages = DYYYValuePreferringIvar(aweme, "_albumImages", @"albumImages");
    if ([albumImages isKindOfClass:[NSArray class]]) {
        for (id imageModel in albumImages) {
            DYYYStripHDRHintsFromVideoModel(DYYYValuePreferringIvar(imageModel, "_clipVideo", @"clipVideo"));
        }
    }
}

static id DYYYStandardCADynamicRange(void) {
    static id standardDynamicRange = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *symbol = dlsym(RTLD_DEFAULT, "CADynamicRangeStandard");
        if (symbol) {
            id __unsafe_unretained *value = (id __unsafe_unretained *)symbol;
            standardDynamicRange = *value;
        }
    });
    return standardDynamicRange;
}

static id DYYYToneMapModeIfSupported(void) {
    static id toneMapMode = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *symbol = dlsym(RTLD_DEFAULT, "CAToneMapModeIfSupported");
        if (symbol) {
            id __unsafe_unretained *value = (id __unsafe_unretained *)symbol;
            toneMapMode = *value;
        }
    });
    return toneMapMode;
}

static void DYYYApplySDRDynamicRangeToImageView(UIImageView *imageView) {
    if (!DYYYShouldDisableAllHDR() || !imageView) {
        return;
    }

    if (@available(iOS 17.0, *)) {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 170000
        imageView.preferredImageDynamicRange = UIImageDynamicRangeStandard;
#else
        // Linux CI 用 theos/sdks 16.5 头文件，这里走运行时调用（UIImageDynamicRangeStandard = 1）
        SEL sel = NSSelectorFromString(@"setPreferredImageDynamicRange:");
        if ([imageView respondsToSelector:sel]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(imageView, sel, (NSInteger)1);
        }
#endif
    }
}

// 头像加号可能由异步动画重建图层，需要在 CALayer 写入点继续压制。
static BOOL DYYYShouldForceHideAvatarActionLayer(CALayer *layer);
static BOOL DYYYShouldClearAvatarActionLayer(CALayer *layer);
static void DYYYPrepareAvatarActionSublayer(CALayer *parentLayer, CALayer *sublayer);

static void DYYYDisableExtendedRangeForLayer(CALayer *layer) {
    if (!DYYYShouldDisableAllHDR() || !layer) {
        return;
    }

    SEL setWantsEDRSelector = @selector(setWantsExtendedDynamicRangeContent:);
    if ([layer respondsToSelector:setWantsEDRSelector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, setWantsEDRSelector, NO);
    }

    id toneMapMode = DYYYToneMapModeIfSupported();
    SEL setToneMapModeSelector = @selector(setToneMapMode:);
    if (toneMapMode && [layer respondsToSelector:setToneMapModeSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(layer, setToneMapModeSelector, toneMapMode);
    }

    id standardDynamicRange = DYYYStandardCADynamicRange();
    SEL setPreferredDynamicRangeSelector = @selector(setPreferredDynamicRange:);
    if (standardDynamicRange && [layer respondsToSelector:setPreferredDynamicRangeSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(layer, setPreferredDynamicRangeSelector, standardDynamicRange);
    }

    if (@available(iOS 16.0, *)) {
        if ([layer isKindOfClass:[CAMetalLayer class]]) {
            ((CAMetalLayer *)layer).EDRMetadata = nil;
        }
    }
}

static void DYYYDisableExtendedRangeForMetalLayer(CAMetalLayer *metalLayer) {
    if (!DYYYShouldDisableAllHDR() || !metalLayer) {
        return;
    }

    DYYYDisableExtendedRangeForLayer(metalLayer);
}

static void DYYYDisableAVPlayerItemHDRMetadata(AVPlayerItem *item) {
    if (!DYYYShouldDisableAllHDR() || !item) {
        return;
    }

    if (@available(iOS 14.0, *)) {
        item.appliesPerFrameHDRDisplayMetadata = NO;
    }
}

// 保留 HDR 解码及原生 HDR -> SDR 转换，只关闭亮度增强、SDR -> HDR 和最终 EDR 输出。

%hook AVPlayer

+ (AVPlayerHDRMode)availableHDRModes {
    if (DYYYShouldDisableAllHDR()) {
        return 0;
    }
    return %orig;
}

+ (BOOL)eligibleForHDRPlayback {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (instancetype)playerWithURL:(NSURL *)URL {
    AVPlayer *player = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(player.currentItem);
    return player;
}

+ (instancetype)playerWithPlayerItem:(AVPlayerItem *)item {
    DYYYDisableAVPlayerItemHDRMetadata(item);
    return %orig;
}

- (instancetype)initWithURL:(NSURL *)URL {
    self = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(self.currentItem);
    return self;
}

- (instancetype)initWithPlayerItem:(AVPlayerItem *)item {
    DYYYDisableAVPlayerItemHDRMetadata(item);
    return %orig;
}

- (void)replaceCurrentItemWithPlayerItem:(AVPlayerItem *)item {
    DYYYDisableAVPlayerItemHDRMetadata(item);
    %orig;
}

%end

%hook AVPlayerItem

+ (instancetype)playerItemWithURL:(NSURL *)URL {
    AVPlayerItem *item = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(item);
    return item;
}

+ (instancetype)playerItemWithAsset:(AVAsset *)asset {
    AVPlayerItem *item = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(item);
    return item;
}

+ (instancetype)playerItemWithAsset:(AVAsset *)asset automaticallyLoadedAssetKeys:(NSArray<NSString *> *)automaticallyLoadedAssetKeys {
    AVPlayerItem *item = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(item);
    return item;
}

- (instancetype)initWithURL:(NSURL *)URL {
    self = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(self);
    return self;
}

- (instancetype)initWithAsset:(AVAsset *)asset {
    self = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(self);
    return self;
}

- (instancetype)initWithAsset:(AVAsset *)asset automaticallyLoadedAssetKeys:(NSArray<NSString *> *)automaticallyLoadedAssetKeys {
    self = %orig;
    DYYYDisableAVPlayerItemHDRMetadata(self);
    return self;
}

- (void)setAppliesPerFrameHDRDisplayMetadata:(BOOL)appliesPerFrameHDRDisplayMetadata {
    %orig(DYYYShouldDisableAllHDR() ? NO : appliesPerFrameHDRDisplayMetadata);
}

- (BOOL)appliesPerFrameHDRDisplayMetadata {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook AVPlayerLayer

- (void)setPlayer:(AVPlayer *)player {
    DYYYDisableAVPlayerItemHDRMetadata(player.currentItem);
    %orig;
    DYYYDisableExtendedRangeForLayer(self);
}

- (void)layoutSublayers {
    %orig;
    DYYYDisableAVPlayerItemHDRMetadata(self.player.currentItem);
    DYYYDisableExtendedRangeForLayer(self);
}

%end

%hook AWEKnowledgeABTestSettings

+ (BOOL)enableHDRAutomaticIdentification {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook AWEFeedABSettings

+ (BOOL)enableHDRBrightnessOpt {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)enableProfilePreloadHDRBrightnessFilter {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)enableDynamicGaussianBlurHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)enableHDRFullModelAdaptation {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)hdrAutomaticIdentification {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook AWEFeedABTestServiceObjc

+ (BOOL)enableProfilePreloadHDRBrightnessFilter {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook BDSimPlayerBizConfig

- (BOOL)enableHDRBrightnessOpt {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (BOOL)enableHDRFullModelAdaptation {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (BOOL)hdrAutomaticIdentification {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook AWEBDSimPlayerBizConfig

- (BOOL)enableHDRBrightnessOpt {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (BOOL)enableHDRFullModelAdaptation {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (BOOL)hdrAutomaticIdentification {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook AWEVideoPlayerConfiguration

+ (void)setHDRBrightnessStrategy:(id)strategy {
    if (!DYYYShouldDisableAllHDR()) {
        %orig;
    }
}

+ (double)getHDRBrightnessOffset:(id)configuration brightness:(double)brightness {
    if (DYYYShouldDisableAllHDR()) {
        return 0.0;
    }
    return %orig;
}

%end

%hook AWEDPlayerVideoDisplayOptState

- (BOOL)enableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setEnableHDR:(BOOL)enableHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : enableHDR);
}

%end

%hook AWEPlayVideoPlayerContext

- (BOOL)enableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setEnableHDR:(BOOL)enableHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : enableHDR);
}

%end

%hook AWEDPlayerVideoModel

- (BOOL)awe_isHDRVideo {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setAwe_isHDRVideo:(BOOL)awe_isHDRVideo {
    %orig(DYYYShouldDisableAllHDR() ? NO : awe_isHDRVideo);
}

%end

%hook AWEPlayVideoViewController

- (BOOL)enableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setEnableHDR:(BOOL)enableHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : enableHDR);
}

- (BOOL)awe_isCurrentVideoHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setPlayerLutFilter:(id)lutFilter HDRLutImage:(id)HDRLutImage {
    %orig(lutFilter, DYYYShouldDisableAllHDR() ? nil : HDRLutImage);
}

%end

%hook AWEDPlayerBrightnessContainer

- (BOOL)awe_isCurrentVideoHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook AWEVideoPlayerScreenBrightnessManager

- (BOOL)isHDRVideo {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setIsHDRVideo:(BOOL)isHDRVideo {
    // 播放器复用时会重新写入当前作品的 HDR 状态，需同时清除写入值和读取结果。
    %orig(DYYYShouldDisableAllHDR() ? NO : isHDRVideo);
}

%end

%hook ALMOwnPlayerWrapper

- (void)setLutFilter:(id)lutFilter HDRLutImage:(id)HDRLutImage {
    %orig(lutFilter, DYYYShouldDisableAllHDR() ? nil : HDRLutImage);
}

%end

%hook ALMSysPlayerWrapper

- (void)setLutFilter:(id)lutFilter HDRLutImage:(id)HDRLutImage {
    %orig(lutFilter, DYYYShouldDisableAllHDR() ? nil : HDRLutImage);
}

%end

%hook ALMVideoPlayerConfig

+ (void)setPlayerEffectHDRLutImageEnable:(BOOL)enable {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable);
}

%end

%hook IESVideoPlayerConfig

+ (void)setPlayerEffectHDRLutImageEnable:(BOOL)enable {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable);
}

%end

%hook AWEIMModuleService

- (BOOL)im_forceHDRToSDR {
    if (DYYYShouldDisableAllHDR()) {
        return YES;
    }
    return %orig;
}

%end

%hook IESIMVideoPlayerWrapper

- (void)setupHDREnable:(BOOL)enable {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable);
}

%end

%hook AWEIMVideoBrowserCollectionViewCell

- (void)setEnablePlayHDR:(BOOL)enable {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable);
}

%end

%hook AWEECOMIMAppSettingsService

+ (BOOL)enableVideoPreviewSupportHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook IESLiveAudienceHDRController

+ (BOOL)currentHDRStatusForRoomID:(id)roomID {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)isCurrentRoomSupportHDR:(id)roomID roomModel:(id)roomModel {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)isFeedCanEnableHDRFeature {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)isInnerFeedCanEnableHDRFeature {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)isUserEnableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (BOOL)p_isHDRFeatureEnable {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

+ (void)setUserEnableHDR:(BOOL)enableHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : enableHDR);
}

+ (BOOL)shouldShowHDRSwitchForRoom:(id)room {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook IESLivePlayerController

- (BOOL)isVideoSDR2HDRSupport {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setEnableVideoSDR2HDR:(BOOL)enable callTrace:(id)callTrace {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable, callTrace);
}

- (BOOL)enableCloseSDR2HDR {
    if (DYYYShouldDisableAllHDR()) {
        return YES;
    }
    return %orig;
}

%end

%hook AWELivePreStreamPlayer

- (void)changeSDR2HDRWithStrategy {
    if (!DYYYShouldDisableAllHDR()) {
        %orig;
    }
}

%end

%hook HTSLiveStreamPlayer

- (void)setEnableVideoSDR2HDR:(BOOL)enable callTrace:(id)callTrace {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable, callTrace);
}

- (void)changeSDR2HDRWithStrategy {
    if (!DYYYShouldDisableAllHDR()) {
        %orig;
    }
}

%end

%hook IESLiveStreamPlayerVideoAudioEffectPlugin

- (void)setEnableVideoSDR2HDR:(BOOL)enable callTrace:(id)callTrace {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable, callTrace);
}

- (void)changeSDR2HDRWithStrategy {
    if (!DYYYShouldDisableAllHDR()) {
        %orig;
    }
}

%end

%hook TVLManager

- (BOOL)shouldForbidHDR10Render {
    if (DYYYShouldDisableAllHDR()) {
        return YES;
    }
    return %orig;
}

- (void)setShouldForbidHDR10Render:(BOOL)shouldForbid {
    %orig(DYYYShouldDisableAllHDR() ? YES : shouldForbid);
}

- (void)setupVideoSDR2HDR:(id)config {
    if (!DYYYShouldDisableAllHDR()) {
        %orig;
    }
}

%end

%hook TVLPlayerItemPreferences

- (BOOL)forbidSDR2HDRInPreview {
    if (DYYYShouldDisableAllHDR()) {
        return YES;
    }
    return %orig;
}

- (void)setForbidSDR2HDRInPreview:(BOOL)forbid {
    %orig(DYYYShouldDisableAllHDR() ? YES : forbid);
}

- (BOOL)enableUseSDR2HDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setEnableUseSDR2HDR:(BOOL)enable {
    %orig(DYYYShouldDisableAllHDR() ? NO : enable);
}

%end

%hook TVLSettingsManager

- (BOOL)enableMetalRenderHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook IESFiltersManager

- (void)setHDRIndensity:(double)intensity {
    %orig(DYYYShouldDisableAllHDR() ? 0.0 : intensity);
}

%end

%hook BDImageDecoderFactory

+ (BOOL)isHDRImageData:(id)data withHeifDecoderClass:(Class)decoderClass {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

%end

%hook BDImageDecoderImageIO

- (BOOL)isHDRCGImage:(CGImageRef)image decodedToHDR:(BOOL)decodedToHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (id)hdrOptionsFor:(id)image decodedToHDR:(BOOL *)decodedToHDR {
    if (DYYYShouldDisableAllHDR()) {
        if (decodedToHDR) {
            *decodedToHDR = NO;
        }
        return nil;
    }
    return %orig;
}

%end

%hook BDImageDecoderHeic

+ (BOOL)isHDRData:(id)data {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (BOOL)isHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setIsHDR:(BOOL)isHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : isHDR);
}

%end

%hook BDImageDecoderBVC2

- (BOOL)isHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setIsHDR:(BOOL)isHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : isHDR);
}

%end

%hook BDImageDecoderWebP

- (BOOL)isHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setIsHDR:(BOOL)isHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : isHDR);
}

%end

%hook BDImage

- (BOOL)isHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setIsHDR:(BOOL)isHDR {
    %orig(DYYYShouldDisableAllHDR() ? NO : isHDR);
}

%end

%hook HDRMTUIImageView

- (instancetype)initWithFrame:(CGRect)frame hdrEnabled:(BOOL)hdrEnabled {
    return %orig(frame, DYYYShouldDisableAllHDR() ? NO : hdrEnabled);
}

- (BOOL)hdrEnabled {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setHdrEnabled:(BOOL)hdrEnabled {
    %orig(DYYYShouldDisableAllHDR() ? NO : hdrEnabled);
}

- (void)setImage:(UIImage *)image {
    if (DYYYShouldDisableAllHDR()) {
        self.hdrEnabled = NO;
    }
    DYYYApplySDRDynamicRangeToImageView(self);
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self);
}

%end

%hook HDRMTImageView

- (void)setMetalLayer:(CAMetalLayer *)metalLayer {
    %orig;
    DYYYDisableExtendedRangeForMetalLayer(metalLayer);
}

- (void)setUpEnv {
    %orig;
    DYYYDisableExtendedRangeForMetalLayer(self.metalLayer);
}

- (void)layoutSubviews {
    %orig;
    DYYYDisableExtendedRangeForMetalLayer(self.metalLayer);
}

%end

%hook HDRMTButton

- (void)configHDRContent {
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self.hdrmtImageView);
}

%end

%hook CAMetalLayer

- (void)setWantsExtendedDynamicRangeContent:(BOOL)wantsExtendedDynamicRangeContent {
    %orig(DYYYShouldDisableAllHDR() ? NO : wantsExtendedDynamicRangeContent);
}

- (BOOL)wantsExtendedDynamicRangeContent {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setEDRMetadata:(CAEDRMetadata *)EDRMetadata {
    %orig(DYYYShouldDisableAllHDR() ? nil : EDRMetadata);
}

- (CAEDRMetadata *)EDRMetadata {
    if (DYYYShouldDisableAllHDR()) {
        return nil;
    }
    return %orig;
}

%end

%hook CALayer

- (void)setHidden:(BOOL)hidden {
    %orig(DYYYShouldForceHideAvatarActionLayer(self) ? YES : hidden);
}

- (void)setContents:(id)contents {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? nil : contents);
}

- (void)setBackgroundColor:(CGColorRef)backgroundColor {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? UIColor.clearColor.CGColor : backgroundColor);
}

- (void)setOpaque:(BOOL)opaque {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? NO : opaque);
}

- (void)setBorderWidth:(CGFloat)borderWidth {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? 0.0 : borderWidth);
}

- (void)setBorderColor:(CGColorRef)borderColor {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? UIColor.clearColor.CGColor : borderColor);
}

- (void)setShadowOpacity:(float)shadowOpacity {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? 0.0f : shadowOpacity);
}

- (void)setShadowColor:(CGColorRef)shadowColor {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? UIColor.clearColor.CGColor : shadowColor);
}

- (void)addSublayer:(CALayer *)layer {
    DYYYPrepareAvatarActionSublayer(self, layer);
    %orig(layer);
}

- (void)insertSublayer:(CALayer *)layer atIndex:(unsigned int)index {
    DYYYPrepareAvatarActionSublayer(self, layer);
    %orig(layer, index);
}

- (void)insertSublayer:(CALayer *)layer below:(CALayer *)sibling {
    DYYYPrepareAvatarActionSublayer(self, layer);
    %orig(layer, sibling);
}

- (void)insertSublayer:(CALayer *)layer above:(CALayer *)sibling {
    DYYYPrepareAvatarActionSublayer(self, layer);
    %orig(layer, sibling);
}

- (void)setSublayers:(NSArray<CALayer *> *)sublayers {
    for (CALayer *layer in sublayers) {
        DYYYPrepareAvatarActionSublayer(self, layer);
    }
    %orig(sublayers);
}

- (void)setWantsExtendedDynamicRangeContent:(BOOL)wantsExtendedDynamicRangeContent {
    %orig(DYYYShouldDisableAllHDR() ? NO : wantsExtendedDynamicRangeContent);
}

- (BOOL)wantsExtendedDynamicRangeContent {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)setPreferredDynamicRange:(id)preferredDynamicRange {
    id standardDynamicRange = DYYYStandardCADynamicRange();
    %orig(DYYYShouldDisableAllHDR() && standardDynamicRange ? standardDynamicRange : preferredDynamicRange);
}

- (id)preferredDynamicRange {
    id preferredDynamicRange = %orig;
    if (DYYYShouldDisableAllHDR()) {
        id standardDynamicRange = DYYYStandardCADynamicRange();
        if (standardDynamicRange) {
            return standardDynamicRange;
        }
    }
    return preferredDynamicRange;
}

%end

%hook CAShapeLayer

- (void)setFillColor:(CGColorRef)fillColor {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? UIColor.clearColor.CGColor : fillColor);
}

- (void)setStrokeColor:(CGColorRef)strokeColor {
    %orig(DYYYShouldClearAvatarActionLayer(self) ? UIColor.clearColor.CGColor : strokeColor);
}

%end

// 直播间真实人数
%hook IESLiveUserSeqlistFragment

- (void)refreshVerticalUserCount:(id)arg1 horizontalUserCount:(id)arg2 trueValue:(NSInteger)trueValue {
    if ( trueValue > 0 && DYYYGetBool(@"DYYYEnableLiveRealCount") ) {
        NSString *realStr = [NSString stringWithFormat:@"%ld", (long)trueValue];
        %orig(realStr, realStr, trueValue);
    } else {
        %orig;
    }
}

%end

// 评论具体时间
%hook AWEDateTimeFormatter

+ (id)formattedDateForTimestamp:(double)timestamp {
    if (!DYYYGetBool(@"DYYYCommentExactTime")) return %orig(timestamp);
    return [NSString stringWithFormat:@"%.0f ", timestamp];
}

%end

%hook AWERLVirtualLabel

- (void)setText:(NSString *)text {
    if (!DYYYGetBool(@"DYYYCommentExactTime") || !text || text.length == 0) {
        %orig(text);
        return;
    }

    if ([text isEqualToString:@"回复"]) {
        %orig(@"");
        return;
    }

    NSError *error = nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"^(\\d{10,13})([\\s\\S]*)" options:0 error:&error];
    
    NSTextCheckingResult *match = [regex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];

    if (match) {
        NSString *rawTs = [text substringWithRange:[match rangeAtIndex:1]];
        NSString *suffix = [text substringWithRange:[match rangeAtIndex:2]];
        
        long long ts = [rawTs longLongValue];
        
        if (ts > 100000000000) {
            ts = ts / 1000;
        }
        
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:ts];
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        [formatter setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
        NSString *formattedDate = [formatter stringFromDate:date];
        
        NSString *newText = [NSString stringWithFormat:@"%@%@", formattedDate, suffix];
        %orig(newText);
    } else {
        %orig(text);
    }
}

%end

%group DYYYCommentExactTimeGroup
%hook AWECommentSwiftBizUI_CommentInteractionBaseLabel

- (void)setText:(NSString *)text {
    %orig(text); // 先让系统把文本赋上去
    
    if (!DYYYGetBool(@"DYYYCommentExactTime")) {
        return;
    }

    UILabel *label = (UILabel *)self;
    if (!text || text.length == 0) return;

    // --- 1. 拦截翻译文本，将其绝对定位在屏幕右侧 100 像素 ---
    if ([text isEqualToString:@"翻译"] || [text isEqualToString:@"隐藏翻译"]) {
        CGRect currentFrame = label.frame;
        CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
        // 重新计算 X 坐标：屏幕宽度 - 100 - 标签自身宽度
        currentFrame.origin.x = screenWidth - 100.0 - currentFrame.size.width;
        label.frame = currentFrame;
        return;
    }

    // --- 2. 拦截时间文本，如果不够宽则扩充宽度 ---
    UIFont *font = label.font;
    if (font) {
        CGFloat expectedWidth = ceilf([text sizeWithAttributes:@{NSFontAttributeName: font}].width);
        CGRect currentFrame = label.frame;
        
        // 如果当前宽度不够，并且不是尚未初始化的状态（>0），则强行修改并重新赋值
        if (currentFrame.size.width < expectedWidth && currentFrame.size.width > 0) {
            currentFrame.size.width = expectedWidth;
            label.frame = currentFrame; 
            label.clipsToBounds = NO;
        }
    }
}

- (void)setFrame:(CGRect)frame {
    if (!DYYYGetBool(@"DYYYCommentExactTime") || ![self respondsToSelector:@selector(text)]) {
        %orig(frame);
        return;
    }

    UILabel *label = (UILabel *)self;
    NSString *text = label.text;

    if (text && text.length > 0) {
        // --- 1. 拦截翻译文本，将其绝对定位在屏幕右侧 100 像素 ---
        if ([text isEqualToString:@"翻译"] || [text isEqualToString:@"隐藏翻译"]) {
            CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
            frame.origin.x = screenWidth - 100.0 - frame.size.width;
        } 
        // --- 2. 拦截时间文本，如果不够宽则扩充宽度 ---
        else if ([self respondsToSelector:@selector(font)]) {
            UIFont *font = label.font;
            if (font) {
                CGFloat expectedWidth = ceilf([text sizeWithAttributes:@{NSFontAttributeName: font}].width);
                if (frame.size.width < expectedWidth && frame.size.width > 0) {
                    frame.size.width = expectedWidth;
                    label.clipsToBounds = NO;
                }
            }
        }
    }

    %orig(frame);
}

%end
%end

// 前面的AWEDateTimeFormatter会导致图文视频展开时间文本变成时间戳，这里处理下
%hook YYLabel

// 1. Hook 富文本赋值方法 (核心)
- (void)setAttributedText:(NSAttributedString *)attributedText {
    if (!DYYYGetBool(@"DYYYCommentExactTime") || !attributedText || attributedText.length == 0) {
        %orig(attributedText);
        return;
    }

    NSString *plainText = [attributedText string];

    NSError *error = nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"^(\\d{10,13})" options:0 error:&error];
    NSTextCheckingResult *match = [regex firstMatchInString:plainText options:0 range:NSMakeRange(0, plainText.length)];

    if (match) {
        NSString *rawTs = [plainText substringWithRange:[match rangeAtIndex:1]];
        long long ts = [rawTs longLongValue];
        
        if (ts > 100000000000) {
            ts = ts / 1000;
        }
        
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:ts];
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        [formatter setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
        NSString *formattedDate = [formatter stringFromDate:date];
        
        NSMutableAttributedString *newAttrStr = [attributedText mutableCopy];
        [newAttrStr replaceCharactersInRange:[match rangeAtIndex:1] withString:formattedDate];
        
        %orig(newAttrStr);
    } else {
        %orig(attributedText);
    }
}

%end

// 禁用自动进入直播间
%hook AWELiveGuideElement

- (BOOL)enableAutoEnterRoom {
    if (DYYYGetBool(@"DYYYDisableAutoEnterLive")) {
        return NO;
    }
    return %orig;
}

- (BOOL)enableNewAutoEnter {
    if (DYYYGetBool(@"DYYYDisableAutoEnterLive")) {
        return NO;
    }
    return %orig;
}

%end

%hook AWEFeedChannelManager

- (void)reloadChannelWithChannelModels:(id)arg1 currentChannelIDList:(id)arg2 reloadType:(id)arg3 selectedChannelID:(id)arg4 {
    NSArray *channelModels = arg1;
    NSMutableArray *newChannelModels = [NSMutableArray array];
    NSArray *currentChannelIDList = arg2;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray *newCurrentChannelIDList = [NSMutableArray arrayWithArray:currentChannelIDList];

    if (!arg1 || !arg2) {
        %orig(arg1, arg2, arg3, arg4);
        return;
    }

    if (![channelModels isKindOfClass:[NSArray class]] || ![currentChannelIDList isKindOfClass:[NSArray class]]) {
        %orig(arg1, arg2, arg3, arg4);
        return;
    }

    if (channelModels.count == 0) {
        %orig(arg1, arg2, arg3, arg4);
        return;
    }

    for (AWEHPTopTabItemModel *tabItemModel in channelModels) {
        NSString *channelID = tabItemModel.channelID;
        BOOL isHideChannel = NO;

        if ([channelID isEqualToString:@"homepage_hot_container"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideHotContainer"];
        } else if ([channelID isEqualToString:@"homepage_follow"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideFollow"];
        } else if ([channelID isEqualToString:@"homepage_mall"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideMall"];
        } else if ([channelID isEqualToString:@"homepage_nearby"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideNearby"];
        } else if ([channelID isEqualToString:@"homepage_groupon"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideGroupon"];
        } else if ([channelID isEqualToString:@"homepage_tablive"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideTabLive"];
        } else if ([channelID isEqualToString:@"homepage_pad_hot"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHidePadHot"];
        } else if ([channelID isEqualToString:@"homepage_hangout"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideHangout"];
        } else if ([channelID isEqualToString:@"homepage_familiar"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideFriend"];
        } else if ([channelID isEqualToString:@"homepage_playlet_stream"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHidePlaylet"];
        } else if ([channelID isEqualToString:@"homepage_pad_cinema"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideCinema"];
        } else if ([channelID isEqualToString:@"homepage_pad_kids_v2"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideKidsV2"];
        } else if ([channelID isEqualToString:@"homepage_pad_game"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideGame"];
        } else if ([channelID isEqualToString:@"homepage_mediumvideo"]) {
            isHideChannel = [defaults boolForKey:@"DYYYHideMediumVideo"];
        }

        if (!isHideChannel) {
            [newChannelModels addObject:tabItemModel];
        } else {
            [newCurrentChannelIDList removeObject:channelID];
        }
    }

    %orig(newChannelModels, newCurrentChannelIDList, arg3, arg4);
}

%end

// === 新功能：横屏全屏禁用竖滑调音量/亮度（锁屏按钮保留不动） ===
// 老板需求：全屏左右两侧上下滑动调音量/亮度全部禁掉，锁屏按钮一直生效。
// 最终落地（真机日志实锤）：
// ① AWEDPlayerInteractionView 竖直 pan 不让 begin（[pan-block]，手势源头）；
// ② AWELandscapeVolumeBrightnessContainer 音量/亮度按钮强制 hidden（点不到激活不了）；
// ③ 隐形 MPVolumeView 私有滑杆触摸跟踪 + setValue 拦截（[slider-block]，音量真路径）；
// ④ AWESystemVolumnManager.setVolumeView: 接管时 userInteractionEnabled=NO（[vol-view]）。
// 横屏判定：当前活跃窗口宽>高即视为全屏/横屏（竖屏返回 NO，完全不拦）
static BOOL DYYYIsLandscapeFullscreenNow(void) {
    UIWindow *win = [DYYYUtils getActiveWindow];
    return win != nil && win.bounds.size.width > win.bounds.size.height;
}

// === 【v110】反向全屏「无 54321 倒计时 → 兜底切下一条」（仅反向横屏生效） ===
// 演进：
//   v108：尾判 + 1s 推页 → 17:21 与抖音自己切条重叠 → 一次跳两条（已废）。
//   v109：探针版实测抓到 54321 的载体是 AWELandscapeReminder（135x21，左下，文案「N秒后自动播放下一个」），
//         片尾约 5 秒前出现、到片尾消失；7 次进尾全出现 = 抖音正常切条；老板确认卡住时不会出现。
//   v110：精准判据 —— 只查 AWELandscapeReminder 可不可见（删掉 v109 的全树快照/类方法 dump/VC 链，避免探针过重闪退）。
// 判据：
//   ① 仅 gDYYYFSReverseActive && 横屏 生效；竖屏/正向全屏一律不碰。
//   ② 进尾 6s 窗口内每 0.35s 查一次 AWELandscapeReminder 是否可见；见到就记住时间。
//   ③ 引擎播完 loop（cur 从 >3 回到 <1.5）时：
//        - 本尾窗见过 54321 → 抖音会自己切，不插手（零风险，不会双切）；
//        - 没见过 54321 → 判定卡住重播 → 等 0.6s 复核抖音是否自己切了（新引擎/同引擎换片）→ 没切才推页。
//   ④ 推页失败（手势中/未找到容器/末页）0.5s 间隔最多重试 4 次；推后 1.2s 复核换条与翻页：
//      页已翻只是内容未换时绝不补推（防一次跳两条），页未翻也未换条才补推一次。
// 日志前缀 [revnext]，走 DYYYSpeedDiag 门控。全部状态只在主线程读写。
// 历史勿再试：AVPlayer 播完通知 / AutoPlay 7 SEL / canAutoPlayNextAweme: / 9 个播完切条 SEL /
//   补发 UIDeviceOrientationDidChangeNotification（会把反向全屏拨回竖屏）。
// ⚠️ 手势与方向修复（v61/v62 横屏音量区判据、反向全屏方向强转）保持不动。
#define DYYY_PROG_SEL_NAME "player:updatePlayTime:canPlayTime:totalTime:"
typedef void (*DYYYProgIMP)(id, SEL, id, double, double, double);

#define DYYY_PROG_MAX_HOOKED 128

// 【v115】每个被钩类独立 trampoline（imp_implementationWithBlock 绑定各自的 oldImp）。
// 旧实现所有类共用一个 thunk，orig 靠 object_getClass(self) 反查 class→oldImp 表：
// 子类原实现内部若调 [super 同方法]（父类也被钩），父类那次派发进 thunk 后按 self 的类反查，
// 又拿回子类 oldImp → 子类 orig → [super] → 死循环爆栈（IPS 证据：AwemeCore ca3ded8 ↔ DYYY 反复 500+ 帧，
// "设置→喜欢" 页面必现）。改为按类绑定后，super 链每层各拿自己的 orig，自然终止。
// 另加线程内同类重入保护：任何形态的自递归（如原实现回调同对象同 selector）直接拦截，绝不爆栈。
#define DYYY_PROG_ACTIVE_MAX 16
static __thread const void *dyyyProgActiveStack[DYYY_PROG_ACTIVE_MAX];
static __thread int dyyyProgActiveTop = 0;
static volatile int dyyyProgRecursionGuards = 0;

static void DYYYProgObserve(id host, id player, double cur, double canPlay, double total);

static void DYYYProgInvokeOrig(Class cls, SEL sel, IMP orig, id self, id player, double cur, double canPlay, double total) {
    for (int i = 0; i < dyyyProgActiveTop; i++) {
        if (dyyyProgActiveStack[i] == (__bridge const void *)cls) {
            __sync_fetch_and_add(&dyyyProgRecursionGuards, 1);
            return;
        }
    }
    BOOL pushed = NO;
    if (dyyyProgActiveTop < DYYY_PROG_ACTIVE_MAX) {
        dyyyProgActiveStack[dyyyProgActiveTop++] = (__bridge const void *)cls;
        pushed = YES;
    }
    if (orig) {
        ((DYYYProgIMP)orig)(self, sel, player, cur, canPlay, total);
    }
    if (pushed) {
        dyyyProgActiveTop--;
    }
    DYYYProgObserve(self, player, cur, canPlay, total);
}

// 【v116】引擎表合并：原先 dyyyProgEngs(8 槽「谁在播」) 与 dyyyTailEngs(10 槽「尾窗状态」) 是两张表、
//   每次进度回调各扫一遍。合并为一张（10 槽，含尾窗字段），少一份状态、少一次遍历；
//   且非反向全屏时直接返回，不再维护表/打日志（推页判定只发生在反向全屏内）。
//   判「抖音自己切没切」只认「同引擎总长变了」或「其它引擎确实在播另一条片（有实际进度）」。
#define DYYY_PROG_ENG_MAX 10
typedef struct {
    uintptr_t ptr;
    double total;
    double lastCur;
    NSTimeInterval lastSeen;
    NSTimeInterval tailStartAt;   // 本轮进入尾窗的时间（0 = 未进尾 / 已出结论）
    double tailStartRem;          // 进入尾窗时的剩余秒数（判断本窗口是否覆盖了 54321 出现区间）
    BOOL handled;                 // 本轮 loop 已判定过（防重复触发）
    BOOL remLogged;               // 本尾窗是否已记过「见54321」（原先全局一个，多引擎交错会重复打日志）
} DYYYProgEngSlot;
static DYYYProgEngSlot dyyyProgEngs[DYYY_PROG_ENG_MAX];
static BOOL dyyyProgEngsDirty = NO;

// 查/分配引擎槽；只分配空槽并打「新引擎」一行（不再与「引擎表 +0x」重复打两行）
static DYYYProgEngSlot *DYYYProgEngSlotFor(uintptr_t ptr, double total, NSTimeInterval now, id host) {
    for (int i = 0; i < DYYY_PROG_ENG_MAX; i++) {
        if (dyyyProgEngs[i].ptr == ptr) {
            return &dyyyProgEngs[i];
        }
    }
    int slot = -1;
    for (int i = 0; i < DYYY_PROG_ENG_MAX; i++) {
        if (dyyyProgEngs[i].ptr == 0) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        slot = 0;
        for (int i = 1; i < DYYY_PROG_ENG_MAX; i++) {
            if (dyyyProgEngs[i].lastSeen < dyyyProgEngs[slot].lastSeen) {
                slot = i;
            }
        }
    }
    DYYYProgEngSlot *ne = &dyyyProgEngs[slot];
    memset(ne, 0, sizeof(*ne));
    ne->ptr = ptr;
    ne->total = total;
    ne->lastCur = -1;
    ne->lastSeen = now;
    dyyyProgEngsDirty = YES;
    DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 新引擎 0x%lx total=%.2f 来自%@",
                  (unsigned long)ptr, total, NSStringFromClass([host class])]);
    return ne;
}

static BOOL DYYYProgEngTotalChanged(uintptr_t ptr, double baseTotal) {
    for (int i = 0; i < DYYY_PROG_ENG_MAX; i++) {
        if (dyyyProgEngs[i].ptr == ptr) {
            return fabs(dyyyProgEngs[i].total - baseTotal) > 0.6;
        }
    }
    return NO;
}

// v112 复核判据：抖音是否已自己切下一条。
//  ① 当前引擎 ptr 的总长变了（同引擎换片）= 已切；
//  ② 其它引擎在 loop 之后有新报数且确实在播另一条（lastCur 已离开起点并明显早于片尾）= 已切；
//  预加载引擎换片时 lastCur 贴近 0（日志实证 cur=0.18），不算已切，避免把卡住误判成「抖音已切」而漏推。
static BOOL DYYYProgEngSwitched(uintptr_t basePtr, double baseTotal, NSTimeInterval since) {
    if (DYYYProgEngTotalChanged(basePtr, baseTotal)) {
        return YES;
    }
    for (int i = 0; i < DYYY_PROG_ENG_MAX; i++) {
        DYYYProgEngSlot e = dyyyProgEngs[i];
        if (e.ptr == 0 || e.ptr == basePtr) {
            continue;
        }
        if (e.lastSeen <= since + 0.01) {
            continue;
        }
        if (fabs(e.total - baseTotal) <= 0.6) {
            continue;
        }
        if (e.lastCur >= 0.5 && e.lastCur < e.total - 1.0) {
            return YES;
        }
    }
    return NO;
}

static CGFloat dyyyProgLastTargetOffset = -1;

// v113：推页复核专用（不被「同引擎换片」清掉；修 v112 日志里「页已翻=0 目标=-1」的误判，杜绝补推跳两条）
static CGFloat dyyyPushCheckFrom = -1;
static CGFloat dyyyPushCheckOffset = -1;
static CGFloat dyyyPushCheckStep = 0;

// 找全屏分页容器（横屏 feed 的 collectionView）
static UIScrollView *DYYYProgFindPager(CGFloat *stepOut) {
    UIWindow *win = [DYYYUtils getActiveWindow];
    if (!win) {
        return nil;
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:win];
    UIScrollView *best = nil;
    CGFloat bestArea = 0;
    CGFloat bestStep = 0;
    int guard = 0;
    while (stack.count > 0 && guard++ < 8000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)v;
            CGSize b = sv.bounds.size;
            CGSize cs = sv.contentSize;
            if (b.width > 120.0 && b.height > 120.0) {
                BOOL vScroll = (cs.height > b.height * 1.5 && cs.width <= b.width * 1.3);
                BOOL hScroll = (cs.width > b.width * 1.5 && cs.height <= b.height * 1.3);
                if (vScroll || hScroll) {
                    CGFloat area = b.width * b.height;
                    if (area > bestArea) {
                        bestArea = area;
                        best = sv;
                        bestStep = vScroll ? b.height : b.width;
                    }
                }
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    if (stepOut) {
        *stepOut = bestStep;
    }
    return best;
}

static BOOL DYYYProgAdvancePage(NSString **detailOut) {
    CGFloat step = 0;
    UIScrollView *sv = DYYYProgFindPager(&step);
    if (!sv || step < 50.0) {
        if (detailOut) *detailOut = @"未找到翻页容器";
        return NO;
    }
    CGSize b = sv.bounds.size;
    CGSize cs = sv.contentSize;
    CGPoint off = sv.contentOffset;
    BOOL vertical = (cs.height > b.height * 1.5);
    CGFloat maxOffset = vertical ? (cs.height - b.height) : (cs.width - b.width);
    CGFloat cur = vertical ? off.y : off.x;
    if (sv.isTracking || sv.isDragging || sv.isDecelerating) {
        if (detailOut) *detailOut = @"用户手势中，本次不推";
        return NO;
    }
    // v114：旧目标若明显在当前实际位置之后（用户滑回上一条 / 上次推页未到位）→ 以当前实际位置为基，
    //       绝不能用旧目标把「当前页的下一条」跨过去
    if (dyyyProgLastTargetOffset > cur + step * 0.6) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 推页基座校正：旧目标%.0f 实际%.0f → 以实际位置为基", dyyyProgLastTargetOffset, cur]);
        dyyyProgLastTargetOffset = cur;
    }
    CGFloat base = cur;
    if (dyyyProgLastTargetOffset > base) {
        base = dyyyProgLastTargetOffset;
    }
    // v114：页号用 floor(带 0.25 页容差)，避免分页动画中途按 round 误算到下一页
    CGFloat curPage = floor((base + step * 0.25) / step);
    CGFloat target = (curPage + 1) * step;
    if (target > maxOffset + 1.0) {
        if (detailOut) *detailOut = [NSString stringWithFormat:@"已是末页 cur=%.0f max=%.0f", cur, maxOffset];
        return NO;
    }
    dyyyProgLastTargetOffset = target;
    dyyyPushCheckFrom = cur;
    dyyyPushCheckOffset = target;
    dyyyPushCheckStep = step;
    if (vertical) {
        [sv setContentOffset:CGPointMake(off.x, target) animated:YES];
    } else {
        [sv setContentOffset:CGPointMake(target, off.y) animated:YES];
    }
    if (detailOut) {
        *detailOut = [NSString stringWithFormat:@"%@ %@ cur=%.0f→%.0f step=%.0f max=%.0f",
                      NSStringFromClass([sv class]), vertical ? @"纵向" : @"横向", cur, target, step, maxOffset];
    }
    return YES;
}

// 【v116】推页失败诊断：把当前窗口里最大的 3 个滚动容器（类/尺寸/内容尺寸/偏移）记一行，
//   仅在推页首次失败时输出。v115 日志里「设置→喜欢」列表页两次卡住都败在「未找到翻页容器」，
//   下次复现可据这一行判断是该页容器尺寸不满足判据、还是容器类型/层级不同。
static NSString *DYYYProgPagerCandidatesSummary(void) {
    UIWindow *win = [DYYYUtils getActiveWindow];
    if (!win) {
        return @"[revnext] 候选滚动容器：无活动窗口";
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:win];
    NSMutableArray<UIScrollView *> *found = [NSMutableArray array];
    int guard = 0;
    while (stack.count > 0 && guard++ < 8000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)v;
            if (sv.bounds.size.width > 60.0 && sv.bounds.size.height > 60.0) {
                [found addObject:sv];
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    [found sortUsingComparator:^NSComparisonResult(UIScrollView *a, UIScrollView *b) {
        CGFloat aa = a.bounds.size.width * a.bounds.size.height;
        CGFloat bb = b.bounds.size.width * b.bounds.size.height;
        if (aa > bb) return NSOrderedAscending;
        if (aa < bb) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableString *s = [NSMutableString stringWithFormat:@"[revnext] 候选滚动容器 %lu 个:", (unsigned long)found.count];
    for (NSUInteger i = 0; i < found.count && i < 3; i++) {
        UIScrollView *sv = found[i];
        [s appendFormat:@" %@ b=%.0fx%.0f cs=%.0fx%.0f off=(%.0f,%.0f)",
         NSStringFromClass([sv class]), sv.bounds.size.width, sv.bounds.size.height,
         sv.contentSize.width, sv.contentSize.height, sv.contentOffset.x, sv.contentOffset.y];
    }
    return s;
}

// === 54321 监测（仅主线程） ===
// v116：尾部状态已并入 dyyyProgEngs；dyyyRemLastSeenAt/PollAt 仍全局（54321 可见性是屏幕级事实），
// 「是否已记过看到54321」改为每引擎槽的 remLogged。
static NSTimeInterval dyyyRemLastSeenAt = 0;   // 54321 最近一次可见时间
static NSTimeInterval dyyyRemLastPollAt = 0;   // 上次轮询时间（节流）

// 精准查 54321：只找 AWELandscapeReminder 这一个类是否可见，不做全树快照/文字收集
static BOOL DYYYRemVisibleNow(void) {
    Class remCls = NSClassFromString(@"AWELandscapeReminder");
    if (!remCls) {
        return NO;
    }
    UIWindow *win = [DYYYUtils getActiveWindow];
    if (!win) {
        return NO;
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:win];
    int guard = 0;
    while (stack.count > 0 && guard++ < 3000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (v.hidden || v.alpha < 0.05) {
            continue;   // 隐藏子树直接剪枝
        }
        if ([v isKindOfClass:remCls] && v.window != nil) {
            return YES;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return NO;
}

static void DYYYProgStuckPush(id player, double total, NSTimeInterval loopAt, int attempt);

// 无 54321 卡住后的推页 + 复核 + 重试
static void DYYYProgStuckPush(id player, double total, NSTimeInterval loopAt, int attempt) {
    if (!(gDYYYFSReverseActive && DYYYIsLandscapeFullscreenNow())) {
        return;
    }
    uintptr_t ptr = (uintptr_t)player;
    if (DYYYProgEngSwitched(ptr, total, loopAt)) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 复核：抖音已自己切下一条 → 不推页 (try=%d)", attempt]);
        return;
    }
    NSString *detail = nil;
    BOOL ok = DYYYProgAdvancePage(&detail);
    if (ok) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 无54321卡住 → 推页：%@ (try=%d)",
                      detail ?: @"?", attempt]);
    } else if (attempt == 0) {
        // v116：失败日志由「每次重试一条（5 条）」压成「首败一条 + 终败一条」，并附候选容器摘要便于定位
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 无54321卡住 → 推页失败：%@（0.5s 重试，至多 4 次）",
                      detail ?: @"?"]);
        DYYYSpeedDiag(DYYYProgPagerCandidatesSummary());
    }
    if (!ok) {
        if (attempt < 4) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                DYYYProgStuckPush(player, total, loopAt, attempt + 1);
            });
        } else {
            DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 推页连续失败 %d 次，放弃本轮：%@", attempt, detail ?: @"?"]);
        }
        return;
    }
    // 推后 1.2s 复核：换条 / 页是否翻动
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!(gDYYYFSReverseActive && DYYYIsLandscapeFullscreenNow())) {
            return;
        }
        BOOL sw = DYYYProgEngSwitched(ptr, total, loopAt);
        CGFloat step = 0;
        UIScrollView *sv = DYYYProgFindPager(&step);
        CGFloat curOff = -1;
        if (sv) {
            CGSize b = sv.bounds.size, cs = sv.contentSize;
            curOff = (cs.height > b.height * 1.5) ? sv.contentOffset.y : sv.contentOffset.x;
        }
        // v113：复核只用推页时记下的独立变量（dyyyProgLastTargetOffset 会被同引擎换片清 -1）
        CGFloat chkStep = (dyyyPushCheckStep > 0 ? dyyyPushCheckStep : step);
        BOOL movedTarget = (sv != nil && dyyyPushCheckOffset >= 0 && fabs(curOff - dyyyPushCheckOffset) <= chkStep * 0.6);
        BOOL movedPast = (sv != nil && dyyyPushCheckFrom >= 0 && curOff > dyyyPushCheckFrom + chkStep * 0.4);
        BOOL moved = (movedTarget || movedPast);
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 推页 1.2s 复核 换条=%d 页已翻=%d 容器=%@ offset=%.0f 目标=%.0f 起点=%.0f",
                      (int)sw, (int)moved, sv ? NSStringFromClass([sv class]) : @"无", curOff, dyyyPushCheckOffset, dyyyPushCheckFrom]);
        if (!sw && !moved && attempt < 1) {
            DYYYSpeedDiag(@"[revnext] 页未翻也未换条 → 补推一次");
            DYYYProgStuckPush(player, total, loopAt, attempt + 1);
        } else if (!sw && moved) {
            DYYYSpeedDiag(@"[revnext] 页已翻但未换条 → 不补推（防一次跳两条），交给抖音接上");
        }
    });
}

static void DYYYProgObserve(id host, id player, double cur, double canPlay, double total) {
    if (![NSThread isMainThread]) {
        if (gDYYYFSReverseActive) {
            dispatch_async(dispatch_get_main_queue(), ^{
                DYYYProgObserve(host, player, cur, canPlay, total);
            });
        }
        return;
    }
    if (!player || !isfinite(cur) || !isfinite(total) || total <= 1.0 || cur < 0.0 || cur > total + 5.0) {
        return;
    }
    // v116：非反向全屏不维护引擎表、不查 54321（推页判定只发生在反向全屏内）；
    //   退出反向全屏时清表一次（原版每回调 memset，现在只在状态脏时清）
    if (!(gDYYYFSReverseActive && DYYYIsLandscapeFullscreenNow())) {
        if (dyyyProgEngsDirty) {
            memset(dyyyProgEngs, 0, sizeof(dyyyProgEngs));
            dyyyProgEngsDirty = NO;
        }
        return;
    }
    uintptr_t ptr = (uintptr_t)player;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    DYYYProgEngSlot *e = DYYYProgEngSlotFor(ptr, total, now, host);
    if (fabs(e->total - total) > 0.6) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 同引擎换片 0x%lx total %.2f→%.2f cur=%.2f",
                      (unsigned long)ptr, e->total, total, cur]);
        e->total = total;
        e->tailStartAt = 0;
        e->tailStartRem = 0;
        e->handled = NO;
        e->remLogged = NO;
        e->lastCur = -1;
        dyyyProgLastTargetOffset = -1;
    }

    // loop = 从片尾（lastCur 在 total 1.5s 内）掉回开头；加 lastCur>=total-1.5 排除用户手动拖回开头误判
    double dyyyPrevCur = e->lastCur;
    NSTimeInterval dyyyPrevSeen = e->lastSeen;
    BOOL looped = (e->lastCur >= total - 1.5 && e->lastCur > 3.0 && cur < 1.5);
    e->lastSeen = now;
    e->lastCur = cur;
    double remain = total - cur;

    if (looped && !e->handled) {
        e->handled = YES;
        BOOL sawRem = (e->tailStartAt > 0 && dyyyRemLastSeenAt >= e->tailStartAt);
        if (!sawRem) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 播完loop + 未见54321 → 判定卡住重播 0x%lx total=%.2f → 0.6s 后复核推页",
                          (unsigned long)ptr, total]);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                DYYYProgStuckPush(player, total, now, 0);
            });
        }
        // 见过 54321：抖音自己切，静默不插手（v116：结论已由「看到54321」行给出，不再重复打一行）
        e->tailStartAt = 0;
    }

    // v113 重新武装：离开片尾区域（如手动滑回上一条 / 推页后回头重播）→ 复位本轮结论，下次进尾重新判定
    // v116：静默复位（正常每条视频系统自切后都会走到这里，日志无信息量）
    if (remain > 8.0 && e->handled) {
        e->handled = NO;
        e->tailStartAt = 0;
        e->tailStartRem = 0;
        e->remLogged = NO;
    }

    if (remain <= 6.0 && remain >= -0.5 && !e->handled) {
        if (e->tailStartAt <= 0) {
            e->tailStartAt = now;
            e->tailStartRem = remain;
            e->remLogged = NO;
            DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 进尾6s 0x%lx cur=%.2f/%.2f canPlay=%.2f rem=%.2f",
                          (unsigned long)ptr, cur, total, canPlay, remain]);
        }
        // v116：本尾窗已见 54321 后停止 0.35s 全树轮询（见到一次已足够判定「抖音会自切」）
        if (dyyyRemLastSeenAt < e->tailStartAt && now - dyyyRemLastPollAt >= 0.35) {
            dyyyRemLastPollAt = now;
            if (DYYYRemVisibleNow()) {
                dyyyRemLastSeenAt = now;
                if (!e->remLogged) {
                    e->remLogged = YES;
                    DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 看到54321（AWELandscapeReminder 可见）rem=%.2f 0x%lx",
                                  remain, (unsigned long)ptr]);
                }
            }
        }
        // v117 提前判定（按视频剩余时间）：54321 出现区间为 rem≈3.3~5.9（v115/v116 实证），
        //   尾窗起点 rem>=5.0 已完整覆盖；阈值从 3.5 收紧到 1.5 视频秒（1.5x 下约 1.0 秒真实
        //   + 0.3s 复核 ≈ 提前 1.2~1.3 秒），修正 v114/v116 提前两三秒跳的问题。
        //   若此窗口因进度回调稀疏错过，仍有「播完 loop + 0.6s 复核」兜底，不会失效。
        if (e->tailStartAt > 0 && e->tailStartRem >= 5.0 &&
            remain <= 1.5 && remain > 0.3 &&
            dyyyRemLastSeenAt < e->tailStartAt &&
            dyyyPrevCur > 0.0 && cur > dyyyPrevCur + 0.05 && now - dyyyPrevSeen < 1.5) {
            e->handled = YES;
            DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 进尾起rem=%.1f 至rem=%.2f 未见54321（进度在前进）→ 提前判定无倒计时，0.3s 后复核推页 0x%lx",
                          e->tailStartRem, remain, (unsigned long)ptr]);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                DYYYProgStuckPush(player, total, now, 0);
            });
            e->tailStartAt = 0;
        }
    }
}

// 安装：全类扫描「自己 method list 里就有这个 SEL」的类，逐个签名校验后钩上（v70 教训：不能猜类名）。
static void DYYYAPInstallReverseNextProgressHooks(void) {
    static BOOL sStarted = NO;
    if (sStarted) {
        return;
    }
    sStarted = YES;
    SEL sel = sel_registerName(DYYY_PROG_SEL_NAME);
    int clsCount = objc_getClassList(NULL, 0);
    if (clsCount <= 0) {
        DYYYSpeedDiag(@"[revnext] objc_getClassList 失败，进度钩未装");
        return;
    }
    Class *all = (Class *)malloc(sizeof(Class) * (size_t)clsCount);
    if (!all) {
        return;
    }
    clsCount = objc_getClassList(all, clsCount);
    NSMutableArray<NSValue *> *targets = [NSMutableArray array];
    for (int i = 0; i < clsCount; i++) {
        Class cls = all[i];
        const char *nm = class_getName(cls);
        if (!nm || nm[0] == '_' || strchr(nm, '.')) {
            continue;   // 跳过 _ 开头 / Swift 命名类
        }
        unsigned int mcount = 0;
        Method *ms = class_copyMethodList(cls, &mcount);
        if (!ms) {
            continue;
        }
        for (unsigned int j = 0; j < mcount; j++) {
            if (method_getName(ms[j]) != sel) {
                continue;
            }
            char rt[8] = {0};
            method_getReturnType(ms[j], rt, sizeof(rt));
            BOOL ok = (rt[0] == 'v') && (method_getNumberOfArguments(ms[j]) == 6);
            if (ok) {
                for (unsigned int a = 3; a <= 5; a++) {
                    char *t = method_copyArgumentType(ms[j], a);
                    if (!t || t[0] != 'd') {
                        ok = NO;
                    }
                    if (t) {
                        free(t);
                    }
                }
            }
            if (ok) {
                [targets addObject:[NSValue valueWithPointer:(__bridge void *)cls]];
            }
            break;
        }
        free(ms);
    }
    free(all);
    void (^install)(void) = ^{
        int hooked = 0;
        NSMutableString *names = [NSMutableString string];
        for (NSValue *v in targets) {
            if (hooked >= DYYY_PROG_MAX_HOOKED) {
                break;
            }
            Class cls = (Class)[v pointerValue];
            __block IMP oldImp = NULL;
            IMP newImp = imp_implementationWithBlock(^(id self, id player, double cur, double canPlay, double total) {
                DYYYProgInvokeOrig(cls, sel, oldImp, self, player, cur, canPlay, total);
            });
            MSHookMessageEx(cls, sel, newImp, &oldImp);
            if (oldImp) {
                hooked++;
                if (names.length > 0) {
                    [names appendString:@","];
                }
                [names appendFormat:@"%s", class_getName(cls)];
            }
        }
        // v116：77 行「进度钩已挂 xxx」合并为一行（类名逗号分隔），启动噪音 77 行 → 1 行
        DYYYSpeedDiag([NSString stringWithFormat:@"[revnext] 进度钩安装完成 共 %d 个类（候选=%lu）：%@",
                      hooked, (unsigned long)targets.count, names]);
    };
    if ([NSThread isMainThread]) {
        install();
    } else {
        dispatch_async(dispatch_get_main_queue(), install);
    }
}


static UIInterfaceOrientation DYYYDiagInterfaceOrientation(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] &&
                scene.activationState == UISceneActivationStateForegroundActive) {
                return ((UIWindowScene *)scene).interfaceOrientation;
            }
        }
    }
    return (UIInterfaceOrientation)[UIApplication sharedApplication].statusBarOrientation;
}


// DYYY 自己边缘手势（DYYYVideoGesture）打标：置 YES 表示本次亮度/音量设置来自
// DYYY 边缘手势，效果层拦截 hook 要放行（横屏下边缘手势已禁用，此打标为竖屏路径保留）
static BOOL dyyyTagBrightFromDYYYGesture = NO;
static BOOL dyyyTagVolumeFromDYYYGesture = NO;

// === 全屏大返回键：原生返回按钮热区扩大 ===
// 返回按钮 = AWENoxusHighlightButton（日志实锤：重写 touches 自行处理点击，
// 无 target-action、无 tap 手势，sendActions/直调/手势直调全部无效——
// 模拟事件这条路整个封死）。最终方案：hook pointInside: 把热区外扩 60pt
// （约 24pt 按钮 -> 144pt 见方），触摸链路 100% 原生，不存在挡按钮/转发问题。
// 热区抢到相邻按钮点击无所谓（老板确认）。默认直接生效，无开关。
%hook AWENoxusHighlightButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    // ⚠️ 必须写成"先赋值再用"：%orig 出现在 if(...) 表达式位置是 Logos 边缘用法，
    // 同一文件里再新增别的 pointInside:withEvent: hook（如弹幕穿透）会改变 Logos
    // 对同签名方法的生成路径，把它触发成畸形 wrapper（v29 实测：报
    // expected expression / use of undeclared identifier 'self'，行号指到这附近）。
    // 赋值语句位置是 %orig 最标准的用法，不受影响。
    BOOL origInside = %orig;
    if (origInside) {
        return YES;
    }
    const CGFloat expand = 60.0;
    CGRect big = CGRectMake(-expand, -expand,
                            self.bounds.size.width + expand * 2,
                            self.bounds.size.height + expand * 2);
    if (!CGRectContainsPoint(big, point)) {
        return NO;
    }
    static NSTimeInterval dyyyLastBigBackLog = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - dyyyLastBigBackLog > 1.0) {
        dyyyLastBigBackLog = now;
        DYYYSpeedDiag([NSString stringWithFormat:@"[big-back] 热区命中 %@ bounds=%@",
            NSStringFromClass([self class]), NSStringFromCGRect(self.bounds)]);
    }
    return YES;
}
%end

%hook AWELandscapeFeedViewController
- (void)viewDidLoad {
    %orig;

    // 尝试优先走属性
    gFeedCV = self.collectionView;

    // 保险起见再fallback,遍历 subviews
    if (!gFeedCV) {
        gFeedCV = [DYYYUtils findSubviewOfClass:[UICollectionView class] inContainer:self.view];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    // v57：删掉 v56 的 0.35s 延迟重扫 —— 实测证明横屏里根本找不到独立播放器 VC
    //（候选恒为 vis=-1 的白名单类），延迟重扫只是白跑一轮遍历；横屏的 1.5 由
    // 引擎层 setter 钳制 + 起播时刻复核保证，与此处无关。
    DYYYReapplySpeedToCurrentPlayer(@"landscape");
}
%end

// 效果层拦截 ①：横屏时吞掉原生竖滑调亮度（竖屏不碰；DYYY 自己的边缘手势打标放行）
%hook UIScreen
- (void)setBrightness:(CGFloat)brightness {
    static NSTimeInterval dyyyLastBrightLog = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - dyyyLastBrightLog > 0.5) {
        dyyyLastBrightLog = now;
        DYYYSpeedDiag([NSString stringWithFormat:@"[bright-set] src=%@ val=%.3f landscape=%d",
            dyyyTagBrightFromDYYYGesture ? @"DYYY边缘手势" : @"抖音原生/其他",
            brightness, DYYYIsLandscapeFullscreenNow()]);
    }
    if (!dyyyTagBrightFromDYYYGesture && DYYYIsLandscapeFullscreenNow()) {
        dyyyTagBrightFromDYYYGesture = NO;
        return; // 原生竖滑调亮度：吞掉，不执行 %orig
    }
    dyyyTagBrightFromDYYYGesture = NO;
    %orig;
}
%end

// 效果层拦截 ②：横屏时吞掉原生竖滑调音量（硬件音量键走 mediaserverd，不经过本进程此调用，不受影响）
%hook AVSystemController
- (BOOL)setVolumeTo:(float)value forCategory:(NSString *)category {
    static NSTimeInterval dyyyLastVolLog = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - dyyyLastVolLog > 0.5) {
        dyyyLastVolLog = now;
        DYYYSpeedDiag([NSString stringWithFormat:@"[vol-set] src=%@ val=%.3f cat=%@ landscape=%d",
            dyyyTagVolumeFromDYYYGesture ? @"DYYY边缘手势" : @"抖音原生/其他",
            value, category, DYYYIsLandscapeFullscreenNow()]);
    }
    if (!dyyyTagVolumeFromDYYYGesture && DYYYIsLandscapeFullscreenNow()) {
        dyyyTagVolumeFromDYYYGesture = NO;
        return YES; // 原生竖滑调音量：吞掉，假装设置成功
    }
    dyyyTagVolumeFromDYYYGesture = NO;
    return %orig;
}
%end

// [slider-block] 音量真·真凶兜底：vscan 实锤 AWESystemVolumnManager 持有 volumnViewSlider
// （系统私有 MPVolumeView 的滑杆），且 setVolumn: 钩上后零命中 → 抖音是把隐形 MPVolumeView
// 盖在原按钮位置、slider 直接吃触摸（UISlider 走 UIControl 触摸跟踪，不是手势识别器，
// pan-block 拦不到；也不走 manager 的 setVolumn:）。双管齐下：
// ① beginTracking：横屏下 MPVolumeSlider 实例直接拒绝触摸跟踪 → 拖不动；
// ② setValue:/setValue:animated:：横屏下 MPVolumeSlider 实例吞掉 → 程序化设置也死。
// 全部按 isKindOfClass:MPVolumeSlider 过滤，普通 slider（UI 状态条等）完全不受影响。
static Class dyyyMPVolumeSliderClass(void) {
    static Class cls;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cls = NSClassFromString(@"MPVolumeSlider"); });
    return cls;
}

static BOOL dyyyIsSystemVolumeSlider(UISlider *slider) {
    Class cls = dyyyMPVolumeSliderClass();
    return cls && [slider isKindOfClass:cls];
}

%hook UISlider
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    if (DYYYIsLandscapeFullscreenNow() && dyyyIsSystemVolumeSlider(self)) {
        static NSTimeInterval dyyyLastSliderTouchLog = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - dyyyLastSliderTouchLog > 0.5) {
            dyyyLastSliderTouchLog = now;
            DYYYSpeedDiag(@"[slider-block] MPVolumeSlider 触摸跟踪已拦（横屏）");
        }
        return NO;
    }
    return %orig;
}
- (void)setValue:(float)value {
    if (DYYYIsLandscapeFullscreenNow() && dyyyIsSystemVolumeSlider(self)) {
        static NSTimeInterval dyyyLastSliderSetLog = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - dyyyLastSliderSetLog > 0.5) {
            dyyyLastSliderSetLog = now;
            DYYYSpeedDiag([NSString stringWithFormat:@"[slider-block] MPVolumeSlider setValue:%.3f 已拦（横屏）", value]);
        }
        return;
    }
    %orig;
}
- (void)setValue:(float)value animated:(BOOL)animated {
    if (DYYYIsLandscapeFullscreenNow() && dyyyIsSystemVolumeSlider(self)) {
        static NSTimeInterval dyyyLastSliderSetALog = 0;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (now - dyyyLastSliderSetALog > 0.5) {
            dyyyLastSliderSetALog = now;
            DYYYSpeedDiag([NSString stringWithFormat:@"[slider-block] MPVolumeSlider setValue:%.3f animated:%d 已拦（横屏）", value, animated]);
        }
        return;
    }
    %orig;
}
%end

// ③ 咽喉点补刀：AWESystemVolumnManager.setVolumeView: 是抖音把音量视图交给 manager 的唯一入口
// （vscan 实锤 setVolumeView:/volumeView/p_createVolumeView）。接管瞬间直接把整个视图
// userInteractionEnabled=NO：触摸根本到不了 slider（哪怕 MPVolumeSlider 重写了
// setValue/beginTracking 也无效）。竖屏不碰（本钩子只在它设置视图时执行一次，无横竖屏门控——
// 该视图本来就只在横屏全屏用；若后续发现竖屏受影响再加门控）。
%hook AWESystemVolumnManager
- (void)setVolumeView:(UIView *)view {
    %orig;
    if (view && !view.userInteractionEnabled) {
        return;
    }
    if (view) {
        view.userInteractionEnabled = NO;
        DYYYSpeedDiag(@"[vol-view] setVolumeView: 接管，userInteractionEnabled=NO");
    }
}
%end

// === 横屏竖滑手势拦截（v61 收窄：只拦亮度/音量按钮区域）===
// 【来历】2026-09-04（commit 41a9922）为"按钮 hidden 后原位置点一下+竖滑仍能真调音量"
//   加了【无差别】拦截：横屏下任何 |vel.y| > |vel.x| 的 pan 一律 return NO。
// 【2026-10-27 实机日志实锤它误杀切条】
//   07:33:47 [reapply:landscape] 精确命中 → 07:34:41 [pan-block] vel=(64,-408)
//   → 07:34:43 [pan-block] vel=(64,280)，两次竖滑全被拒，其后无任何切条记录。
//   return NO 的后果是【事件根本进不了抖音的手势识别器】⇒ 原生也切不了下一条。
//   老板体感"有时候划不了" = 斜划（x 分量大）能过、正着上下划就死。
// 【v61 判据】只拦「起点落在 AWELandscapeVolumeBrightnessContainer（亮度/音量按钮容器，
//   [gscan] 实锤 frame x=59 / x=837，各 36x36）外扩 30pt 区域内」的 pan，其余一律放行。
//   容器实例由下方 AWELandscapeVolumeBrightnessContainer hook 用【弱表】登记
//   （didMoveToWindow 时）；我们只 hidden 不 remove，frame/superview 仍在，判据有效。
//   若弱表为空（容器被移除）⇒ 一律放行：宁可让音量手势复活，也绝不误杀切条。
// ⚠️ 编译坑：该类只有前向声明，self.frame/self.hidden/传 UIView* 参数都要强转 (UIView *)self。

// 亮度/音量按钮容器的弱登记表（hidden 不 remove，所以 frame 一直在）
static NSHashTable *DYYYLandscapeVolContainers(void) {
    static NSHashTable *table = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = [NSHashTable weakObjectsHashTable];
    });
    return table;
}

// 【v69】横屏滚动容器快照 —— 下一版「播完没切就自己推一页」要用它定位真正的容器。
// 只认 UICollectionView/UITableView/UIScrollView 三类，打印类名 + 尺寸 + contentSize + offset，
// 一眼就能看出"横屏 feed 到底是哪个 scrollView 在管翻页、翻一页要加多少 offset"。
// 限流 30s，只在横屏竖滑放行时打，不刷屏。
static void DYYYDiagDumpLandscapeScrollViews(void) {
    static NSTimeInterval sLast = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - sLast < 30.0) {
        return;
    }
    sLast = now;

    UIWindow *win = [DYYYUtils getActiveWindow];
    if (!win) {
        return;
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:win];
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    int guard = 0;
    while (stack.count > 0 && guard++ < 6000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)v;
            [found addObject:[NSString stringWithFormat:@"%@ %.0fx%.0f cs=%.0fx%.0f y=%.0f",
                              NSStringFromClass([v class]),
                              sv.bounds.size.width, sv.bounds.size.height,
                              sv.contentSize.width, sv.contentSize.height,
                              sv.contentOffset.y]];
        }
        [stack addObjectsFromArray:v.subviews];
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[scroll] 横屏滚动容器 %lu 个：%@",
                   (unsigned long)found.count,
                   found.count ? [found componentsJoinedByString:@" | "] : @"（无）"]);
}

// 手势起点是否落在亮度/音量按钮区域内（容错外扩 30pt）
static BOOL DYYYLandscapePanHitsVolumeRegion(UIGestureRecognizer *gesture, UIView *host) {
    if (!gesture || !host) {
        return NO;
    }
    CGPoint loc = [gesture locationInView:host];
    for (UIView *container in [DYYYLandscapeVolContainers() allObjects]) {
        if (![container isKindOfClass:[UIView class]] || !container.superview) {
            continue;
        }
        // 【v62 加固①】只认「还挂在某个窗口上」的容器。
        // 背景：这些容器只登记不清理（hidden 但不 remove、被 VC 持有 ⇒ 弱表不释放），
        //   v61 实测「容器数」随刷视频 / 进出横屏单调爬升 2→4→6→8→10→12。
        // 离屏容器 window 为 nil，superview 却可能仍非 nil；对它做 convertRect 属于跨视图树换算，
        // 结果可以落在屏幕任意位置 ⇒ 某天突然判成「音量区=1」把切条拦死，
        // 正是老板担心的「今天能滑、过几天又划不动」。剥掉它们即可根治。
        if (!container.window) {
            continue;
        }
        CGRect rect = [container.superview convertRect:container.frame toView:host];
        if (rect.size.width < 1.0 || rect.size.height < 1.0) {
            continue;
        }
        // 【v62 加固②】换算结果必须落在手势宿主可视范围内才参与判定。
        // 历史容器若已被挪到屏幕外（或换算异常跑到远处），一律不算——
        // 音量/亮度按钮本体永远在屏内，这条对真容器零影响，对残留容器是死门。
        if (!CGRectIntersectsRect(host.bounds, rect)) {
            continue;
        }
        if (CGRectContainsPoint(CGRectInset(rect, -30.0, -30.0), loc)) {
            return YES;
        }
    }
    return NO;
}

%hook AWEDPlayerInteractionView
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (DYYYIsLandscapeFullscreenNow() && [gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]) {
        CGPoint vel = [(UIPanGestureRecognizer *)gestureRecognizer velocityInView:(UIView *)self];
        if (fabs(vel.y) > fabs(vel.x)) {
            BOOL inVolumeRegion = DYYYLandscapePanHitsVolumeRegion(gestureRecognizer, (UIView *)self);
            static NSTimeInterval dyyyLastPanLog = 0;
            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            if (now - dyyyLastPanLog > 0.5) {
                dyyyLastPanLog = now;
                CGPoint loc = [gestureRecognizer locationInView:(UIView *)self];
                DYYYSpeedDiag([NSString stringWithFormat:@"[pan-%s] 竖滑 loc=(%.0f,%.0f) vel=(%.0f,%.0f) 音量区=%d 容器数=%lu 方向=%ld",
                    inVolumeRegion ? "block" : "pass", loc.x, loc.y, vel.x, vel.y,
                    (int)inVolumeRegion,
                    (unsigned long)[DYYYLandscapeVolContainers() allObjects].count,
                    (long)DYYYDiagInterfaceOrientation()]);
            }
            // 【v69】放行时顺手拍一次横屏滚动容器快照（内部 30s 限流）
            if (!inVolumeRegion) {
                DYYYDiagDumpLandscapeScrollViews();
            }
            if (inVolumeRegion) {
                return NO;
            }
        }
    }
    return %orig;
}
%end

// 老板定案：直接去掉左侧亮度/右侧音量两个按钮（AWELandscapeVolumeBrightnessContainer，
// [gscan] 实锤 frame x=59/x=837 两个 36x36 容器）。实测点一下按钮才会激活竖滑调节，
// 按钮没了就点不到、激活不了，滑块永远出不来。锁屏按钮是别的类（gscan 里 x=837,y=141
// 的独立 UIView），不受影响。setHidden: 强制 YES：任何显示尝试都按下去。
%hook AWELandscapeVolumeBrightnessContainer
- (void)setHidden:(BOOL)hidden {
    static NSTimeInterval dyyyLastVolBtnLog = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!hidden && now - dyyyLastVolBtnLog > 1.0) {
        dyyyLastVolBtnLog = now;
        DYYYSpeedDiag([NSString stringWithFormat:@"[vol-btn] 拦截显示尝试，强制隐藏 frame=%@",
            NSStringFromCGRect(((UIView *)self).frame)]);
    }
    %orig(YES);
}
- (void)didMoveToWindow {
    %orig;
    ((UIView *)self).hidden = YES;
    // v61：登记给竖滑手势判据用（弱表，容器释放自动出表）
    NSHashTable *dyyyVolTable = DYYYLandscapeVolContainers();
    [dyyyVolTable addObject:(UIView *)self];
    // 【v62 加固③】顺手裁掉已脱离窗口的历史容器。
    // 弱表只在对象【释放】时自动出表，而这些容器被播放页 VC 攥着、只是 hidden 不 remove，
    // 实测随刷视频/进出横屏单调爬升（2→12），永远不会自己掉。
    // 不清的话，手势开始时要在主线程对越来越多个离屏视图做 convertRect（判定层已忽略它们，
    // 但换算开销照付），刷久了就是"手势起手那一瞬发肉"。
    // 这里在主线程、低频（容器真正移到窗口时）执行，超过 8 个才扫一次，代价可忽略。
    // 注意 allObjects 返回的是数组副本，遍历中 removeObject 安全。
    if (dyyyVolTable.count > 8) {
        for (UIView *dyyyStale in [dyyyVolTable allObjects]) {
            if (dyyyStale != (UIView *)self && !dyyyStale.window) {
                [dyyyVolTable removeObject:dyyyStale];
            }
        }
    }
}
%end

// === VexCove speed controller hook (ported from main for fullscreen/landscape speed stability) ===
// 直接用抖音原生 AWEDPlayerSpeedController 的 setPlaybackRate:，在每次 setData:/onPlayerPlay:/viewDidLoad/viewWillAppear
// 把配置倍速焊死，覆盖横屏/全屏播放，避免自写 selector 不生效与切视频竞态。
// 通过方法编码校验确认是正确类，长按时不强行覆盖。

static float DYYYUnlockedNormalPlaybackSpeed(void) {
    if (isFloatSpeedButtonEnabled) {
        float speed = getCurrentSpeed();
        if (isfinite(speed) && speed > 0.0f && fabsf(speed - 1.0f) > FLT_EPSILON) {
            return speed;
        }
    }
    return (float)DYYYDefaultPlaybackSpeed();
}

static float DYYYNormalPlaybackSpeed(void) {
    return DYYYUnlockedNormalPlaybackSpeed();
}

static BOOL DYYYSpeedMethodMatchesEncoding(id object, SEL selector, const char *expectedEncoding) {
    if (!object || !selector || !expectedEncoding) {
        return NO;
    }
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    const char *actualEncoding = method ? method_getTypeEncoding(method) : NULL;
    return actualEncoding && strcmp(actualEncoding, expectedEncoding) == 0;
}

static BOOL DYYYIsVerifiedNativeDPlayerSpeedController(id object) {
    return object &&
           DYYYSpeedMethodMatchesEncoding(object, @selector(playbackRate), "f16@0:8") &&
           DYYYSpeedMethodMatchesEncoding(object, @selector(setPlaybackRate:), "v20@0:8f16") &&
           DYYYSpeedMethodMatchesEncoding(object, @selector(isInLongPressSpeed), "B16@0:8");
}

static BOOL DYYYNativeDPlayerLongPressIsActive(AWEDPlayerSpeedController *speedController) {
    if (!DYYYIsVerifiedNativeDPlayerSpeedController(speedController)) {
        return NO;
    }
    @try {
        return [speedController isInLongPressSpeed];
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL DYYYAnyNativeDPlayerLongPressIsActive(void) {
    return DYYYNativeDPlayerLongPressIsActive(dyyyLongPressDPlayerSpeedController) ||
           DYYYNativeDPlayerLongPressIsActive(dyyyActiveDPlayerSpeedController);
}

// 重入守卫：37.5 下 setPlaybackRate: 会同步回触发 onPlayerPlay: → 再次 setPlaybackRate:，
// 没有这层守卫就会在主线程死循环，表现就是「打开直接卡死动不了」。
static BOOL dyyyApplyingNativeDPlayerSpeed = NO;

static BOOL DYYYApplyPlaybackRateToNativeDPlayer(AWEDPlayerSpeedController *speedController, double speed) {
    if (!DYYYIsVerifiedNativeDPlayerSpeedController(speedController) ||
        !isfinite(speed) ||
        speed <= 0.0 ||
        DYYYAnyNativeDPlayerLongPressIsActive() ||
        DYYYNativeDPlayerLongPressIsActive(speedController) ||
        dyyyApplyingNativeDPlayerSpeed) {
        return NO;
    }
    @try {
        dyyyApplyingNativeDPlayerSpeed = YES;
        dyyyActiveDPlayerSpeedController = speedController;
        [speedController setPlaybackRate:(float)speed];
        dyyyApplyingNativeDPlayerSpeed = NO;
        return YES;
    } @catch (NSException *exception) {
        dyyyApplyingNativeDPlayerSpeed = NO;
        DYYYLog(@"[DYYY][Speed397] native setPlaybackRate failed on %@: %@",
              NSStringFromClass([speedController class]),
              exception.reason);
        return NO;
    }
}

static void DYYYApplyNormalPlaybackSpeedToNativeDPlayer(AWEDPlayerSpeedController *speedController) {
    if (!DYYYShouldHandleSpeedFeatures() || !speedController) {
        return;
    }
    void (^applyBlock)(void) = ^{
        DYYYApplyPlaybackRateToNativeDPlayer(speedController, DYYYNormalPlaybackSpeed());
    };
    if ([NSThread isMainThread]) {
        applyBlock();
    } else {
        __weak AWEDPlayerSpeedController *weakSpeedController = speedController;
        dispatch_async(dispatch_get_main_queue(), ^{
            DYYYApplyPlaybackRateToNativeDPlayer(weakSpeedController, DYYYNormalPlaybackSpeed());
        });
    }
}

%hook AWEDPlayerSpeedController

// 拦截原生倍速控制器的 setPlaybackRate: —— 这才是 37.5 真正驱动播放速率的入口
// （日志证实 AVPlayer.setRate: 在 37.5 根本不被调用，avplayer-setRate=0）。
// 抖音进全屏/切视频时会用 setPlaybackRate:1.0 把速率重置，必须在这里钳回目标倍速，
// 否则“全屏滑动就变”。仅对非长按、非自身施加(防递归)时钳制。
- (void)setPlaybackRate:(float)rate {
    if (DYYYShouldHandleSpeedFeatures() && !dyyyLongPressFastSpeedActive && !dyyyLongPressLockedSpeedActive && !dyyyApplyingNativeDPlayerSpeed) {
        double target = DYYYConfiguredPlaybackSpeed();
        if (target > 0.0 && fabs((double)rate - target) > 0.001) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[native-setPlaybackRate] req=%.3f -> %.3f", rate, target]);
            rate = (float)target;
        }
    }
    %orig(rate);
}

- (void)viewDidLoad {
    %orig;
    dyyyActiveDPlayerSpeedController = self;
    DYYYApplyNormalPlaybackSpeedToNativeDPlayer(self);
}

- (void)setData:(id)data {
    %orig(data);
    dyyyActiveDPlayerSpeedController = self;
    DYYYApplyNormalPlaybackSpeedToNativeDPlayer(self);
}

- (void)viewWillAppear {
    %orig;
    dyyyActiveDPlayerSpeedController = self;
    DYYYApplyNormalPlaybackSpeedToNativeDPlayer(self);
}

- (void)onPlayerPlay:(id)player ifPlay:(BOOL)isPlaying {
    %orig(player, isPlaying);
    if (isPlaying) {
        dyyyActiveDPlayerSpeedController = self;
        DYYYApplyNormalPlaybackSpeedToNativeDPlayer(self);
    }
}

%end

// 通用兜底：直接钳制 AVPlayer 的真实播放速率。37.5 下 setVideoControllerPlaybackRate: 已是空操作
// （huami 同款在你这版本也无效），原生播放器会在播放/seek/缓冲各种时机把 rate 重置回 1.0，
// 必须在最底层按住。仅对 rate>0（正在播放）生效，暂停(rate=0)与长按倍速都不动。
// 诊断：记录每一次 setRate: 请求的速率（按取整去重，避免刷屏），并显式标出被钳制的那次，
// 用来确认原生到底有没有把 rate 重置回 1.0、钳制是否生效。
%hook AVPlayer
- (void)setRate:(float)rate {
    if (DYYYShouldHandleSpeedFeatures()) {
        double target = DYYYConfiguredPlaybackSpeed();
        static float dyyyLastLoggedRate = -1.0f;
        float rounded = roundf(rate * 100.0f) / 100.0f;
        if (fabs(rounded - dyyyLastLoggedRate) > 0.001f) {
            dyyyLastLoggedRate = rounded;
            DYYYSpeedDiag([NSString stringWithFormat:@"[avplayer-setRate] req=%.3f target=%.3f lp=%d",
                rate, target, (dyyyLongPressFastSpeedActive || dyyyLongPressLockedSpeedActive)]);
        }
        if (!dyyyLongPressFastSpeedActive && !dyyyLongPressLockedSpeedActive && rate > 0.01f && target > 0.0 && fabs((double)rate - target) > 0.001) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[avplayer-clamp] %.3f -> %.3f", rate, target]);
            rate = (float)target;
        }
    }
    %orig(rate);
}
%end

%hook UICollectionView

// 拦截手指拖动
- (void)handlePan:(UIPanGestureRecognizer *)pan {

    /* 仅处理横屏Feed列表。其余collectionView直接走系统逻辑 */
    if (self != gFeedCV || !DYYYGetBool(@"DYYYVideoGesture")) {
        %orig;
        return;
    }

    /* 横屏全屏下禁用 DYYY 自己的边缘亮度/音量手势（老板要求滑动调节全部禁掉；
       原生手势由 AWEDPlayerInteractionView hook 拦源头，DYYY 这条也关掉，
       否则日志实锤它一直在调亮度/音量——上一版"有时候拦不住"就是它放行造成的） */
    if (DYYYIsLandscapeFullscreenNow()) {
        gMode = DYEdgeModeNone;
        %orig;
        return;
    }

    /* 取触点坐标、手势状态 */
    CGPoint loc = [pan locationInView:self];
    CGFloat w = self.bounds.size.width;
    CGFloat xPct = loc.x / w; // 0.0 ~ 1.0
    UIGestureRecognizerState st = pan.state;

    /* BEGAN：判定左右 20 % 区域 → 进入亮度 / 音量模式 */
    if (st == UIGestureRecognizerStateBegan) {

        gStartY = loc.y;

        if (xPct <= 0.20) { // 左边缘 → 亮度
            gMode = DYEdgeModeBrightness;
            gStartVal = [UIScreen mainScreen].brightness;

        } else if (xPct >= 0.80) { // 右边缘 → 音量
            gMode = DYEdgeModeVolume;
            gStartVal = [[objc_getClass("AVSystemController") sharedAVSystemController] volumeForCategory:@"Audio/Video"];

        } else {
            gMode = DYEdgeModeNone; // 中间区域走原逻辑
        }
    }

    /* 调节阶段：左右边缘时吞掉滚动、修改亮度/音量 */
    if (gMode != DYEdgeModeNone) {

        if (st == UIGestureRecognizerStateChanged) {

            CGFloat delta = (gStartY - loc.y) / self.bounds.size.height; // ↑ 为正
            const CGFloat kScale = 2.0;                                  // 灵敏度
            float newVal = gStartVal + delta * kScale;
            newVal = fminf(fmaxf(newVal, 0.0), 1.0); // Clamp 0~1

            if (gMode == DYEdgeModeBrightness) {
                dyyyTagBrightFromDYYYGesture = YES; // 打标：这是 DYYY 自己的边缘手势，拦截 hook 要放行
                [UIScreen mainScreen].brightness = newVal;
                // 弹系统亮度 HUD
                [[%c(SBHUDController) sharedInstance] presentHUDWithIcon:@"Brightness" level:newVal];

            } else { // DYEdgeModeVolume
                // iOS 18 音量控制 + 系统音量 HUD
                dyyyTagVolumeFromDYYYGesture = YES; // 打标：DYYY 自己的边缘手势
                [[objc_getClass("AVSystemController") sharedAVSystemController] setVolumeTo:newVal forCategory:@"Audio/Video"];
            }

            // 吞掉滚动：归零 translation，防止内容位移
            [pan setTranslation:CGPointZero inView:self];
        }

        /* 结束／取消：状态复位 */
        if (st == UIGestureRecognizerStateEnded || st == UIGestureRecognizerStateCancelled || st == UIGestureRecognizerStateFailed) {
            gMode = DYEdgeModeNone;
        }

        return; // 左右边缘：彻底阻断 %orig，避免翻页
    }

    /* 中间区域：直接执行原先翻页逻辑 */
    %orig;
}

%end

%hook AWELeftSideBarAddChildTransitionObject

- (void)handleShowSliderPanGesture:(id)gr {
    if (DYYYGetBool(@"DYYYDisableSidebarGesture")) {
        return;
    }
    %orig(gr);
}

%end

%hook AWEPlayInteractionUserAvatarElement
- (void)onFollowViewClicked:(UITapGestureRecognizer *)gesture {
    if (DYYYGetBool(@"DYYYFollowTips")) {
        // 获取用户信息
        AWEUserModel *author = nil;
        NSString *nickname = @"";
        NSString *signature = @"";
        NSString *avatarURL = @"";

        if ([self respondsToSelector:@selector(model)]) {
            id model = [self model];
            if ([model isKindOfClass:NSClassFromString(@"AWEAwemeModel")]) {
                author = [model valueForKey:@"author"];
            }
        }

        if (author) {
            // 获取昵称
            if ([author respondsToSelector:@selector(nickname)]) {
                nickname = [author valueForKey:@"nickname"] ?: @"";
            }

            // 获取签名
            if ([author respondsToSelector:@selector(signature)]) {
                signature = [author valueForKey:@"signature"] ?: @"";
            }

            // 获取头像URL
            if ([author respondsToSelector:@selector(avatarThumb)]) {
                AWEURLModel *avatarThumb = [author valueForKey:@"avatarThumb"];
                if (avatarThumb && avatarThumb.originURLList.count > 0) {
                    avatarURL = avatarThumb.originURLList.firstObject;
                }
            }
        }

        NSMutableString *messageContent = [NSMutableString string];
        if (signature.length > 0) {
            [messageContent appendFormat:@"%@", signature];
        }

        NSString *title = nickname.length > 0 ? nickname : @"关注确认";

        [DYYYBottomAlertView showAlertWithTitle:title
                                        message:messageContent
                                      avatarURL:avatarURL
                               cancelButtonText:@"取消"
                              confirmButtonText:@"关注"
                                   cancelAction:nil
                                    closeAction:nil
                                  confirmAction:^{
                                    %orig(gesture);
                                  }];
    } else {
        %orig;
    }
}

%end

%hook AWEPlayInteractionUserAvatarFollowController
- (void)onFollowViewClicked:(UITapGestureRecognizer *)gesture {
    if (DYYYGetBool(@"DYYYFollowTips")) {
        // 获取用户信息
        AWEUserModel *author = nil;
        NSString *nickname = @"";
        NSString *signature = @"";
        NSString *avatarURL = @"";

        if ([self respondsToSelector:@selector(model)]) {
            id model = [self model];
            if ([model isKindOfClass:NSClassFromString(@"AWEAwemeModel")]) {
                author = [model valueForKey:@"author"];
            }
        }

        if (author) {
            // 获取昵称
            if ([author respondsToSelector:@selector(nickname)]) {
                nickname = [author valueForKey:@"nickname"] ?: @"";
            }

            // 获取签名
            if ([author respondsToSelector:@selector(signature)]) {
                signature = [author valueForKey:@"signature"] ?: @"";
            }

            // 获取头像URL
            if ([author respondsToSelector:@selector(avatarThumb)]) {
                AWEURLModel *avatarThumb = [author valueForKey:@"avatarThumb"];
                if (avatarThumb && avatarThumb.originURLList.count > 0) {
                    avatarURL = avatarThumb.originURLList.firstObject;
                }
            }
        }

        NSMutableString *messageContent = [NSMutableString string];
        if (signature.length > 0) {
            [messageContent appendFormat:@"%@", signature];
        }

        NSString *title = nickname.length > 0 ? nickname : @"关注确认";

        [DYYYBottomAlertView showAlertWithTitle:title
                                        message:messageContent
                                      avatarURL:avatarURL
                               cancelButtonText:@"取消"
                              confirmButtonText:@"关注"
                                   cancelAction:nil
                                    closeAction:nil
                                  confirmAction:^{
                                    %orig(gesture);
                                  }];
    } else {
        %orig;
    }
}

%end

%hook AWEFeedTopBarContainer
- (void)didMoveToSuperview {
    %orig;
    applyTopBarTransparency(self);
}
- (void)setAlpha:(CGFloat)alpha {
    NSString *transparentValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYTopBarTransparent"];
    if (transparentValue && transparentValue.length > 0) {
        CGFloat alphaValue = [transparentValue floatValue];
        if (alphaValue >= 0.0 && alphaValue <= 1.0) {
            CGFloat finalAlpha = (alphaValue < 0.011) ? 0.011 : alphaValue;
            %orig(finalAlpha);
        } else {
            %orig(1.0);
        }
    } else {
        %orig(1.0);
    }
}
%end

// 设置修改顶栏标题
%hook AWEHPTopTabItemTextContentView

- (void)layoutSubviews {
    %orig;
    NSDictionary<NSString *, NSString *> *titleMapping = DYYYTopTabTitleMapping();
    if (titleMapping.count == 0) {
        return;
    }

    NSString *accessibilityLabel = nil;
    if ([self.superview respondsToSelector:@selector(accessibilityLabel)]) {
        accessibilityLabel = self.superview.accessibilityLabel;
    }
    if (accessibilityLabel.length == 0) {
        return;
    }

    NSString *newTitle = titleMapping[accessibilityLabel];
    if (newTitle.length == 0) {
        return;
    }

    if ([self respondsToSelector:@selector(setContentText:)]) {
        [self setContentText:newTitle];
    } else {
        [self setValue:newTitle forKey:@"contentText"];
    }
}

%end

// 【弹幕穿透】老板需求：抖音弹幕点击后会"暂停视频 + 弹出 喜欢/不喜欢/恢复/举报 菜单"，
// 播放中极易误触。对策 = 让弹幕视图对触摸【透明】（pointInside: 返回 NO），
// 事件直接穿透到下层视频交互层（双击点赞 / 上下滑切视频 / 单击暂停 全部不受影响）。
// 实现要点：
//   · 类名清单经 AwemeCore 二进制核验（2026-10-15）：
//     - DDanmakuPlayerView：弹幕最外层容器，实测唯一命中类（设备日志 [danmu] 已确认）；
//     - AWEDanmakuContentLabel：二进制存在，单条弹幕兜底（外层失效时由它接住）；
//     - XIGDanmakuPlayerView：全 Frameworks grep 0 处，该类在当前版本不存在，已删；
//     - DDanmakuContainerView / DDanmakuItemView 是内层，外层返回 NO 后 hitTest 不下探，无需挂。
//   · pointInside: 是每次触摸都会走的高频路径：
//     - 开关值缓存成静态 BOOL，不能每次现读 NSUserDefaults（CFPreferences 查找+锁）；
//     - 缓存失效 = 事件驱动：设置页动开关时由 DYYYSettingsHelper 直接调
//       DYYYDanmakuTapPrefsChanged()（同进程直调，零轮询、零加载期副作用）。
//       ⚠️ v30 曾在 %ctor 里 registerDefaults + NSUserDefaultsDidChangeNotification 观察者，
//       结果重启必崩（watchdog 0x8BADF00D，死锁在抖音启动初始化里）——加载期别碰
//       NSUserDefaults/通知注册，缓存失效只走设置页直调这一条路。
//     - 留痕函数只记一条"已生效 + 类名"，且不加锁（UIKit 主线程专用路径）。
// 默认值：NSUserDefaults 从未写入过该键时默认【开启】（装上去即生效），
// 用户在设置页动过一次后就完全听用户的。
static BOOL dyyyDanmakuTapDisabledCache = YES;
static BOOL dyyyDanmakuTapDisabledCacheValid = NO;

// 缓存失效入口：设置页开关变更时由 DYYYSettingsHelper.m 调用（声明在 AwemeHeaders.h）
void DYYYDanmakuTapPrefsChanged(void) {
    dyyyDanmakuTapDisabledCacheValid = NO;
}

static BOOL DYYYDanmakuTapDisabled(void) {
    if (!dyyyDanmakuTapDisabledCacheValid) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        id saved = [d objectForKey:@"DYYYDisableDanmakuTap"];
        // 未设置过 = 默认开启穿透；设置过就完全听用户的
        dyyyDanmakuTapDisabledCache = (saved == nil) ? YES : [saved boolValue];
        dyyyDanmakuTapDisabledCacheValid = YES;
    }
    return dyyyDanmakuTapDisabledCache;
}

// 首次命中留痕（每类只记一次，证明 hook 挂对了类）。
// pointInside:withEvent: 是 UIKit 主线程专用路径（hit-testing 只在主线程发生），无需加锁。
static void DYYYDanmakuPassthroughHit(const char *cls) {
    static NSMutableSet *dyyyHitClasses = nil;
    if (!dyyyHitClasses) {
        dyyyHitClasses = [NSMutableSet set];
    }
    NSString *key = [NSString stringWithUTF8String:cls];
    if ([dyyyHitClasses containsObject:key]) {
        return;   // 已记录过，直接返回（高频路径零开销）
    }
    [dyyyHitClasses addObject:key];
    DYYYSpeedDiag([NSString stringWithFormat:@"[danmu] 弹幕穿透已生效 class=%s（该类触摸已透明）", cls]);
}

%hook AWEDanmakuContentLabel

// 单条弹幕的点击穿透：返回 NO 后该 label 区域不再接收触摸，
// 点下去直接落到下层视频交互层，不会触发弹幕点击菜单。
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (DYYYDanmakuTapDisabled()) {
        DYYYDanmakuPassthroughHit("AWEDanmakuContentLabel");
        return NO;
    }
    return %orig;
}

- (void)setTextColor:(UIColor *)textColor {
    if (DYYYGetBool(@"DYYYEnableDanmuColor")) {
        NSString *danmuColor = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDanmuColor"];
        if (DYYYGetBool(@"DYYYDanmuRainbowRotating")) {
            danmuColor = @"rainbow_rotating";
        }
        [DYYYUtils applyColorSettingsToLabel:self colorHexString:danmuColor];
    } else {
        %orig(textColor);
    }
}

- (void)setStrokeWidth:(double)strokeWidth {
    if (DYYYGetBool(@"DYYYEnableDanmuColor")) {
        %orig(FLT_MIN);
    } else {
        %orig(strokeWidth);
    }
}

- (void)setStrokeColor:(UIColor *)strokeColor {
    if (DYYYGetBool(@"DYYYEnableDanmuColor")) {
        %orig(nil);
    } else {
        %orig(strokeColor);
    }
}

%end

%hook DDanmakuPlayerView

- (void)setAlpha:(CGFloat)alpha {
    if (DYYYGetBool(@"DYYYCommentShowDanmaku") && alpha == 0.0) {
        return;
    } else {
        %orig(alpha);
    }
}

// ⭐ 同上：DDanmakuPlayerView 容器级触摸穿透（部分版本走这个类）。
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (DYYYDanmakuTapDisabled()) {
        DYYYDanmakuPassthroughHit("DDanmakuPlayerView");
        return NO;
    }
    return %orig;
}

%end

%hook AWEMarkView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideLocation")) {
        self.hidden = YES;
        return;
    }
}

%end

%group DYYYSettingsGesture

// ==================== 屏蔽抖音版本更新弹窗（加固版） ====================
// 背景：原实现只拦 AWEVersionUpdateManager 的 startVersionUpdateWorkflow:/workflow/badgeModule
// 三个口，但老板实测开关常开、更新弹窗仍偶发弹出 → 弹窗并不只从这三个口出来。
// 加固三层，全部受 DYYYNoUpdates 开关控制：
//   ① 源头：启动后异步扫描抖音主二进制里所有"更新"相关类（类名含 versionupdate /
//      update+awe / upgrade / appupdate），把它们的"动作型"方法（show/alert/present/popup/
//      start/check/request/fetch/update/upgrade/install/appstore）按签名安全替换成空实现或
//      返回 nil。只动无参/单对象参数 + void/id 返回的方法（签名明确，不会踩 block 回调的坑）。
//   ② present 兜底：present 的是 UIAlertController / App Store 页，且文案命中更新关键词 → 不弹。
//   ③ window 兜底：直接加到 window 的浮层全量扫描（addSubview/insertSubview 双入口），
//      严格命中→移除。
//   ④ alert 收尸：UIAlertController viewDidAppear（私有 present 入口的最后必经点），
//      严格命中→dismiss。实测弹窗为抖音自绘 + 私有 present，此层兜住漏网 alert。
//   ⑤ openURL：App Store 域名跳转直接拦。
// 日志只记拦截动作：[upd-classes] 冷启动拦截清单（一次）；[upd-block] 真拦到弹窗/商店页；
//   [upd-badge] 红点。已按老板决定去掉全部"抓漏网"取证留痕（upd-scan/upd-loose/upd-candidates）——
//   弹窗定性为抖音自绘，不再追类名。
// 性能：①启动后异步一次；②~⑤全部事件驱动（present/addSubview/openURL/viewDidAppear 才触发），
//   子树遍历有 view 级去重 + 每秒 6 次限流 + 80 节点/8 条文本封顶，无常驻开销。

static BOOL DYYYIsUpdatePopupText(NSString *t) {
    if (t.length == 0 || t.length > 300) {
        return NO;
    }
    static NSArray *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[@"新版本", @"版本更新", @"版本升级", @"发现新版本", @"立即更新", @"马上更新",
                 @"前往更新", @"更新到最新", @"升级到最新", @"下载新版本", @"版本过旧", @"更新提示",
                 @"最新版本", @"更新版本", @"立即升级", @"马上升级", @"前往升级", @"去更新",
                 @"版本太低", @"新版上线", @"升级体验"];
    });
    for (NSString *k in keys) {
        if ([t rangeOfString:k].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

// 收集 view 子树里的可见文本（限节点数/条数，避免大子树遍历）
static NSString *DYYYUpdateCollectTexts(UIView *root) {
    if (!root) {
        return @"";
    }
    NSMutableArray *texts = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    int visited = 0;
    while (stack.count > 0 && visited < 80 && texts.count < 8) {
        UIView *v = stack.firstObject;
        [stack removeObjectAtIndex:0];
        visited++;
        if ([v isKindOfClass:[UILabel class]]) {
            NSString *t = ((UILabel *)v).text;
            if (t.length > 0 && t.length < 100) {
                [texts addObject:t];
            }
        } else if ([v isKindOfClass:[UIButton class]]) {
            NSString *t = [(UIButton *)v titleForState:UIControlStateNormal];
            if (t.length > 0 && t.length < 40) {
                [texts addObject:t];
            }
        }
        if (v.subviews.count > 0) {
            [stack addObjectsFromArray:v.subviews];
        }
    }
    return [texts componentsJoinedByString:@" | "];
}

// 取证扫描核心：对可疑浮层收集文案，命中更新关键词 → 拦截（removeFromSuperview）。
// 性能：①每个 view 只处理一次（关联对象打标，重复 layout/bringSubviewToFront 不再遍历）；
//       ②全局限流 1 秒内最多 6 次子树遍历；③子树遍历本身 80 节点/8 条文本封顶。
// 全程事件驱动，无定时器无轮询，只在 DYYYNoUpdates 开启时被调用。
static char kDYYYForensicKey;

static BOOL DYYYForensicScan(UIView *v, NSString *where, BOOL allowRemove) {
    if (!v || !DYYYGetBool(@"DYYYNoUpdates")) {
        return NO;
    }
    if (objc_getAssociatedObject(v, &kDYYYForensicKey)) {
        return NO;
    }
    objc_setAssociatedObject(v, &kDYYYForensicKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    static NSTimeInterval windowStart = 0;
    static int budget = 6;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - windowStart > 1.0) {
        windowStart = now;
        budget = 6;
    }
    if (budget <= 0) {
        return NO;
    }
    budget--;

    NSString *t = DYYYUpdateCollectTexts(v);
    if (DYYYIsUpdatePopupText(t)) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[upd-block] 拦更新弹窗(%@) class=%@ text=%@",
            where, NSStringFromClass([v class]), t]);
        if (allowRemove) {
            [v removeFromSuperview];
        }
        return YES;
    }
    return NO;
}

// 单个类：把"动作型"简单方法替换成空实现 / nil
static int DYYYBlockUpdateActionsInClass(Class cls, NSMutableArray *hookedNames) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    if (!methods) {
        return 0;
    }
    int hooked = 0;
    for (unsigned int i = 0; i < count; i++) {
        Method m = methods[i];
        SEL sel = method_getName(m);
        NSString *name = NSStringFromSelector(sel);
        NSString *l = name.lowercaseString;
        // 状态查询类方法不动（返回语义重要，且不是动作）
        if ([l hasPrefix:@"is"] || [l hasPrefix:@"has"] || [l hasPrefix:@"can"] ||
            [l hasPrefix:@"should"] || [l hasPrefix:@"get"]) {
            continue;
        }
        unsigned int nargs = method_getNumberOfArguments(m);
        if (nargs > 3) {
            continue; // 只处理无参/单参方法：多参常带 block 回调，签名复杂不动，防崩
        }
        // 属性 getter 一律跳过：模型类里 requestParams / updateInfo 这类名字带动作词、
        // 实为属性访问的方法，被置空返回 nil 会炸数据。class_getProperty 判一次，开销可忽略。
        if (class_getProperty(cls, [name UTF8String])) {
            continue;
        }
        BOOL isAction = [l containsString:@"show"] || [l containsString:@"alert"] ||
                        [l containsString:@"present"] || [l containsString:@"popup"] ||
                        [l containsString:@"start"] || [l containsString:@"check"] ||
                        [l containsString:@"request"] || [l containsString:@"fetch"] ||
                        [l containsString:@"update"] || [l containsString:@"upgrade"] ||
                        [l containsString:@"install"] || [l containsString:@"appstore"];
        if (!isAction) {
            continue;
        }
        char *ret = method_copyReturnType(m);
        char r0 = ret ? ret[0] : 0;
        if (ret) {
            free(ret);
        }
        IMP imp = NULL;
        if (nargs == 2 && r0 == 'v') {
            imp = imp_implementationWithBlock(^void(id s) {});
        } else if (nargs == 2 && r0 == '@') {
            imp = imp_implementationWithBlock(^id(id s) { return nil; });
        } else if (nargs == 3 && r0 == 'v') {
            imp = imp_implementationWithBlock(^void(id s, id a) {});
        } else if (nargs == 3 && r0 == '@') {
            imp = imp_implementationWithBlock(^id(id s, id a) { return nil; });
        }
        if (imp) {
            MSHookMessageEx(cls, sel, imp, NULL);
            hooked++;
            // 记录被拦方法名：下次若发现漏网类，直接照这份清单补刀
            if (hookedNames && hookedNames.count < 120) {
                [hookedNames addObject:name];
            }
        }
    }
    free(methods);
    return hooked;
}

// 源头：按【精确类名清单】拦截抖音"更新"相关类。
// 旧版做镜像全量扫描（objc_copyClassNamesForImage 返回 11 万+ 类名逐个 lowercase 匹配），
// 启动开销大，且模糊匹配正是之前误伤群升级/滤镜升级类的根源 —— 已废弃。
// 清单来源：2026-09-20 实机日志实捞的 25 个类，25 次 NSClassFromString 微秒级完成。
// 抖音升级若新增类漏拦，由运行时兜底接住：UIViewController hook 按弹窗文本 + App Store 页拦，不依赖类名。
static void DYYYBlockUpdateClassesOnce(void) {
    static BOOL dyyyUpdateClassesDone = NO;
    if (dyyyUpdateClassesDone) {
        return;
    }
    dyyyUpdateClassesDone = YES;
    if (!DYYYGetBool(@"DYYYNoUpdates")) {
        return;
    }
    @try {
        NSArray *knownUpdateClasses = @[
            @"AWEHPNewVersionFeedbackController",
            @"AWENewVersionFeedbackView",
            @"AWEMainNewVersionRecordLaunchTask",
            @"AWEVersionUpdateABSettings",
            @"AWEVersionUpdateAlert",
            @"AWEVersionUpdateBadgeModule",
            @"AWEVersionUpdateConfigModel",
            @"AWEVersionUpdateForcePopupPlugin",
            @"AWEVersionUpdateManager",
            @"AWEVersionUpdateNetworkModule",
            @"AWEVersionUpdatePopup",
            @"AWEVersionUpdateSettingCellController",
            @"AWEVersionUpdateColdLaunchDelayTriggerEvent",
            @"AWEVersionUpdateForcePopupEvent",
            @"AWEVersionUpdateWorkflow",
            @"AWEVersionUpdateReleaseModel",
            @"AWETeenVersionUpdateManager",
            @"AWEAccountForceUpgradeManager",
            @"AWENewVersionAlertUtils",
            @"AWENewVersionCheckInfo",
            @"AWENewVersionAlertManager",
            @"AWENewVersionAlertView",
            @"IESOuterTestNewVersionRequestParamsModel",
            @"IESOuterTestNewVersionTaskRequestParamsModel",
            @"TIMXUpdateConvInfoExtByVersionModel",
        ];
        int hookedClasses = 0;
        int hookedMethods = 0;
        for (NSString *n in knownUpdateClasses) {
            Class cls = NSClassFromString(n);
            if (!cls) {
                continue;
            }
            hookedMethods += DYYYBlockUpdateActionsInClass(cls, NULL);
            hookedClasses++;
        }
        if (hookedClasses > 0) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[upd-classes] 精确拦截 类=%d 方法=%d", hookedClasses, hookedMethods]);
        }
    } @catch (__unused NSException *e) {
        DYYYSpeedDiag(@"[upd-classes] exception");
    }
}

%hook UIViewController
- (void)presentViewController:(UIViewController *)viewControllerToPresent animated:(BOOL)flag completion:(void (^)(void))completion {
    if (DYYYGetBool(@"DYYYNoUpdates") && viewControllerToPresent) {
        NSString *clsName = NSStringFromClass([viewControllerToPresent class]);
        // App Store 页（抖音更新会跳商店）直接拦
        BOOL isStoreVC = [clsName containsString:@"SKStore"] || [clsName containsString:@"StoreProduct"];
        if (isStoreVC) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[upd-block] 拦 App Store 页 %@", clsName]);
            if (completion) {
                completion();
            }
            return;
        }
        if ([viewControllerToPresent isKindOfClass:[UIAlertController class]]) {
            UIAlertController *ac = (UIAlertController *)viewControllerToPresent;
            NSString *t = [NSString stringWithFormat:@"%@ %@", ac.title ?: @"", ac.message ?: @""];
            if (DYYYIsUpdatePopupText(t)) {
                DYYYSpeedDiag([NSString stringWithFormat:@"[upd-block] 拦更新弹窗(alert) %@", t]);
                if (completion) {
                    completion();
                }
                return;
            }
        }
    }
    %orig;
}
%end

// 拦截网第四路：UIAlertController 显示成功的最后必经点。
// 背景（59ce6b7 实测）：手动点"检查更新"弹的"发现新版本"弹窗绕过了 present hook
//（零命中），说明抖音用了 presentViewController: 之外的私有 present 入口。
// viewDidAppear 不管走哪条路都会到（此时 title/message 已就绪），
// 严格命中 → dismiss 收尸 + [upd-block]。
// 开销：alert 弹窗 app 内低频，viewDidAppear 只做一次字符串拼接判定，可忽略。
%hook UIAlertController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!DYYYGetBool(@"DYYYNoUpdates")) {
        return;
    }
    NSString *t = [NSString stringWithFormat:@"%@ %@", self.title ?: @"", self.message ?: @""];
    if (DYYYIsUpdatePopupText(t)) {
        NSString *acts = @"";
        @try {
            acts = [self.actions valueForKey:@"title"] ?: @"";
        } @catch (__unused NSException *e) {
        }
        DYYYSpeedDiag([NSString stringWithFormat:@"[upd-block] 拦更新弹窗(alert-didAppear) %@ actions=%@", t, acts]);
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}
%end

// 抖音设置里"检查更新"条目的红点（老板判据：真屏蔽了红点就该消失）。
// 红点特征：小圆点（<=12pt、圆角≈半径）且附近有"更新"文本 → hidden=YES。
// 前置判定只读 frame/cornerRadius（极便宜），只有小圆点才继续做文本遍历，无常驻开销。
%hook UIView
- (void)didMoveToWindow {
    %orig;
    if (!DYYYGetBool(@"DYYYNoUpdates")) {
        return;
    }
    CGRect f = self.frame;
    if (f.size.width <= 0 || f.size.width > 12.0 || f.size.height > 12.0) {
        return;
    }
    if (self.layer.cornerRadius < f.size.width * 0.4) {
        return;
    }
    UIView *ctxView = self.superview ?: self;
    NSString *t = DYYYUpdateCollectTexts(ctxView);
    if ([t rangeOfString:@"更新"].location == NSNotFound) {
        return;
    }
    self.hidden = YES;
    static NSTimeInterval lastDotLog = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastDotLog > 2.0) {
        lastDotLog = now;
        DYYYSpeedDiag([NSString stringWithFormat:@"[upd-badge] 隐藏更新红点 %@ in=%@ text=%@",
            NSStringFromClass([self class]), NSStringFromClass([ctxView class]), t]);
    }
}
%end

%hook UIWindow
- (instancetype)initWithFrame:(CGRect)frame {
    UIWindow *window = %orig(frame);
    if (window) {
        UILongPressGestureRecognizer *doubleFingerLongPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleFingerLongPressGesture:)];
        doubleFingerLongPressGesture.numberOfTouchesRequired = 2;
        [window addGestureRecognizer:doubleFingerLongPressGesture];
    }
    return window;
}

// 更新弹窗兜底 + 取证网：直接加到 window 的浮层全量过一遍取证扫描。
// 旧版只查面积>40% 的大容器——老板实况：抖音更新弹窗偏小、平时没别的弹窗，
// 小弹条直接漏网 → 不再设面积门槛，开销由 DYYYForensicScan 内部三重护栏控制
// （view 级去重、每秒 6 次限流、80 节点/8 条文本封顶）。
// 延后到下一帧再扫：弹窗文案常在 addSubview 之后才赋值/布局，当帧扫多半是空的。
- (void)addSubview:(UIView *)view {
    %orig;
    if (!view || !DYYYGetBool(@"DYYYNoUpdates")) {
        return;
    }
    __weak UIView *weakView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *v = weakView;
        if (v && v.superview) {
            DYYYForensicScan(v, @"window", YES);
        }
    });
}

// 取证网第五路：insertSubview:atIndex: —— 弹窗库常用插入 API，和 addSubview 合计
// 覆盖 window 加子 view 的两个入口。处理逻辑与 addSubview 完全一致。
- (void)insertSubview:(UIView *)view atIndex:(NSInteger)index {
    %orig;
    if (!view || !DYYYGetBool(@"DYYYNoUpdates")) {
        return;
    }
    __weak UIView *weakView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *v = weakView;
        if (v && v.superview) {
            DYYYForensicScan(v, @"window-insert", YES);
        }
    });
}

%new
- (void)handleDoubleFingerLongPressGesture:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        UIViewController *rootViewController = self.rootViewController;
        if (rootViewController) {
            UIViewController *settingVC = [[DYYYSettingViewController alloc] init];

            if (settingVC) {
                BOOL isIPad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
                if (@available(iOS 15.0, *)) {
                    if (!isIPad) {
                        settingVC.modalPresentationStyle = UIModalPresentationPageSheet;
                    } else {
                        settingVC.modalPresentationStyle = UIModalPresentationFullScreen;
                    }
                } else {
                    settingVC.modalPresentationStyle = UIModalPresentationFullScreen;
                }

                if (settingVC.modalPresentationStyle == UIModalPresentationFullScreen) {
                    UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
                    [closeButton setTitle:@"关闭" forState:UIControlStateNormal];
                    closeButton.translatesAutoresizingMaskIntoConstraints = NO;

                    [settingVC.view addSubview:closeButton];

                    [NSLayoutConstraint activateConstraints:@[
                        [closeButton.trailingAnchor constraintEqualToAnchor:settingVC.view.trailingAnchor constant:-10],
                        [closeButton.topAnchor constraintEqualToAnchor:settingVC.view.topAnchor constant:40], [closeButton.widthAnchor constraintEqualToConstant:80],
                        [closeButton.heightAnchor constraintEqualToConstant:40]
                    ]];

                    [closeButton addTarget:self action:@selector(closeSettings:) forControlEvents:UIControlEventTouchUpInside];
                }

                UIView *handleBar = [[UIView alloc] init];
                handleBar.backgroundColor = [UIColor whiteColor];
                handleBar.layer.cornerRadius = 2.5;
                handleBar.translatesAutoresizingMaskIntoConstraints = NO;
                [settingVC.view addSubview:handleBar];

                [NSLayoutConstraint activateConstraints:@[
                    [handleBar.centerXAnchor constraintEqualToAnchor:settingVC.view.centerXAnchor], [handleBar.topAnchor constraintEqualToAnchor:settingVC.view.topAnchor constant:8],
                    [handleBar.widthAnchor constraintEqualToConstant:40], [handleBar.heightAnchor constraintEqualToConstant:5]
                ]];

                [rootViewController presentViewController:settingVC animated:YES completion:nil];
            }
        }
    }
}

%new
- (void)closeSettings:(UIButton *)button {
    [button.superview.window.rootViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)makeKeyAndVisible {
    %orig;

    if (!isFloatSpeedButtonEnabled)
        return;

    if (speedButton && ![speedButton isDescendantOfView:self]) {
        // 【同类隐患修复】延迟块里裸用 self（window）同样有野指针风险：块无 COPY_DISPOSE
        // 时不 retain 捕获对象。speedButton 是全局变量、块内不捕获（每次读最新值），无需处理。
        __weak __typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
          __strong __typeof(weakSelf) self = weakSelf;
          if (!self) {
              return;
          }
          [self addSubview:speedButton];
          [speedButton loadSavedPosition];
          [speedButton resetFadeTimer];
        });
    }
}
%end

%end

// 取证网第三路：跳 App Store 的 openURL。若弹窗活过前两层，最后一步必然是跳商店——
// 这里留痕即证明有漏网弹窗在引导更新。App Store 域名直接拦（NoUpdates 开启时），
// 其他 URL（分享/外链）不动，不影响正常跳转。
%hook UIApplication
// SDK 真实签名返回 void（不是 BOOL），别改成 BOOL——%orig 类型不匹配会有运行时风险
- (void)openURL:(NSURL *)url options:(NSDictionary *)options completionHandler:(void (^)(BOOL success))completion {
    if (DYYYGetBool(@"DYYYNoUpdates") && url) {
        NSString *s = url.absoluteString.lowercaseString;
        BOOL isStore = [s containsString:@"itunes.apple.com"] || [s containsString:@"apps.apple.com"] ||
                       [s hasPrefix:@"itms-apps:"] || [s hasPrefix:@"itms-services:"] ||
                       [s hasPrefix:@"itms-bookss:"];
        if (isStore) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[upd-url] 拦 App Store 跳转 %@", url]);
            if (completion) {
                completion(NO);
            }
            return;
        }
    }
    %orig;
}

// 【v6 核心】这对公开 ObjC 方法才是"Now Playing 身份"的真正开关。
// 铁证来自 v5 的崩溃栈（Aweme-2026-09-20-175451.ips）：
//     -[UIApplication beginReceivingRemoteControlEvents]  →  MRMediaRemoteSetCanBeNowPlayingApplication
// 即 begin 内部会把本 App【声明为 now playing app】；那么其反义方法 end 内部必然对应
// 置 0 = 自愿退出 now playing → 系统立刻撤卡片。这条路径完全在 UIKit 内部，绕过抖音自有类、
// 绕过所有 MPNowPlayingInfoCenter setter，所以之前怎么拦都拦不住。
// 托管中不调 %orig，等于【永远不主动辞去 Now Playing 身份】。纯 ObjC，无 inline patch 风险。
// 仅当确实挂着播放信息时才拦，避免干扰抖音冷启动期的正常初始化（那时尚无卡片）
- (void)endReceivingRemoteControlEvents {
    if (DYYYShouldHoldNowPlaying() && DYYYCurrentNowPlayingInfoCount() > 0) {
        return;
    }
    %orig;
}
%end

%hook AWEBaseListViewController
- (void)viewDidLayoutSubviews {
    %orig;
    [self applyBlurEffectIfNeeded];
}

%new
- (void)applyBlurEffectIfNeeded {
    if (DYYYGetBool(@"DYYYEnableCommentBlur") && [self isKindOfClass:NSClassFromString(@"AWECommentPanelContainerSwiftImpl.CommentContainerInnerViewController")]) {
        // 动态获取用户设置的透明度
        float userTransparency = [[[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYCommentBlurTransparent"] floatValue];
        if (userTransparency <= 0 || userTransparency > 1) {
            userTransparency = 0.9;
        }

        // 应用毛玻璃效果
        [DYYYUtils applyBlurEffectToView:self.view transparency:userTransparency blurViewTag:999];
    }
}
%end

%hook AWEFeedVideoButton
- (id)touchUpInsideBlock {
    id r = %orig;

    // 只有收藏按钮才显示确认弹窗
    if (DYYYGetBool(@"DYYYCollectTips") && [self.accessibilityLabel isEqualToString:@"收藏"]) {

        dispatch_async(dispatch_get_main_queue(), ^{
          [DYYYBottomAlertView showAlertWithTitle:@"收藏确认"
                                          message:@"是否确认/取消收藏？"
                                        avatarURL:nil
                                 cancelButtonText:nil
                                confirmButtonText:nil
                                     cancelAction:nil
                                      closeAction:nil
                                    confirmAction:^{
                                      if (r && [r isKindOfClass:NSClassFromString(@"NSBlock")]) {
                                          ((void (^)(void))r)();
                                      }
                                    }];
        });

        return nil;
    }

    return r;
}
%end

%hook AWEPlayInteractionProgressContainerView
- (void)layoutSubviews {
    %orig;
    DYYYApplyFloatClearProgressStateToView(self);

    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYEnableFullScreen"]) {
        return;
    }

    static char kDYProgressBgKey;
    NSArray *bgViews = objc_getAssociatedObject(self, &kDYProgressBgKey);
    if (!bgViews) {
        NSMutableArray *tmp = [NSMutableArray array];
        for (UIView *subview in self.subviews) {
            if ([subview class] == [UIView class]) {
                [tmp addObject:subview];
            }
        }
        bgViews = [tmp copy];
        objc_setAssociatedObject(self, &kDYProgressBgKey, bgViews, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIView *v in bgViews) {
        v.backgroundColor = [UIColor clearColor];
    }
}

%end

%hook AWEFeedProgressSlider

- (void)layoutSubviews {
    %orig;
    DYYYApplyFloatClearProgressStateToView(self);
}

- (void)setAlpha:(CGFloat)alpha {
    if (DYYYGetBool(@"DYYYShowScheduleDisplay")) {
        if (DYYYGetBool(@"DYYYHideVideoProgress")) {
            %orig(0);
        } else {
            %orig(1.0);
        }
    } else {
        %orig;
    }
}

%new
- (NSString *)dyyy_formatTimeFromSeconds:(CGFloat)seconds {
    CGFloat safeSeconds = seconds;
    if (safeSeconds < 0) {
        safeSeconds = 0;
    }

    NSInteger total = (NSInteger)floor(safeSeconds);
    NSInteger hours = total / 3600;
    NSInteger minutes = (total % 3600) / 60;
    NSInteger secs = total % 60;

    if (hours > 0) {
        return [NSString stringWithFormat:@"%02ld:%02ld:%02ld", (long)hours, (long)minutes, (long)secs];
    }
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)minutes, (long)secs];
}

%new
- (CGFloat)dyyy_modelDurationInSeconds {
    id delegate = self.progressSliderDelegate;
    if (!delegate || ![delegate respondsToSelector:@selector(model)]) {
        return 0;
    }

    id model = [delegate valueForKey:@"model"];
    if (!model || ![model respondsToSelector:@selector(videoDuration)]) {
        return 0;
    }

    CGFloat videoDurationMs = [[model valueForKey:@"videoDuration"] doubleValue];
    if (videoDurationMs <= 0) {
        return 0;
    }
    return videoDurationMs / 1000.0;
}

%new
- (CGFloat)dyyy_scheduleVerticalOffset {
    CGFloat verticalOffset = -12.5;
    NSString *offsetValueString = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYTimelineVerticalPosition"];
    if (offsetValueString.length > 0) {
        CGFloat configuredOffset = [offsetValueString floatValue];
        if (configuredOffset != 0) {
            verticalOffset = configuredOffset;
        }
    }
    return verticalOffset;
}

%new
- (void)dyyy_removeScheduleLabels {
    UIView *parentView = self.superview;
    if (!parentView) {
        return;
    }
    [parentView layoutIfNeeded];
    [self layoutIfNeeded];
    [[parentView viewWithTag:10001] removeFromSuperview];
    [[parentView viewWithTag:10002] removeFromSuperview];
}

%new
- (void)dyyy_updateScheduleLabelsWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration {
    if (!DYYYGetBool(@"DYYYShowScheduleDisplay")) {
        [self dyyy_removeScheduleLabels];
        return;
    }

    if (![NSThread isMainThread]) {
        __weak __typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
          [weakSelf dyyy_updateScheduleLabelsWithCurrentTime:currentTime totalDuration:totalDuration];
        });
        return;
    }

    UIView *parentView = self.superview;
    if (!parentView) {
        return;
    }
    [parentView layoutIfNeeded];
    [self layoutIfNeeded];

    NSString *scheduleStyle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYScheduleStyle"];
    BOOL showRightRemainingTime = [scheduleStyle isEqualToString:@"进度条右侧剩余"];
    BOOL showRightCompleteTime = [scheduleStyle isEqualToString:@"进度条右侧完整"];
    BOOL showLeftRemainingTime = [scheduleStyle isEqualToString:@"进度条左侧剩余"];
    BOOL showLeftCompleteTime = [scheduleStyle isEqualToString:@"进度条左侧完整"];

    BOOL shouldShowLeftLabel = !showRightRemainingTime && !showRightCompleteTime;
    BOOL shouldShowRightLabel = !showLeftRemainingTime && !showLeftCompleteTime;

    CGFloat modelDuration = [self dyyy_modelDurationInSeconds];
    CGFloat effectiveTotalDuration = totalDuration > 0 ? totalDuration : modelDuration;
    if (effectiveTotalDuration < 0) {
        effectiveTotalDuration = 0;
    }

    CGFloat effectiveCurrentTime = currentTime;
    if (effectiveCurrentTime < 0) {
        effectiveCurrentTime = 0;
    }
    if (effectiveTotalDuration > 0 && effectiveCurrentTime > effectiveTotalDuration) {
        effectiveCurrentTime = effectiveTotalDuration;
    }

    CGRect sliderFrameInParent = [self convertRect:self.bounds toView:parentView];
    if (CGRectGetWidth(sliderFrameInParent) <= 1.0 || CGRectGetHeight(sliderFrameInParent) <= 1.0) {
        return;
    }
    CGFloat labelYPosition = CGRectGetMinY(sliderFrameInParent) + [self dyyy_scheduleVerticalOffset];
    CGFloat labelHeight = 15.0;
    UIFont *labelFont = [UIFont systemFontOfSize:8];
    NSString *labelColorHex = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYProgressLabelColor"];

    UILabel *leftLabel = (UILabel *)[parentView viewWithTag:10001];
    if (leftLabel && ![leftLabel isKindOfClass:[UILabel class]]) {
        [leftLabel removeFromSuperview];
        leftLabel = nil;
    }

    if (shouldShowLeftLabel) {
        if (!leftLabel) {
            leftLabel = [[UILabel alloc] init];
            leftLabel.backgroundColor = [UIColor clearColor];
            leftLabel.tag = 10001;
            [parentView addSubview:leftLabel];
        }

        leftLabel.font = labelFont;
        NSString *newLeftText = nil;
        if (showLeftRemainingTime) {
            newLeftText = [self dyyy_formatTimeFromSeconds:MAX(effectiveTotalDuration - effectiveCurrentTime, 0)];
        } else if (showLeftCompleteTime) {
            newLeftText = [NSString stringWithFormat:@"%@/%@", [self dyyy_formatTimeFromSeconds:effectiveCurrentTime], [self dyyy_formatTimeFromSeconds:effectiveTotalDuration]];
        } else {
            newLeftText = [self dyyy_formatTimeFromSeconds:effectiveCurrentTime];
        }

        if (![leftLabel.text isEqualToString:newLeftText]) {
            leftLabel.text = newLeftText;
        }
        [leftLabel sizeToFit];
        leftLabel.frame = CGRectMake(CGRectGetMinX(sliderFrameInParent), labelYPosition, CGRectGetWidth(leftLabel.bounds), labelHeight);
        [DYYYUtils applyColorSettingsToLabel:leftLabel colorHexString:labelColorHex];
    } else {
        [leftLabel removeFromSuperview];
    }

    UILabel *rightLabel = (UILabel *)[parentView viewWithTag:10002];
    if (rightLabel && ![rightLabel isKindOfClass:[UILabel class]]) {
        [rightLabel removeFromSuperview];
        rightLabel = nil;
    }

    if (shouldShowRightLabel) {
        if (!rightLabel) {
            rightLabel = [[UILabel alloc] init];
            rightLabel.backgroundColor = [UIColor clearColor];
            rightLabel.tag = 10002;
            [parentView addSubview:rightLabel];
        }

        rightLabel.font = labelFont;
        NSString *newRightText = nil;
        if (showRightRemainingTime) {
            newRightText = [self dyyy_formatTimeFromSeconds:MAX(effectiveTotalDuration - effectiveCurrentTime, 0)];
        } else if (showRightCompleteTime) {
            newRightText = [NSString stringWithFormat:@"%@/%@", [self dyyy_formatTimeFromSeconds:effectiveCurrentTime], [self dyyy_formatTimeFromSeconds:effectiveTotalDuration]];
        } else {
            newRightText = [self dyyy_formatTimeFromSeconds:effectiveTotalDuration];
        }

        if (![rightLabel.text isEqualToString:newRightText]) {
            rightLabel.text = newRightText;
        }
        [rightLabel sizeToFit];
        CGFloat rightLabelX = MAX(CGRectGetMaxX(sliderFrameInParent) - CGRectGetWidth(rightLabel.bounds), CGRectGetMinX(sliderFrameInParent));
        rightLabel.frame = CGRectMake(rightLabelX, labelYPosition, CGRectGetWidth(rightLabel.bounds), labelHeight);
        [DYYYUtils applyColorSettingsToLabel:rightLabel colorHexString:labelColorHex];
    } else {
        [rightLabel removeFromSuperview];
    }
}

- (void)setLimitUpperActionArea:(BOOL)arg1 {
    %orig;
    __weak __typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf dyyy_updateScheduleLabelsWithCurrentTime:0 totalDuration:0];
    });
}

- (void)setHidden:(BOOL)hidden {
    %orig;
    BOOL hideVideoProgress = DYYYGetBool(@"DYYYHideVideoProgress");
    BOOL showScheduleDisplay = DYYYGetBool(@"DYYYShowScheduleDisplay");
    if (hideVideoProgress && showScheduleDisplay && !hidden) {
        self.alpha = 0;
    }
}

%end

%hook AWEPlayInteractionTimestampElement

- (id)timestampLabel {
    UILabel *label = %orig;
    BOOL isEnableArea = DYYYGetBool(@"DYYYEnableArea");
    if (!isEnableArea) {
        return label;
    }

    NSString *labelColorHex = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYLabelColor"];
    if (DYYYGetBool(@"DYYYEnableRandomGradient")) {
        labelColorHex = @"random_gradient";
    }

    BOOL boldEnabled = DYYYGetBool(@"DYYYBoldTimestamp");
    if (boldEnabled && label.font) {
        UIFont *boldFont = [UIFont boldSystemFontOfSize:label.font.pointSize];
        label.font = boldFont;
    }

    NSString *cityCode = self.model.cityCode;
    NSString *regionCode = nil;
    if ([self.model respondsToSelector:@selector(region)]) {
        regionCode = [self.model performSelector:@selector(region)];
    }

    if (cityCode && ([cityCode isEqualToString:@"0"] || [cityCode integerValue] == 0)) {
        cityCode = nil;
    }

    static NSCache *locationCache;
    static NSMutableSet *inFlight;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        locationCache = [[NSCache alloc] init];
        locationCache.countLimit = 100;
        inFlight = [[NSMutableSet alloc] init];
    });

    void (^updateLabelWithLocation)(UILabel *, NSString *) = ^(UILabel *lbl, NSString *location) {
        if (location.length == 0) return;

        NSString *currentText = lbl.text ?: @"";
        if ([currentText containsString:location]) return;

        if ([currentText containsString:@"IP属地："]) {
            NSRange range = [currentText rangeOfString:@"IP属地："];
            NSString *baseText = [currentText substringToIndex:range.location];
            lbl.text = [NSString stringWithFormat:@"%@IP属地：%@", baseText, location];
        } else if (currentText.length > 0) {
            lbl.text = [NSString stringWithFormat:@"%@  IP属地：%@", currentText, location];
        }

        [DYYYUtils applyColorSettingsToLabel:lbl colorHexString:labelColorHex];
    };

    if (cityCode.length == 0 && regionCode.length == 0) {
        updateLabelWithLocation(label, @"未知地区");
        return label;
    }

    NSString *cacheKey = cityCode.length > 0 ? cityCode : regionCode;

    NSString *cachedLocation = [locationCache objectForKey:cacheKey];
    if (cachedLocation) {
        updateLabelWithLocation(label, cachedLocation);

        NSString *ipScaleValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNicknameScale"];
        if (ipScaleValue.length > 0) {
            UIFont *originalFont = label.font;
            CGFloat offset = DYYYGetFloat(@"DYYYIPLabelVerticalOffset");
            if (offset > 0) {
                label.transform = CGAffineTransformMakeTranslation(0, -offset);
            } else {
                label.transform = CGAffineTransformMakeTranslation(0, -3);
            }
            label.font = originalFont;
        }
        return label;
    }

    NSString *displayLocation = nil;

    if (cityCode.length > 0) {
        displayLocation = [CityManager.sharedInstance getCityNameWithCode:cityCode];

        if (!displayLocation) {
            @synchronized(inFlight) {
                if ([inFlight containsObject:cityCode]) {
                    return label;
                }
                [inFlight addObject:cityCode];
            }

            [CityManager fetchLocationWithGeonameId:cityCode completionHandler:^(NSDictionary *locationInfo, NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    @synchronized(inFlight) {
                        [inFlight removeObject:cityCode];
                    }

                    NSString *apiLocation = nil;

                    if (!error && locationInfo) {
                        NSString *localName = locationInfo[@"name"];
                        NSString *adminName1 = locationInfo[@"adminName1"];
                        NSString *countryName = locationInfo[@"countryName"];

                        if (![localName isKindOfClass:[NSString class]]) {
                            localName = nil;
                        }
                        if (![adminName1 isKindOfClass:[NSString class]]) {
                            adminName1 = nil;
                        }
                        if (![countryName isKindOfClass:[NSString class]]) {
                            countryName = nil;
                        }

                        if (countryName.length > 0) {
                            if (adminName1.length > 0 && localName.length > 0 && ![countryName isEqualToString:localName]) {
                                if ([adminName1 isEqualToString:localName]) {
                                    apiLocation = [NSString stringWithFormat:@"%@ %@", countryName, localName];
                                } else {
                                    apiLocation = [NSString stringWithFormat:@"%@ %@ %@", countryName, adminName1, localName];
                                }
                            } else if (localName.length > 0 && ![countryName isEqualToString:localName]) {
                                apiLocation = [NSString stringWithFormat:@"%@ %@", countryName, localName];
                            } else if (adminName1.length > 0 && ![countryName isEqualToString:adminName1]) {
                                apiLocation = [NSString stringWithFormat:@"%@ %@", countryName, adminName1];
                            } else {
                                apiLocation = countryName;
                            }
                        } else if (localName.length > 0) {
                            apiLocation = localName;
                        } else if (adminName1.length > 0) {
                            apiLocation = adminName1;
                        }
                    }

                    if (apiLocation.length > 0) {
                        [locationCache setObject:apiLocation forKey:cacheKey];
                        updateLabelWithLocation(label, apiLocation);
                    } else {
                        if (regionCode.length > 0) {
                            NSString *fallbackCountry = [CityManager.sharedInstance getCountryNameWithCode:regionCode];
                            updateLabelWithLocation(label, fallbackCountry);
                        }
                    }
                });
            }];

            return label;
        }
    }

    if (!displayLocation && !cityCode && regionCode.length > 0) {
        displayLocation = [CityManager.sharedInstance getCountryNameWithCode:regionCode];
    }

    if (!displayLocation) {
        displayLocation = @"未知地区";
        updateLabelWithLocation(label, displayLocation);
        return label;
    }

    [locationCache setObject:displayLocation forKey:cacheKey];
    updateLabelWithLocation(label, displayLocation);

    NSString *ipScaleValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNicknameScale"];
    if (ipScaleValue.length > 0) {
        UIFont *originalFont = label.font;
        CGFloat offset = DYYYGetFloat(@"DYYYIPLabelVerticalOffset");
        if (offset > 0) {
            label.transform = CGAffineTransformMakeTranslation(0, -offset);
        } else {
            label.transform = CGAffineTransformMakeTranslation(0, -3);
        }
        label.font = originalFont;
    }
    return label;
}

+ (BOOL)shouldActiveWithData:(id)arg1 context:(id)arg2 {
    return DYYYGetBool(@"DYYYEnableArea");
}

%end

%hook AWEPlayInteractionProgressController

%new
- (void)dyyy_syncScheduleLabelsWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration {
    if (!DYYYGetBool(@"DYYYShowScheduleDisplay")) {
        return;
    }

    id progressSlider = self.progressSlider;
    if (progressSlider && [progressSlider respondsToSelector:@selector(dyyy_updateScheduleLabelsWithCurrentTime:totalDuration:)]) {
        [progressSlider dyyy_updateScheduleLabelsWithCurrentTime:currentTime totalDuration:totalDuration];
    }

    if ([progressSlider isKindOfClass:[UIView class]]) {
        [(UIView *)progressSlider dyyy_updateScheduleLabelsLegacyWithCurrentTime:currentTime totalDuration:totalDuration model:self.model];
    }
}

- (void)updateProgressSliderWithTime:(CGFloat)arg1 totalDuration:(CGFloat)arg2 {
    %orig;
    [self dyyy_syncScheduleLabelsWithCurrentTime:arg1 totalDuration:arg2];
}

%end

%hook AWEDProgressCoreContainer

%new
- (void)dyyy_syncScheduleLabelsWithCurrentTime:(CGFloat)currentTime totalDuration:(CGFloat)totalDuration {
    if (!DYYYGetBool(@"DYYYShowScheduleDisplay")) {
        return;
    }

    id progressSlider = self.progressSlider;
    if (progressSlider && [progressSlider respondsToSelector:@selector(dyyy_updateScheduleLabelsWithCurrentTime:totalDuration:)]) {
        [progressSlider dyyy_updateScheduleLabelsWithCurrentTime:currentTime totalDuration:totalDuration];
    }

    id model = nil;
    if ([self respondsToSelector:@selector(model)]) {
        model = [self valueForKey:@"model"];
    }

    if ([progressSlider isKindOfClass:[UIView class]]) {
        [(UIView *)progressSlider dyyy_updateScheduleLabelsLegacyWithCurrentTime:currentTime totalDuration:totalDuration model:model];
    }
}

- (void)updateProgressSliderWithTime:(CGFloat)arg1 totalDuration:(CGFloat)arg2 {
    %orig;
    [self dyyy_syncScheduleLabelsWithCurrentTime:arg1 totalDuration:arg2];
}

%end

static char kDYYYOffsetOriginalTransformKey;

// 给容器施加/撤销 DYYY 的下移偏移。首次施加时记下原 transform，
// 偏移关闭时只复原被 DYYY 动过的容器，不误伤抖音自身的 transform。
static void DYYYSetOffsetTransform(UIView *view, BOOL enabled, CGAffineTransform transform) {
    if (!view) {
        return;
    }
    NSValue *original = objc_getAssociatedObject(view, &kDYYYOffsetOriginalTransformKey);
    if (enabled) {
        if (!original) {
            objc_setAssociatedObject(view, &kDYYYOffsetOriginalTransformKey, [NSValue valueWithCGAffineTransform:view.transform], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.transform = transform;
    } else if (original) {
        view.transform = [original CGAffineTransformValue];
        objc_setAssociatedObject(view, &kDYYYOffsetOriginalTransformKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%hook AWEPlayInteractionDescriptionScrollView

- (void)layoutSubviews {
    %orig;

    NSString *descriptionOffsetValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDescriptionVerticalOffset"];
    CGFloat verticalOffset = 0;
    if (descriptionOffsetValue.length > 0) {
        verticalOffset = [descriptionOffsetValue floatValue];
    }

    // 未设置偏移时透传，只复原之前被 DYYY 偏移过的容器，
    // 避免重置抖音自身的布局 transform 导致文章/描述整页跳动
    UIView *grandParentView = self.superview.superview;
    if (verticalOffset == 0) {
        DYYYSetOffsetTransform(grandParentView, NO, CGAffineTransformIdentity);
        return;
    }

    self.transform = CGAffineTransformIdentity;
    DYYYSetOffsetTransform(grandParentView, YES, CGAffineTransformMakeTranslation(0, verticalOffset));
}

%end

// 对新版文案的偏移（33.0以上）
%hook AWEPlayInteractionDescriptionLabel

static char kLongPressGestureKey;
static NSString *const kDYYYLongPressCopyEnabledKey = @"DYYYLongPressCopyTextEnabled";

- (void)didMoveToWindow {
    %orig;

    BOOL longPressCopyEnabled = DYYYGetBool(kDYYYLongPressCopyEnabledKey);

    if (![[NSUserDefaults standardUserDefaults] objectForKey:kDYYYLongPressCopyEnabledKey]) {
        longPressCopyEnabled = NO;
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:kDYYYLongPressCopyEnabledKey];
    }

    UIGestureRecognizer *existingGesture = objc_getAssociatedObject(self, &kLongPressGestureKey);
    if (existingGesture && !longPressCopyEnabled) {
        [self removeGestureRecognizer:existingGesture];
        objc_setAssociatedObject(self, &kLongPressGestureKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (longPressCopyEnabled && !objc_getAssociatedObject(self, &kLongPressGestureKey)) {
        UILongPressGestureRecognizer *highPriorityLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleHighPriorityLongPress:)];
        highPriorityLongPress.minimumPressDuration = 0.3;

        [self addGestureRecognizer:highPriorityLongPress];

        UIView *currentView = self;
        while (currentView.superview) {
            currentView = currentView.superview;

            for (UIGestureRecognizer *recognizer in currentView.gestureRecognizers) {
                if ([recognizer isKindOfClass:[UILongPressGestureRecognizer class]] || [recognizer isKindOfClass:[UIPinchGestureRecognizer class]]) {
                    [recognizer requireGestureRecognizerToFail:highPriorityLongPress];
                }
            }
        }

        objc_setAssociatedObject(self, &kLongPressGestureKey, highPriorityLongPress, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%new
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if ([gestureRecognizer.view isEqual:self] && [gestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) {
        return NO;
    }
    return YES;
}

%new
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if ([gestureRecognizer.view isEqual:self] && [gestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) {
        return YES;
    }
    return NO;
}

%new
- (void)handleHighPriorityLongPress:(UILongPressGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer.state == UIGestureRecognizerStateBegan) {

        NSString *description = self.text;

        if (description.length > 0) {
            [[UIPasteboard generalPasteboard] setString:description];
            [DYYYToast showSuccessToastWithMessage:@"视频文案已复制"];
        }
    }
}

- (void)layoutSubviews {
    %orig;

    NSString *descriptionOffsetValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDescriptionVerticalOffset"];
    CGFloat verticalOffset = 0;
    if (descriptionOffsetValue.length > 0) {
        verticalOffset = [descriptionOffsetValue floatValue];
    }

    // 未设置偏移时透传，只复原之前被 DYYY 偏移过的容器，
    // 避免重置抖音自身的布局 transform 导致文章/描述整页跳动
    UIView *grandParentView = self.superview.superview;
    if (verticalOffset == 0) {
        DYYYSetOffsetTransform(grandParentView, NO, CGAffineTransformIdentity);
        return;
    }

    self.transform = CGAffineTransformIdentity;
    DYYYSetOffsetTransform(grandParentView, YES, CGAffineTransformMakeTranslation(0, verticalOffset));
}

%end

%hook AWEUserNameLabel

- (void)layoutSubviews {
    %orig;

    // 添加垂直偏移支持
    NSString *verticalOffsetValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNicknameVerticalOffset"];
    CGFloat verticalOffset = 0;
    if (verticalOffsetValue.length > 0) {
        verticalOffset = [verticalOffsetValue floatValue];
    }

    // 未设置偏移时透传，只复原之前被 DYYY 偏移过的容器，
    // 避免重置抖音自身的布局 transform 导致昵称/文章容器整页跳动
    UIView *grandParentView = self.superview.superview;
    if (verticalOffset == 0) {
        DYYYSetOffsetTransform(grandParentView, NO, CGAffineTransformIdentity);
        return;
    }

    self.transform = CGAffineTransformIdentity;

    // 检查祖父视图是否为 AWEBaseElementView 类型
    if (grandParentView && [grandParentView.superview isKindOfClass:%c(AWEBaseElementView)]) {
        CGRect scaledFrame = grandParentView.frame;
        CGFloat translationX = -scaledFrame.origin.x;

        DYYYSetOffsetTransform(grandParentView, YES, CGAffineTransformMakeTranslation(translationX, verticalOffset));
    }
}

%end

%hook AWEFeedVideoButton

- (void)setImage:(id)arg1 {
    UIImage *imageToApply = arg1;
    NSString *nameString = nil;

    if ([self respondsToSelector:@selector(imageNameString)]) {
        IMP imp = [self methodForSelector:@selector(imageNameString)];
        if (imp) {
            NSString *(*func)(id, SEL) = (NSString * (*)(id, SEL)) imp;
            if (func) {
                nameString = func(self, @selector(imageNameString));
            }
        }
    }

    NSString *customFileName = DYYYCustomIconFileNameForButtonName(nameString);
    if (customFileName.length > 0) {
        UIImage *customImage = DYYYLoadCustomImage(customFileName, CGSizeMake(44.0, 44.0));
        if (customImage) {
            imageToApply = customImage;
        }
    }

    %orig(imageToApply);
}

%end

%hook AWENormalModeTabBarGeneralPlusButton
- (void)setImage:(UIImage *)image forState:(UIControlState)state {

    UIImage *imageToApply = image;
    if ([self.accessibilityLabel isEqualToString:@"拍摄"]) {
        UIImage *customImage = DYYYLoadCustomImage(@"tab_plus.png", CGSizeZero);
        if (customImage) {
            imageToApply = customImage;
        }
    }

    %orig(imageToApply, state);
}
%end

// 获取资源的地址
%hook AWEURLModel
%new - (NSURL *)getDYYYSrcURLDownload {
    NSURL *bestURL;
    for (NSString *url in self.originURLList) {
        if ([url containsString:@"video_mp4"] || [url containsString:@".jpeg"] || [url containsString:@".mp3"]) {
            bestURL = [NSURL URLWithString:url];
        }
    }

    if (bestURL == nil) {
        bestURL = [NSURL URLWithString:[self.originURLList firstObject]];
    }

    return bestURL;
}
%end

// 屏蔽版本更新
%hook AWEVersionUpdateManager

- (void)startVersionUpdateWorkflow:(id)arg1 completion:(id)arg2 {
    if (DYYYGetBool(@"DYYYNoUpdates")) {
        if (arg2) {
            void (^completionBlock)(void) = arg2;
            completionBlock();
        }
    } else {
        %orig;
    }
}

- (id)workflow {
    return DYYYGetBool(@"DYYYNoUpdates") ? nil : %orig;
}

- (id)badgeModule {
    return DYYYGetBool(@"DYYYNoUpdates") ? nil : %orig;
}

%end

// 应用内推送毛玻璃效果
%hook AWEInnerNotificationWindow

- (void)layoutSubviews {
    %orig;
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYEnableNotificationTransparency"]) {
        [self setupBlurEffectForNotificationView];
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window && DYYYGetBool(@"DYYYEnableNotificationTransparency")) {
        [self setupBlurEffectForNotificationView];
    }
}

%new
- (void)setupBlurEffectForNotificationView {
    for (UIView *subview in self.subviews) {
        if ([NSStringFromClass([subview class]) containsString:@"AWEInnerNotificationContainerView"]) {
            [self applyBlurEffectToView:subview];
            break;
        }
    }
}

%new
- (void)applyBlurEffectToView:(UIView *)containerView {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!containerView) {
          return;
      }

      containerView.backgroundColor = [UIColor clearColor];

      float userRadius = [[[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNotificationCornerRadius"] floatValue];
      if (!userRadius || userRadius < 0 || userRadius > 50) {
          userRadius = 12;
      }

      containerView.layer.cornerRadius = userRadius;
      containerView.layer.masksToBounds = YES;

      for (UIView *subview in containerView.subviews) {
          if ([subview isKindOfClass:[UIVisualEffectView class]] && subview.tag == 999) {
              [subview removeFromSuperview];
          }
      }

      BOOL isDarkMode = [DYYYUtils isDarkMode];
      UIBlurEffectStyle blurStyle = isDarkMode ? UIBlurEffectStyleDark : UIBlurEffectStyleLight;
      UIBlurEffect *blurEffect = [UIBlurEffect effectWithStyle:blurStyle];
      UIVisualEffectView *blurView = [[UIVisualEffectView alloc] initWithEffect:blurEffect];

      blurView.frame = containerView.bounds;
      blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
      blurView.tag = 999;
      blurView.layer.cornerRadius = userRadius;
      blurView.layer.masksToBounds = YES;

      float userTransparency = [[[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYCommentBlurTransparent"] floatValue];
      if (userTransparency <= 0 || userTransparency > 1) {
          userTransparency = 0.5;
      }

      blurView.alpha = userTransparency;

      [containerView insertSubview:blurView atIndex:0];

      [self clearBackgroundRecursivelyInView:containerView];

      [self setLabelsColorWhiteInView:containerView];
    });
}

%new
- (void)setLabelsColorWhiteInView:(UIView *)view {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)subview;
            NSString *text = label.text;

            if (![text isEqualToString:@"回复"] && ![text isEqualToString:@"查看"] && ![text isEqualToString:@"续火花"]) {
                label.textColor = [UIColor whiteColor];
            }
        }
        [self setLabelsColorWhiteInView:subview];
    }
}

%new
- (void)clearBackgroundRecursivelyInView:(UIView *)view {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:[UIVisualEffectView class]] && subview.tag == 999 && [subview isKindOfClass:[UIButton class]]) {
            continue;
        }
        subview.backgroundColor = [UIColor clearColor];
        [self clearBackgroundRecursivelyInView:subview];
    }
}

%end

// 为 AWEUserActionSheetView 添加毛玻璃效果
%hook AWEUserActionSheetView

- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYEnableSheetBlur")) {
        [self applyBlurEffectAndWhiteText];
    }
}

%new
- (void)applyBlurEffectAndWhiteText {
    // 应用毛玻璃效果到容器视图
    if (self.containerView) {
        self.containerView.backgroundColor = [UIColor clearColor];

        // 动态获取用户设置的透明度
        float userTransparency = [[[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYSheetBlurTransparent"] floatValue];
        if (userTransparency <= 0 || userTransparency > 1) {
            userTransparency = 0.9; // 默认值0.9
        }

        [DYYYUtils applyBlurEffectToView:self.containerView transparency:userTransparency blurViewTag:9999];
        [DYYYUtils clearBackgroundRecursivelyInView:self.containerView];
        // 调用新的通用方法设置文本颜色，这里没有排除需求，所以传入 nil Block
        [DYYYUtils applyTextColorRecursively:[UIColor whiteColor] inView:self.containerView shouldExcludeViewBlock:nil];
    }
}

%end

%hook _TtC33AWECommentLongPressPanelSwiftImpl32CommentLongPressPanelCopyElement

- (void)elementTapped {
    if (!DYYYGetBool(@"DYYYCommentCopyText")) {
        %orig;
        return;
    }

    AWECommentLongPressPanelContext *commentPageContext = [self commentPageContext];
    AWECommentModel *selectdComment = [commentPageContext selectdComment];
    if (!selectdComment) {
        AWECommentLongPressPanelParam *params = [commentPageContext params];
        selectdComment = [params selectdComment];
    }
    NSString *descText = [selectdComment content];
    if (descText.length == 0) {
        %orig;
        return;
    }

    [[UIPasteboard generalPasteboard] setString:descText];
    [DYYYToast showSuccessToastWithMessage:@"评论已复制"];
}
%end

// 启用自动勾选原图
%hook AWEIMPhotoPickerFunctionModel

- (void)setUseShadowIcon:(BOOL)arg1 {
    BOOL enabled = DYYYGetBool(@"DYYYAutoSelectOriginalPhoto");
    if (enabled) {
        %orig(YES);
    } else {
        %orig(arg1);
    }
}

- (BOOL)isSelected {
    BOOL enabled = DYYYGetBool(@"DYYYAutoSelectOriginalPhoto");
    if (enabled) {
        return YES;
    }
    return %orig;
}

%end

// 屏蔽直播PCDN
%hook HTSLiveStreamPcdnManager

+ (void)start {
    BOOL disablePCDN = DYYYGetBool(@"DYYYDisableLivePCDN");
    if (!disablePCDN) {
        %orig;
    } else {
        DYYYLog(@"[DYYY] HTSLiveStreamPcdnManager start blocked");
    }
}

+ (void)configAndStartLiveIO {
    BOOL disablePCDN = DYYYGetBool(@"DYYYDisableLivePCDN");
    if (!disablePCDN) {
        %orig;
    } else {
        DYYYLog(@"[DYYY] HTSLiveStreamPcdnManager configAndStartLiveIO blocked");
    }
}

%end

// PCDN启动任务hook
%hook IESLiveLaunchTaskPcdn

- (void)excute {
    BOOL disablePCDN = DYYYGetBool(@"DYYYDisableLivePCDN");
    if (disablePCDN) {
        DYYYLog(@"[DYYY] IESLiveLaunchTaskPcdn excute blocked");
        return;
    }
    %orig;
}

%end

// 投屏忽略 VPN 检测
%hook BDByteCastUtils

+ (BOOL)netVPNStatus {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        return NO;
    }
    return %orig;
}

%end

%hook BDByteCastNetUtilities

- (BOOL)getVPNStatus {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        return NO;
    }
    return %orig;
}

%end

%hook BDByteCastMonitorManager

- (BOOL)netVPNStatus {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        return NO;
    }
    return %orig;
}

- (void)setNetVPNStatus:(BOOL)netVPNStatus {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        %orig(NO);
        return;
    }
    %orig(netVPNStatus);
}

%end

%hook BDByteCastEnvInfo

- (BOOL)isVPNActive {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        return NO;
    }
    return %orig;
}

- (void)setIsVPNActive:(BOOL)isVPNActive {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        %orig(NO);
        return;
    }
    %orig(isVPNActive);
}

%end

%hook BDByteScreenCastContext

- (BOOL)isVPNActive {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        return NO;
    }
    return %orig;
}

- (void)setIsVPNActive:(BOOL)isVPNActive {
    if (DYYYGetBool(@"DYYYDisableCastVPNCheck")) {
        %orig(NO);
        return;
    }
    %orig(isVPNActive);
}

%end

// 调整直播默认清晰度功能
static NSArray<NSString *> *dyyy_qualityRank = nil;

%hook HTSLiveStreamQualityFragment

- (void)setupStreamQuality:(id)arg1 {
    %orig;

    NSString *preferredQuality = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYLiveQuality"];
    if (!preferredQuality || [preferredQuality isEqualToString:@"自动"]) {
        DYYYLog(@"[DYYY] Live quality auto - skipping hook");
        return;
    }

    BOOL preferLower = YES;
    DYYYLog(@"[DYYY] preferredQuality=%@ preferLower=%@", preferredQuality, @(preferLower));

    NSArray *qualities = self.streamQualityArray;
    if (!qualities || qualities.count == 0) {
        qualities = [self getQualities];
    }
    if (!qualities || qualities.count == 0) {
        return;
    }

    if (!dyyy_qualityRank) {
        dyyy_qualityRank = @[ @"蓝光帧彩", @"蓝光", @"超清", @"高清", @"标清" ];
    }
    NSArray *orderedNames = dyyy_qualityRank;

    // Map available names to their indices in the provided order
    NSMutableDictionary<NSString *, NSNumber *> *nameToIndex = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *availableNames = [NSMutableArray array];
    NSMutableArray<NSNumber *> *rankArray = [NSMutableArray array];
    for (NSInteger i = 0; i < qualities.count; i++) {
        id q = qualities[i];
        NSString *name = nil;
        if ([q respondsToSelector:@selector(name)]) {
            name = [q name];
        } else {
            name = [q valueForKey:@"name"];
        }
        if (name) {
            [availableNames addObject:name];
            nameToIndex[name] = @(i);
            NSInteger rank = [orderedNames indexOfObject:name];
            if (rank != NSNotFound) {
                [rankArray addObject:@(rank)];
            }
        }
    }
    DYYYLog(@"[DYYY] available qualities: %@", availableNames);

    BOOL qualityDesc = YES; // ranks ascending -> high to low
    BOOL qualityAsc = YES;  // ranks descending -> low to high
    for (NSInteger i = 1; i < rankArray.count; i++) {
        NSInteger prev = rankArray[i - 1].integerValue;
        NSInteger curr = rankArray[i].integerValue;
        if (curr < prev) {
            qualityDesc = NO;
        }
        if (curr > prev) {
            qualityAsc = NO;
        }
    }

    NSInteger count = availableNames.count;
    NSInteger (^convertIndex)(NSInteger) = ^NSInteger(NSInteger idx) {
      if (qualityAsc && !qualityDesc) {
          return count - 1 - idx;
      }
      return idx;
    };

    NSArray *searchOrder = orderedNames;

    NSNumber *indexToUse = nameToIndex[preferredQuality];
    if (indexToUse) {
        NSInteger finalIdx = convertIndex(indexToUse.integerValue);
        DYYYLog(@"[DYYY] exact quality %@ found at index %ld", preferredQuality, (long)finalIdx);
        [self setResolutionWithIndex:finalIdx isManual:YES beginChange:nil completion:nil];
        return;
    }

    NSInteger targetPos = [orderedNames indexOfObject:preferredQuality];
    if (targetPos == NSNotFound) {
        DYYYLog(@"[DYYY] preferred quality %@ not in list", preferredQuality);
        return;
    }

    NSInteger step = preferLower ? 1 : -1;
    BOOL applied = NO;
    for (NSInteger pos = targetPos + step; pos >= 0 && pos < searchOrder.count; pos += step) {
        NSString *candidate = searchOrder[pos];
        NSNumber *idx = nameToIndex[candidate];
        if (idx) {
            NSInteger finalIdx = convertIndex(idx.integerValue);
            DYYYLog(@"[DYYY] fallback quality %@ at index %ld", candidate, (long)finalIdx);
            [self setResolutionWithIndex:finalIdx isManual:YES beginChange:nil completion:nil];
            applied = YES;
            break;
        }
    }
    if (!applied) {
        DYYYLog(@"[DYYY] no suitable fallback quality found");
    }
}

%end

// 强制启用新版抖音长按 UI（现代风）
%hook AWELongPressPanelDataManager
+ (BOOL)enableModernLongPressPanelConfigWithSceneIdentifier:(id)arg1 {
    return DYYYGetBool(@"DYYYEnableModernPanel");
}
%end

%hook AWELongPressPanelABSettings
+ (NSUInteger)modernLongPressPanelStyleMode {
    if (!DYYYGetBool(@"DYYYEnableModernPanel")) {
        return %orig;
    }

    BOOL forceBlur = DYYYGetBool(@"DYYYLongPressPanelBlur");
    BOOL forceDark = DYYYGetBool(@"DYYYLongPressPanelDark");

    if (forceBlur && forceDark) {
        return 1;
    } else if (!forceBlur && !forceDark) {
        BOOL isDarkMode = [DYYYUtils isDarkMode];
        return isDarkMode ? 1 : 2;
    }
}
%end

%hook AWEModernLongPressPanelUIConfig
+ (NSUInteger)modernLongPressPanelStyleMode {
    if (!DYYYGetBool(@"DYYYEnableModernPanel")) {
        return %orig;
    }

    BOOL forceBlur = DYYYGetBool(@"DYYYLongPressPanelBlur");
    BOOL forceDark = DYYYGetBool(@"DYYYLongPressPanelDark");

    if (forceBlur && forceDark) {
        return 1;
    } else if (!forceBlur && !forceDark) {
        BOOL isDarkMode = [DYYYUtils isDarkMode];
        return isDarkMode ? 1 : 2;
    }
}
%end

// 禁用个人资料自动进入橱窗
%hook AWEUserTabListModel

- (NSInteger)profileLandingTab {
    if (DYYYGetBool(@"DYYYDefaultEnterWorks")) {
        return 0;
    } else {
        return %orig;
    }
}

%end

%group AutoPlay

%hook AWEAwemeDetailTableViewController

- (BOOL)hasIphoneAutoPlaySwitch {
    return YES;
}

%end

%hook AWEAwemeDetailContainerPlayControlConfig

- (BOOL)enableUserProfilePostAutoPlay {
    return YES;
}

%end

%hook AWEFeedIPhoneAutoPlayManager

- (BOOL)isAutoPlayOpen {
    return YES;
}

%end

%hook AWEFeedModuleService

- (BOOL)getFeedIphoneAutoPlayState {
    return YES;
}
%end

%hook AWEFeedIPhoneAutoPlayManager

- (BOOL)getFeedIphoneAutoPlayState {
    BOOL r = %orig;
    return YES;
}
%end

%end

%hook AWEPlayInteractionSpeedController

static CGFloat currentLongPressSpeed = 0;
static CGFloat initialTouchX = 0;
static BOOL isGestureActive = NO;

- (CGFloat)longPressFastSpeedValue {
    float longPressSpeed = DYYYGetFloat(@"DYYYLongPressSpeed");
    if (longPressSpeed == 0) {
        longPressSpeed = 2.0;
    }
    return longPressSpeed;
}

- (void)changeSpeed:(double)speed {
    float longPressSpeed = DYYYGetFloat(@"DYYYLongPressSpeed");

    if (isGestureActive && currentLongPressSpeed > 0) {
        %orig(currentLongPressSpeed);
        return;
    }

    if (speed == 2.0 && longPressSpeed != 0 && longPressSpeed != 2.0) {
        %orig(longPressSpeed);
        return;
    }

    if (speed <= 1.0 && dyyyLongPressLockedSpeedActive) {
        DYYYEndLockedLongPressSpeedAndRestoreIfNeeded();
    }

    %orig(speed);
}

- (void)handleLongPressFastSpeed:(UILongPressGestureRecognizer *)gesture {
    BOOL enableSpeedGesture = DYYYGetBool(@"DYYYEnableLongPressSpeedGesture");
    CGPoint location = [gesture locationInView:gesture.view];
    static CGFloat initialTouchY = 0;
    BOOL isBeginning = gesture.state == UIGestureRecognizerStateBegan;
    BOOL isEnding = gesture.state == UIGestureRecognizerStateEnded ||
                    gesture.state == UIGestureRecognizerStateCancelled ||
                    gesture.state == UIGestureRecognizerStateFailed;

    if (isBeginning) {
        dyyyLongPressFastSpeedActive = YES;
        dyyyLongPressLockedSpeedActive = NO;
    } else if (isEnding) {
        isGestureActive = NO;
        currentLongPressSpeed = 0;
        initialTouchY = 0;
        dyyyLongPressFastSpeedActive = NO;
    }

    %orig;

    if (isEnding) {
        DYYYScheduleConfiguredPlaybackSpeedRestore();
    }

    if (!enableSpeedGesture) {
        return;
    }

    if (isBeginning) {
        initialTouchY = location.y;
        isGestureActive = YES;

        float longPressSpeed = DYYYGetFloat(@"DYYYLongPressSpeed");
        if (longPressSpeed == 0) {
            longPressSpeed = 2.0;
        }
        currentLongPressSpeed = longPressSpeed;
    }
    else if (gesture.state == UIGestureRecognizerStateChanged && isGestureActive) {
        CGFloat deltaY = location.y - initialTouchY;
        CGFloat threshold = 10.0;

        if (fabs(deltaY) > threshold) {
            CGFloat speedChange;
            speedChange = (deltaY > 0) ? 0.25 : -0.25;

            CGFloat newSpeed = currentLongPressSpeed + speedChange;
            newSpeed = MAX(0.5, MIN(3.0, newSpeed));

            if (newSpeed != currentLongPressSpeed) {
                currentLongPressSpeed = newSpeed;
                initialTouchY = location.y;
                [self changeSpeed:currentLongPressSpeed];
            }
        }
    }
}

- (void)handleLongPressLockedSpeedBegan {
    dyyyLongPressFastSpeedActive = YES;
    dyyyLongPressLockedSpeedActive = NO;
    %orig;
}

- (void)handleLongPressLockedDoubleSpeedChanged:(id)arg1 gesture:(UIGestureRecognizer *)gesture {
    dyyyLongPressFastSpeedActive = YES;
    dyyyLongPressLockedSpeedActive = NO;
    %orig(arg1, gesture);
}

- (void)handleLongPressLockedDoubleSpeedEnded:(id)arg1 gesture:(UIGestureRecognizer *)gesture {
    %orig(arg1, gesture);
    dyyyLongPressFastSpeedActive = NO;
    dyyyLongPressLockedSpeedActive = YES;
}

- (void)longPressSpeedControlDidChangeSpeed:(double)speed {
    %orig(speed);
    if (speed <= 1.0 && dyyyLongPressLockedSpeedActive) {
        DYYYEndLockedLongPressSpeedAndRestoreIfNeeded();
    }
}
%end

%hook UILabel

- (void)setText:(NSString *)text {
    UIView *superview = self.superview;

    if ([superview isKindOfClass:%c(AFDFastSpeedView)] && text) {
        CGFloat displaySpeed = isGestureActive && currentLongPressSpeed > 0 ? currentLongPressSpeed : DYYYGetFloat(@"DYYYLongPressSpeed");
        if (displaySpeed == 0) {
            displaySpeed = 2.0;
        }

        NSString *speedString = [NSString stringWithFormat:@"%.2f", displaySpeed];
        if ([speedString hasSuffix:@".00"]) {
            speedString = [speedString substringToIndex:speedString.length - 3];
        } else if ([speedString hasSuffix:@"0"] && [speedString containsString:@"."]) {
            speedString = [speedString substringToIndex:speedString.length - 1];
        }

        if ([text containsString:@"2"]) {
            text = [text stringByReplacingOccurrencesOfString:@"2" withString:speedString];
        }
    }

    %orig(text);
}
%end

// 强制启用保存他人头像
%hook AFDProfileAvatarFunctionManager
- (BOOL)shouldShowSaveAvatarItem {
    BOOL shouldEnable = DYYYGetBool(@"DYYYEnableSaveAvatar");
    if (shouldEnable) {
        return YES;
    }
    return %orig;
}
%end

%hook AWECommentMediaDownloadConfigLivePhoto

BOOL commentLivePhotoNotWaterMark = DYYYGetBool(@"DYYYCommentLivePhotoNotWaterMark");

- (BOOL)needClientWaterMark {
    return commentLivePhotoNotWaterMark ? 0 : %orig;
}

- (BOOL)needClientEndWaterMark {
    return commentLivePhotoNotWaterMark ? 0 : %orig;
}

- (id)watermarkConfig {
    return commentLivePhotoNotWaterMark ? nil : %orig;
}

%end

%hook AWECommentImageModel
- (id)downloadUrl {
    if (DYYYGetBool(@"DYYYCommentNotWaterMark")) {
        return self.originUrl;
    }
    return %orig;
}
%end

%group EnableStickerSaveMenu
static __weak YYAnimatedImageView *targetStickerView = nil;
static BOOL dyyyShouldUseLastStickerURL = NO;

%hook _TtCV28AWECommentPanelListSwiftImpl6NEWAPI27CommentCellStickerComponent

- (void)handleLongPressWithGes:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        if ([gesture.view isKindOfClass:%c(YYAnimatedImageView)]) {
            targetStickerView = (YYAnimatedImageView *)gesture.view;
            DYYYLog(@"DYYY 长按表情：%@", targetStickerView);
        } else {
            targetStickerView = nil;
        }
    }

    %orig;
}

%end

%hook _TtC33AWECommentLongPressPanelSwiftImpl37CommentLongPressPanelSaveImageElement

- (BOOL)elementShouldShow {
    BOOL shouldShow = %orig;
    if (!DYYYGetBool(@"DYYYForceDownloadEmotion") && !DYYYGetBool(@"DYYYForceDownloadCommentAudio")) {
        return shouldShow;
    }
    AWECommentLongPressPanelContext *context = [self commentPageContext];
    AWECommentModel *selected = [context selectdComment] ?: [[context params] selectdComment];
    AWEIMStickerModel *sticker = [selected sticker];
    NSArray *originURLList = sticker.staticURLModel.originURLList;
    if (originURLList.count > 0) {
        return YES;
    }
    AWECommentAudioModel *audio = [selected audioModel];
    if (audio && audio.content) {
        return YES;
    }
    return shouldShow;
}

- (void)elementTapped {
    AWECommentLongPressPanelContext *context = [self commentPageContext];
    AWECommentLongPressPanelParam *params = [context params];
    AWECommentModel *comment = [context selectdComment] ?: [params selectdComment];
    
    // 判断保存类型(表情包/音频/图片)
    AWEIMStickerModel *sticker = [comment sticker];
    NSArray *stickerURLList = sticker.staticURLModel.originURLList;
    BOOL hasSticker = (stickerURLList.count > 0);

    AWECommentAudioModel *audio = [comment audioModel];
    BOOL hasAudio = (audio && audio.content);
    
    NSArray *imageList = nil;
    if ([comment respondsToSelector:@selector(imageList)]) {
        imageList = [comment imageList];
    }
    BOOL hasImages = (imageList && imageList.count > 0);
    
    // 表情包保存逻辑
    if (hasSticker && DYYYGetBool(@"DYYYForceDownloadEmotion")) {
        NSString *urlString = dyyyShouldUseLastStickerURL ? stickerURLList.lastObject : stickerURLList.firstObject;
        dyyyShouldUseLastStickerURL = NO;
        NSURL *stickerURL = [NSURL URLWithString:urlString];
        
        if (stickerURL) {
            [DYYYManager downloadMedia:stickerURL
                             mediaType:MediaTypeHeic
                                 audio:nil
                            completion:^(BOOL success) {
                              if (!success && stickerURLList.count > 1) {
                                  dyyyShouldUseLastStickerURL = YES;
                              }
                            }];
            return;
        }
    }

    // 音频保存逻辑
    if (hasAudio && DYYYGetBool(@"DYYYForceDownloadCommentAudio")) {
        NSString *audioContent = audio.content;
        
        NSString *userName = @"未知用户";
        if (comment.author && [comment.author respondsToSelector:@selector(nickname)]) {
            NSString *nickname = [comment.author performSelector:@selector(nickname)];
            if (nickname && nickname.length > 0) {
                userName = nickname;
            }
        }
        
        [DYYYManager downloadAndShareCommentAudio:audioContent
                                         userName:userName
                                       createTime:comment.createTime];
        return;
    }

    // 图片保存逻辑
    if (hasImages && DYYYGetBool(@"DYYYForceDownloadCommentImage")) {
        // 检查 is_pic_inflow 判断是保存全部还是单张
        // is_pic_inflow = 1: 点开具体图片后长按 -> 只保存当前图片
        // is_pic_inflow = 0: 直接在评论区长按 -> 保存全部图片
        NSDictionary *extraParams = [params extraParams];
        BOOL isPicInflow = NO;
        if (extraParams && [extraParams isKindOfClass:[NSDictionary class]]) {
            id isPicInflowValue = extraParams[@"is_pic_inflow"];
            if (isPicInflowValue) {
                isPicInflow = [isPicInflowValue integerValue] == 1;
            }
        }
        
        NSInteger currentIndex = -1; // -1 表示保存全部
        
        if (isPicInflow) {
            // 使用 DYYYUtils 封装的方法查找目标控制器
            UIViewController *topVC = [DYYYUtils topView];
            
            // 获取 Ivar 定义的类和目标控制器类
            Class ivarClass = NSClassFromString(@"AWECommentMediaFeedSwfitImpl.CommentMediaFeedCellViewController");
            Class targetClass = NSClassFromString(@"AWECommentMediaFeedSwfitImpl.CommentMediaFeedCommonImageCellViewController");
            
            if (ivarClass && targetClass && topVC) {
                Ivar multiIndexIvar = class_getInstanceVariable(ivarClass, "currentIndexInMultiImageList");
                if (multiIndexIvar) {
                    UIViewController *cellVC = [DYYYUtils findViewControllerOfClass:targetClass inViewController:topVC];
                    if (cellVC) {
                        ptrdiff_t offset = ivar_getOffset(multiIndexIvar);
                        NSInteger *ptr = (NSInteger *)((char *)(__bridge void *)cellVC + offset);
                        currentIndex = *ptr;
                    }
                }
            }
        }
        
        NSString *hint = (currentIndex >= 0) ? @"正在保存当前图片..." : 
            [NSString stringWithFormat:@"正在保存 %lu 张图片...", (unsigned long)imageList.count];
        [DYYYUtils showToast:hint];
        
        [DYYYManager saveCommentImages:imageList
                            currentIndex:currentIndex
                            completion:^(NSInteger successCount, NSInteger livePhotoCount, NSInteger failedCount) {
            NSMutableString *message = [NSMutableString stringWithFormat:@"成功保存 %ld 张", (long)successCount];
            if (livePhotoCount > 0) {
                [message appendFormat:@"\n(含 %ld 张实况照片)", (long)livePhotoCount];
            }
            if (failedCount > 0) {
                [message appendFormat:@"\n失败 %ld 张", (long)failedCount];
            }
            [DYYYUtils showToast:message];
        }];
        return;
    }
    
    // 默认行为
    %orig;
}

%end

%hook UIMenu

+ (instancetype)menuWithTitle:(NSString *)title image:(UIImage *)image identifier:(UIMenuIdentifier)identifier options:(UIMenuOptions)options children:(NSArray<UIMenuElement *> *)children {
    BOOL hasAddStickerOption = NO;
    BOOL hasSaveLocalOption = NO;

    for (UIMenuElement *element in children) {
        NSString *elementTitle = nil;

        if ([element isKindOfClass:%c(UIAction)]) {
            elementTitle = [(UIAction *)element title];
        } else if ([element isKindOfClass:%c(UICommand)]) {
            elementTitle = [(UICommand *)element title];
        }

        if ([elementTitle isEqualToString:@"添加到表情"]) {
            hasAddStickerOption = YES;
        } else if ([elementTitle isEqualToString:@"保存到相册"]) {
            hasSaveLocalOption = YES;
        }
    }

    if (hasAddStickerOption && !hasSaveLocalOption) {
        NSMutableArray *newChildren = [children mutableCopy];

        UIAction *saveAction = [%c(UIAction) actionWithTitle:@"保存到相册"
                                                                 image:nil
                                                            identifier:nil
                                                               handler:^(__kindof UIAction *_Nonnull action) {
                                                                 // 使用全局变量 targetStickerView 保存当前长按的表情
                                                                 if (targetStickerView) {
                                                                     [DYYYManager saveAnimatedSticker:targetStickerView];
                                                                 } else {
                                                                     [DYYYUtils showToast:@"无法获取表情视图"];
                                                                 }
                                                               }];

        [newChildren addObject:saveAction];
        return %orig(title, image, identifier, options, newChildren);
    }

    return %orig;
}

%end
%end

%hook AWEIMEmoticonPreviewV2

// 添加保存按钮
- (void)layoutSubviews {
    %orig;
    static char kHasSaveButtonKey;
    BOOL DYYYForceDownloadPreviewEmotion = DYYYGetBool(@"DYYYForceDownloadPreviewEmotion");
    if (DYYYForceDownloadPreviewEmotion) {
        if (!objc_getAssociatedObject(self, &kHasSaveButtonKey)) {
            UIButton *saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
            UIImage *downloadIcon = [UIImage systemImageNamed:@"arrow.down.circle"];
            [saveButton setImage:downloadIcon forState:UIControlStateNormal];
            [saveButton setTintColor:[UIColor whiteColor]];
            saveButton.backgroundColor = [UIColor colorWithRed:0.0 green:0.5 blue:0.9 alpha:0.5];

            saveButton.layer.shadowColor = [UIColor blackColor].CGColor;
            saveButton.layer.shadowOffset = CGSizeMake(0, 2);
            saveButton.layer.shadowOpacity = 0.3;
            saveButton.layer.shadowRadius = 3;

            saveButton.translatesAutoresizingMaskIntoConstraints = NO;
            [self addSubview:saveButton];
            CGFloat buttonSize = 24.0;
            saveButton.layer.cornerRadius = buttonSize / 2;

            [NSLayoutConstraint activateConstraints:@[
                [saveButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-15], [saveButton.rightAnchor constraintEqualToAnchor:self.rightAnchor constant:-10],
                [saveButton.widthAnchor constraintEqualToConstant:buttonSize], [saveButton.heightAnchor constraintEqualToConstant:buttonSize]
            ]];

            saveButton.userInteractionEnabled = YES;
            [saveButton addTarget:self action:@selector(dyyy_saveButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
            objc_setAssociatedObject(self, &kHasSaveButtonKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

%new
- (void)dyyy_saveButtonTapped:(UIButton *)sender {
    // 获取表情包URL
    AWEIMEmoticonModel *emoticonModel = self.model;
    if (!emoticonModel) {
        [DYYYUtils showToast:@"无法获取表情包信息"];
        return;
    }

    NSString *urlString = nil;
    MediaType mediaType = MediaTypeImage;

    // 尝试动态URL
    if ([emoticonModel valueForKey:@"animate_url"]) {
        urlString = [emoticonModel valueForKey:@"animate_url"];
    }
    // 如果没有动态URL，则使用静态URL
    else if ([emoticonModel valueForKey:@"static_url"]) {
        urlString = [emoticonModel valueForKey:@"static_url"];
    }
    // 使用animateURLModel获取URL
    else if ([emoticonModel valueForKey:@"animateURLModel"]) {
        AWEURLModel *urlModel = [emoticonModel valueForKey:@"animateURLModel"];
        if (urlModel.originURLList.count > 0) {
            urlString = urlModel.originURLList[0];
        }
    }

    if (!urlString) {
        [DYYYUtils showToast:@"无法获取表情包链接"];
        return;
    }

    NSURL *url = [NSURL URLWithString:urlString];
    [DYYYManager downloadMedia:url
                     mediaType:MediaTypeHeic
                         audio:nil
                    completion:^(BOOL success){
                    }];
}

%end

static NSString *DYYYIMMessageStringValue(id object, NSString *selectorName) {
    if (!object || selectorName.length == 0) {
        return nil;
    }
    SEL selector = NSSelectorFromString(selectorName);
    if (!selector || ![object respondsToSelector:selector]) {
        return nil;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id value = [object performSelector:selector];
#pragma clang diagnostic pop
    if ([value isKindOfClass:[NSString class]] && [value length] > 0) {
        return value;
    }
    return nil;
}

static NSURL *DYYYIMEmotionDownloadURLFromMessage(AWEIMGiphyMessage *giphyMessage) {
    if (!giphyMessage) {
        return nil;
    }
    NSString *urlString = nil;
    if (giphyMessage.giphyURL.originURLList.count > 0) {
        urlString = giphyMessage.giphyURL.originURLList.firstObject;
    }
    if (urlString.length == 0) {
        NSString *animateURL = DYYYIMMessageStringValue(giphyMessage, @"animateURL");
        if (animateURL.length > 0) {
            urlString = animateURL;
        }
    }
    if (urlString.length == 0) {
        NSString *displayIconURL = DYYYIMMessageStringValue(giphyMessage, @"displayIconURL");
        if (displayIconURL.length > 0) {
            urlString = displayIconURL;
        }
    }
    if (urlString.length == 0) {
        return nil;
    }
    return [NSURL URLWithString:urlString];
}

static AWEIMCustomMenuModel *DYYYIMCreateDownloadMenuItem(AWEIMReusableCommonCell *cell) {
    if (!cell) {
        return nil;
    }
    __weak AWEIMReusableCommonCell *weakCell = cell;
    AWEIMCustomMenuModel *menuItem = [%c(AWEIMCustomMenuModel) new];
    menuItem.title = @"保存表情";
    menuItem.imageName = @"im_emoticon_interactive_tab_new";
    menuItem.trackerName = @"保存表情";
    menuItem.willPerformMenuActionSelectorBlock = ^(id arg1) {
      AWEIMReusableCommonCell *strongCell = weakCell;
      if (!strongCell) {
          [DYYYUtils showToast:@"无法获取表情包信息"];
          return;
      }
      AWEIMMessageComponentContext *context = (AWEIMMessageComponentContext *)strongCell.currentContext;
      if (!context || ![context.message isKindOfClass:%c(AWEIMGiphyMessage)]) {
          [DYYYUtils showToast:@"无法获取表情包信息"];
          return;
      }
      NSURL *downloadURL = DYYYIMEmotionDownloadURLFromMessage((AWEIMGiphyMessage *)context.message);
      if (!downloadURL) {
          [DYYYUtils showToast:@"无法获取表情包链接"];
          return;
      }
      [DYYYManager downloadMedia:downloadURL
                       mediaType:MediaTypeHeic
                           audio:nil
                      completion:^(BOOL success){
                      }];
    };
    return menuItem;
}

static NSArray *DYYYIMMenuItemsByAddingDownloadAction(NSArray *menuItems, id cell) {
    if (!DYYYGetBool(@"DYYYForceDownloadIMEmotion")) {
        return menuItems;
    }
    if (!menuItems || !cell) {
        return menuItems;
    }
    AWEIMReusableCommonCell *commonCell = [cell isKindOfClass:%c(AWEIMReusableCommonCell)] ? (AWEIMReusableCommonCell *)cell : nil;
    if (!commonCell) {
        return menuItems;
    }
    AWEIMMessageComponentContext *context = (AWEIMMessageComponentContext *)commonCell.currentContext;
    if (!context || ![context.message isKindOfClass:%c(AWEIMGiphyMessage)]) {
        return menuItems;
    }
    for (AWEIMCustomMenuModel *item in menuItems) {
        if ([item isKindOfClass:%c(AWEIMCustomMenuModel)] && [item.title isEqualToString:@"保存表情"]) {
            return menuItems;
        }
    }
    NSMutableArray *newMenuItems = [menuItems mutableCopy];
    AWEIMCustomMenuModel *downloadItem = DYYYIMCreateDownloadMenuItem(commonCell);
    if (downloadItem) {
        [newMenuItems addObject:downloadItem];
    }
    return newMenuItems ?: menuItems;
}

%group DYYYIMMenuLegacyGroup
%hook AWEIMCustomMenuComponent
- (void)msg_showMenuForBubbleFrameInScreen:(CGRect)bubbleFrame tapLocationInScreen:(CGPoint)tapLocation menuItemList:(NSArray *)menuItems moreEmoticon:(BOOL)moreEmoticon onCell:(id)cell extra:(id)extra {
    NSArray *updatedMenuItems = DYYYIMMenuItemsByAddingDownloadAction(menuItems, cell);
    %orig(bubbleFrame, tapLocation, updatedMenuItems, moreEmoticon, cell, extra);
}
%end
%end

%group DYYYIMMenuTapLocationGroup
%hook AWEIMCustomMenuComponent
- (void)msg_showMenuForBubbleFrameInScreen:(CGRect)bubbleFrame tapLocationInScreen:(CGPoint)tapLocation menuItemList:(NSArray *)menuItems menuPanelOptions:(unsigned long long)menuPanelOptions moreEmoticon:(BOOL)moreEmoticon onCell:(id)cell extra:(id)extra {
    NSArray *updatedMenuItems = DYYYIMMenuItemsByAddingDownloadAction(menuItems, cell);
    %orig(bubbleFrame, tapLocation, updatedMenuItems, menuPanelOptions, moreEmoticon, cell, extra);
}
%end
%end

%group DYYYIMMenuHighLowGroup
%hook AWEIMCustomMenuComponent
- (void)msg_showMenuForBubbleFrameInScreen:(CGRect)bubbleFrame highLocationInScreen:(CGPoint)highLocation lowLocationInScreen:(CGPoint)lowLocation tryHighLocationFirst:(BOOL)tryHighLocationFirst menuItemList:(NSArray *)menuItems menuPanelOptions:(unsigned long long)menuPanelOptions onCell:(id)cell extra:(id)extra {
    NSArray *updatedMenuItems = DYYYIMMenuItemsByAddingDownloadAction(menuItems, cell);
    %orig(bubbleFrame, highLocation, lowLocation, tryHighLocationFirst, updatedMenuItems, menuPanelOptions, cell, extra);
}
%end
%end

%hook AWEFeedTabJumpGuideView

- (void)layoutSubviews {
    %orig;
    [self removeFromSuperview];
}

%end

%hook AWEFeedLiveMarkView
- (void)setHidden:(BOOL)hidden {
    if (DYYYGetBool(@"DYYYHideAvatarLive") || DYYYGetBool(@"DYYYHideAvatarButton")) {
        hidden = YES;
    }

    %orig(hidden);
}
%end

static id DYYYAvatarObjectForSelector(id object, SEL selector) {
    if (!object || !selector || ![object respondsToSelector:selector]) {
        return nil;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [object performSelector:selector];
#pragma clang diagnostic pop
}

static UIView *DYYYAvatarViewForSelector(id object, SEL selector) {
    id value = DYYYAvatarObjectForSelector(object, selector);
    return [value isKindOfClass:[UIView class]] ? value : nil;
}

static char kDYYYAvatarFollowDeferredApplyKey;
static char kDYYYAvatarFollowScopeViewKey;
static char kDYYYAvatarActionHiddenViewKey;
static char kDYYYAvatarActionRemovedViewKey;
static char kDYYYAvatarActionChromeViewKey;
static char kDYYYAvatarActionHiddenLayerKey;
static char kDYYYAvatarActionChromeLayerKey;
static char kDYYYAvatarSurroundingHiddenViewKey;

static BOOL DYYYAvatarFollowOptionsEnabled(void) {
    return DYYYGetBool(@"DYYYHideLOTAnimationView") || DYYYGetBool(@"DYYYHideFollowPromptView");
}

static BOOL DYYYShouldForceHideAvatarActionLayer(CALayer *layer) {
    return layer && objc_getAssociatedObject(layer, &kDYYYAvatarActionHiddenLayerKey) && DYYYAvatarFollowOptionsEnabled();
}

static BOOL DYYYShouldClearAvatarActionLayer(CALayer *layer) {
    if (!layer || (!objc_getAssociatedObject(layer, &kDYYYAvatarActionChromeLayerKey) &&
                   !objc_getAssociatedObject(layer, &kDYYYAvatarActionHiddenLayerKey))) {
        return NO;
    }
    return DYYYAvatarFollowOptionsEnabled();
}

static void DYYYMarkAvatarActionLayerHidden(CALayer *layer) {
    if (!layer) {
        return;
    }

    objc_setAssociatedObject(layer, &kDYYYAvatarActionHiddenLayerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    layer.hidden = YES;
    for (CALayer *sublayer in [layer.sublayers copy]) {
        DYYYMarkAvatarActionLayerHidden(sublayer);
    }
}

static void DYYYMarkAvatarActionLayerChrome(CALayer *layer) {
    if (!layer) {
        return;
    }

    objc_setAssociatedObject(layer, &kDYYYAvatarActionChromeLayerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    layer.contents = nil;
    layer.opaque = NO;
    layer.backgroundColor = UIColor.clearColor.CGColor;
    layer.borderWidth = 0.0;
    layer.borderColor = UIColor.clearColor.CGColor;
    layer.shadowOpacity = 0.0;
    layer.shadowColor = UIColor.clearColor.CGColor;
    if ([layer isKindOfClass:[CAShapeLayer class]]) {
        CAShapeLayer *shapeLayer = (CAShapeLayer *)layer;
        shapeLayer.fillColor = UIColor.clearColor.CGColor;
        shapeLayer.strokeColor = UIColor.clearColor.CGColor;
    }

    for (CALayer *sublayer in [layer.sublayers copy]) {
        DYYYMarkAvatarActionLayerHidden(sublayer);
    }
}

static void DYYYPrepareAvatarActionSublayer(CALayer *parentLayer, CALayer *sublayer) {
    if (!parentLayer || !sublayer) {
        return;
    }

    BOOL isSuppressedTree = objc_getAssociatedObject(parentLayer, &kDYYYAvatarActionChromeLayerKey) ||
                            objc_getAssociatedObject(parentLayer, &kDYYYAvatarActionHiddenLayerKey);
    if (isSuppressedTree && DYYYAvatarFollowOptionsEnabled()) {
        DYYYMarkAvatarActionLayerHidden(sublayer);
    }
}

static void DYYYMarkAvatarActionViewHidden(UIView *view) {
    if (!view) {
        return;
    }

    objc_setAssociatedObject(view, &kDYYYAvatarActionHiddenViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.hidden = YES;
}

static BOOL DYYYShouldForceAvatarActionViewHidden(UIView *view) {
    if (!view) {
        return NO;
    }

    BOOL hideVisual = objc_getAssociatedObject(view, &kDYYYAvatarActionHiddenViewKey) != nil;
    BOOL removeView = objc_getAssociatedObject(view, &kDYYYAvatarActionRemovedViewKey) != nil;
    if (!hideVisual && !removeView) {
        return NO;
    }
    return (hideVisual && DYYYAvatarFollowOptionsEnabled()) || (removeView && DYYYGetBool(@"DYYYHideFollowPromptView"));
}

static BOOL DYYYShouldClearAvatarActionViewChrome(UIView *view) {
    return view && objc_getAssociatedObject(view, &kDYYYAvatarActionChromeViewKey) && DYYYGetBool(@"DYYYHideLOTAnimationView");
}

static void DYYYHideAvatarVisualForSelector(id object, SEL selector) {
    UIView *view = DYYYAvatarViewForSelector(object, selector);
    if (view) {
        view.hidden = YES;
    }
}

static void DYYYMarkAvatarSurroundingViewHidden(UIView *view) {
    if (!view) {
        return;
    }

    objc_setAssociatedObject(view, &kDYYYAvatarSurroundingHiddenViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.hidden = YES;
    view.userInteractionEnabled = NO;
}

static BOOL DYYYShouldForceAvatarSurroundingViewHidden(UIView *view) {
    return view && objc_getAssociatedObject(view, &kDYYYAvatarSurroundingHiddenViewKey) && DYYYGetBool(@"DYYYHideAvatarButton");
}

static void DYYYHideAvatarSurroundingVisualForSelector(id object, SEL selector) {
    UIView *view = DYYYAvatarViewForSelector(object, selector);
    DYYYMarkAvatarSurroundingViewHidden(view);
}

static void DYYYApplyAvatarSurroundingSettingsForOwner(id owner) {
    if (!owner || !DYYYGetBool(@"DYYYHideAvatarButton")) {
        return;
    }

    for (NSString *selectorName in @[
             @"colorRingView",
             @"storyRingView",
             @"story25RingView",
             @"decorationView",
             @"avatarDecorationView",
             @"avatarPendantView",
             @"avatarLiveMarkView",
             @"liveMarkView",
             @"avatarLiveTagView",
             @"liveTagView",
         ]) {
        DYYYHideAvatarSurroundingVisualForSelector(owner, NSSelectorFromString(selectorName));
    }
}

static void DYYYRemoveAvatarView(UIView *view) {
    if (!view) {
        return;
    }
    objc_setAssociatedObject(view, &kDYYYAvatarActionRemovedViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.hidden = YES;
    view.userInteractionEnabled = NO;
}

static void DYYYRemoveAvatarViewForSelector(id object, SEL selector) {
    UIView *view = DYYYAvatarViewForSelector(object, selector);
    DYYYRemoveAvatarView(view);
}

static void DYYYHideAvatarFollowLayerContents(UIView *view) {
    if (!view) {
        return;
    }
    objc_setAssociatedObject(view, &kDYYYAvatarActionChromeViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.backgroundColor = UIColor.clearColor;
    view.opaque = NO;
    DYYYMarkAvatarActionLayerChrome(view.layer);
}

static void DYYYClearAvatarActionLayerChrome(CALayer *layer) {
    DYYYMarkAvatarActionLayerChrome(layer);
}

static void DYYYClearAvatarActionSubviewChrome(UIView *view) {
    if (!view) {
        return;
    }

    objc_setAssociatedObject(view, &kDYYYAvatarActionChromeViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.backgroundColor = UIColor.clearColor;
    view.opaque = NO;
    DYYYClearAvatarActionLayerChrome(view.layer);

    for (UIView *subview in [view.subviews copy]) {
        DYYYClearAvatarActionSubviewChrome(subview);
    }
}

static void DYYYClearAvatarActionViewChrome(UIView *view) {
    if (!view) {
        return;
    }

    objc_setAssociatedObject(view, &kDYYYAvatarActionChromeViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.backgroundColor = UIColor.clearColor;
    view.opaque = NO;
    DYYYClearAvatarActionLayerChrome(view.layer);

    for (UIView *subview in [view.subviews copy]) {
        DYYYClearAvatarActionSubviewChrome(subview);
    }
}

static BOOL DYYYIsLegacyAvatarFollowAnimationView(UIView *view) {
    Class promptClass = NSClassFromString(@"AWEPlayInteractionFollowPromptView");
    UIView *ancestor = view.superview;
    for (NSInteger depth = 0; ancestor && depth < 6; depth++, ancestor = ancestor.superview) {
        if (promptClass && [ancestor isKindOfClass:promptClass]) {
            return YES;
        }
    }
    return NO;
}

static BOOL DYYYHideAvatarFollowIconInView(UIView *view) {
    if (!view) {
        return NO;
    }

    NSString *className = NSStringFromClass(view.class);
    if ([className isEqualToString:@"LOTAnimationView"]) {
        DYYYHideAvatarFollowLayerContents(view);
        return YES;
    }

    if ([className isEqualToString:@"AWEPlayInteractionStaticFollowAnimationView"]) {
        BOOL foundIcon = NO;
        for (NSString *selectorName in @[ @"plusImageView", @"tickImageView" ]) {
            UIView *iconView = DYYYAvatarViewForSelector(view, NSSelectorFromString(selectorName));
            if (iconView) {
                DYYYMarkAvatarActionViewHidden(iconView);
                foundIcon = YES;
            }
        }
        if (!foundIcon) {
            DYYYHideAvatarFollowLayerContents(view);
        }
        return YES;
    }

    BOOL foundIcon = NO;
    for (UIView *subview in view.subviews) {
        foundIcon = DYYYHideAvatarFollowIconInView(subview) || foundIcon;
    }
    return foundIcon;
}

static BOOL DYYYIsAvatarFollowContainerView(UIView *view) {
    NSString *className = NSStringFromClass(view.class);
    return [className containsString:@"Follow"] || [className containsString:@"follow"] ||
           [className containsString:@"Prompt"] || [className containsString:@"Add"] ||
           [className containsString:@"SendMessage"] || [className containsString:@"sendMessage"] ||
           [className containsString:@"SendMsg"] || [className containsString:@"sendMsg"] ||
           [className containsString:@"EnterStore"] || [className containsString:@"enterStore"] ||
           [className containsString:@"LinkIcon"] || [className containsString:@"linkIcon"];
}

static BOOL DYYYIsSmallAvatarFollowBadgeView(UIView *view) {
    CGFloat width = CGRectGetWidth(view.bounds);
    CGFloat height = CGRectGetHeight(view.bounds);
    return width > 0.0 && height > 0.0 && width <= 52.0 && height <= 52.0;
}

static UIView *DYYYAvatarFollowRemovalTargetForView(UIView *view, UIView *rootView) {
    UIView *target = view;
    UIView *ancestor = view.superview;
    while (ancestor && ancestor != rootView) {
        if (DYYYIsAvatarFollowContainerView(ancestor) || DYYYIsSmallAvatarFollowBadgeView(ancestor)) {
            target = ancestor;
            ancestor = ancestor.superview;
            continue;
        }
        break;
    }
    return target;
}

static BOOL DYYYHideAvatarAuxiliaryActionVisualsInView(UIView *view) {
    if (!view) {
        return NO;
    }

    NSString *className = NSStringFromClass(view.class);
    BOOL isActionVisual = [view isKindOfClass:[UIImageView class]] ||
                          [className containsString:@"GuideAnimation"] ||
                          [className containsString:@"SendMessageImage"] ||
                          [className containsString:@"SendMsgImage"] ||
                          [className containsString:@"EnterStoreImage"] ||
                          [className containsString:@"LinkIcon"];
    if (isActionVisual) {
        DYYYMarkAvatarActionViewHidden(view);
        return YES;
    }

    BOOL foundVisual = NO;
    for (UIView *subview in [view.subviews copy]) {
        foundVisual = DYYYHideAvatarAuxiliaryActionVisualsInView(subview) || foundVisual;
    }
    return foundVisual;
}

static NSArray<NSArray<NSString *> *> *DYYYAvatarAuxiliaryActionSelectorGroups(void) {
    return @[
        @[ @"sendMessageView", @"avatarSendMessageImageView", @"sendMessageGuideView" ],
        @[ @"enterStoreView", @"avatarEnterStoreImageView", @"enterStoreGuideView" ],
        @[ @"linkIconContainerView", @"userAvatarLinkIcon" ],
    ];
}

static BOOL DYYYApplyAvatarAuxiliaryActionSettingsForOwner(id owner) {
    BOOL hidePlus = DYYYGetBool(@"DYYYHideLOTAnimationView");
    BOOL removePlus = DYYYGetBool(@"DYYYHideFollowPromptView");
    if (!hidePlus && !removePlus) {
        return NO;
    }

    BOOL handled = NO;
    for (NSArray<NSString *> *selectorGroup in DYYYAvatarAuxiliaryActionSelectorGroups()) {
        UIView *containerView = DYYYAvatarViewForSelector(owner, NSSelectorFromString(selectorGroup.firstObject));
        NSMutableArray<UIView *> *visualViews = [NSMutableArray array];
        for (NSUInteger index = 1; index < selectorGroup.count; index++) {
            UIView *visualView = DYYYAvatarViewForSelector(owner, NSSelectorFromString(selectorGroup[index]));
            if (visualView) {
                [visualViews addObject:visualView];
            }
        }

        if (removePlus) {
            UIView *fallbackVisual = visualViews.firstObject;
            UIView *removalTarget = containerView ?: DYYYAvatarFollowRemovalTargetForView(fallbackVisual, nil);
            DYYYRemoveAvatarView(removalTarget);
            for (UIView *visualView in visualViews) {
                DYYYRemoveAvatarView(visualView);
            }
            handled = (removalTarget || visualViews.count > 0) || handled;
            continue;
        }

        for (UIView *visualView in visualViews) {
            visualView.hidden = YES;
            handled = YES;
        }
        if (containerView) {
            DYYYClearAvatarActionViewChrome(containerView);
            BOOL foundVisual = DYYYHideAvatarAuxiliaryActionVisualsInView(containerView);
            if (!foundVisual && visualViews.count == 0) {
                DYYYHideAvatarFollowLayerContents(containerView);
            }
            handled = YES;
        }
    }
    return handled;
}

static BOOL DYYYApplyAvatarFollowSettingsInView(UIView *view, UIView *rootView) {
    if (!view) {
        return NO;
    }

    BOOL hidePlus = DYYYGetBool(@"DYYYHideLOTAnimationView");
    BOOL removePlus = DYYYGetBool(@"DYYYHideFollowPromptView");
    if (!hidePlus && !removePlus) {
        return NO;
    }

    // 记录已识别的头像操作树，便于异步追加子视图时立即再识别。
    objc_setAssociatedObject(view, &kDYYYAvatarFollowScopeViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSString *className = NSStringFromClass(view.class);
    BOOL isAvatarView = [className isEqualToString:@"AWEPlayInteractionUserAvatarView"];
    BOOL isStaticFollowView = [className isEqualToString:@"AWEPlayInteractionStaticFollowAnimationView"];
    BOOL isLegacyFollowAnimation = [className isEqualToString:@"LOTAnimationView"] && DYYYIsLegacyAvatarFollowAnimationView(view);
    BOOL isLegacyPromptContainer = [className isEqualToString:@"AWEPlayInteractionFollowPromptView"];
    BOOL handled = NO;

    if (isAvatarView) {
        handled = DYYYApplyAvatarAuxiliaryActionSettingsForOwner(view) || handled;
    }

    if (isStaticFollowView || isLegacyFollowAnimation) {
        if (removePlus) {
            DYYYRemoveAvatarView(DYYYAvatarFollowRemovalTargetForView(view, rootView));
        } else {
            DYYYHideAvatarFollowIconInView(view);
        }
        handled = YES;
    } else if (removePlus && isLegacyPromptContainer) {
        view.hidden = YES;
        view.userInteractionEnabled = NO;
        handled = YES;
    }

    for (UIView *subview in [view.subviews copy]) {
        handled = DYYYApplyAvatarFollowSettingsInView(subview, rootView) || handled;
    }
    return handled;
}

static void DYYYApplyAvatarFollowSettingsForContext(id context) {
    UIView *elementView = DYYYAvatarViewForSelector(context, NSSelectorFromString(@"elementView"));
    if (elementView) {
        DYYYApplyAvatarFollowSettingsInView(elementView, elementView);
    }
}

static void DYYYApplyAvatarFollowPromptSettings(id owner) {
    BOOL hidePlus = DYYYGetBool(@"DYYYHideLOTAnimationView");
    BOOL removePlus = DYYYGetBool(@"DYYYHideFollowPromptView");
    if (!hidePlus && !removePlus) {
        return;
    }

    for (NSString *selectorName in @[ @"followAnimationView", @"unfollowAnimationView", @"staticFollowAnimationView" ]) {
        UIView *animationView = DYYYAvatarViewForSelector(owner, NSSelectorFromString(selectorName));
        if (!animationView) {
            continue;
        }
        if (removePlus) {
            DYYYRemoveAvatarView(DYYYAvatarFollowRemovalTargetForView(animationView, nil));
        } else {
            DYYYHideAvatarFollowIconInView(animationView);
        }
    }

    UIView *followAddView = DYYYAvatarViewForSelector(owner, NSSelectorFromString(@"followAddView"));
    if (removePlus) {
        DYYYRemoveAvatarView(followAddView);
    } else {
        BOOL foundIcon = DYYYHideAvatarFollowIconInView(followAddView);
        if (hidePlus && followAddView) {
            DYYYClearAvatarActionViewChrome(followAddView);
            if (!foundIcon) {
                DYYYHideAvatarFollowLayerContents(followAddView);
            }
        }
    }

    UIView *followPromptView = DYYYAvatarViewForSelector(owner, NSSelectorFromString(@"followPromptView"));
    if (removePlus) {
        DYYYRemoveAvatarView(followPromptView);
    } else {
        DYYYApplyAvatarFollowSettingsInView(followPromptView, followPromptView);
    }

    DYYYApplyAvatarAuxiliaryActionSettingsForOwner(owner);

    if ([owner isKindOfClass:[UIView class]]) {
        DYYYApplyAvatarFollowSettingsInView((UIView *)owner, (UIView *)owner);
    } else if ([owner isKindOfClass:[UIViewController class]]) {
        DYYYApplyAvatarFollowSettingsInView(((UIViewController *)owner).view, ((UIViewController *)owner).view);
    }
    UIView *userAvatarView = DYYYAvatarViewForSelector(owner, NSSelectorFromString(@"userAvatarView"));
    if (userAvatarView) {
        DYYYApplyAvatarFollowSettingsInView(userAvatarView, userAvatarView);
    }
    DYYYApplyAvatarFollowSettingsForContext(DYYYAvatarObjectForSelector(owner, NSSelectorFromString(@"userAvatarContext")));
}

static void DYYYApplyAvatarFollowPromptSettingsWithRetry(id owner) {
    DYYYApplyAvatarFollowPromptSettings(owner);
    if (!owner || !DYYYAvatarFollowOptionsEnabled() || objc_getAssociatedObject(owner, &kDYYYAvatarFollowDeferredApplyKey)) {
        return;
    }

    objc_setAssociatedObject(owner, &kDYYYAvatarFollowDeferredApplyKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id target = owner;
    dispatch_async(dispatch_get_main_queue(), ^{
        DYYYApplyAvatarFollowPromptSettings(target);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            DYYYApplyAvatarFollowPromptSettings(target);
            objc_setAssociatedObject(target, &kDYYYAvatarFollowDeferredApplyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        });
    });
}

// 隐藏头像加号和透明
%hook LOTAnimationView
- (void)layoutSubviews {
    %orig;
    // 旧版加号动画可能被额外容器包裹，沿父视图向上识别关注提示视图。
    if (DYYYIsLegacyAvatarFollowAnimationView(self)) {
        // 检查是否需要隐藏加号
        if (DYYYAvatarFollowOptionsEnabled()) {
            if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
                DYYYRemoveAvatarView(DYYYAvatarFollowRemovalTargetForView(self, nil));
            } else {
                DYYYHideAvatarFollowLayerContents(self);
            }
            DYYYApplyAvatarFollowPromptSettingsWithRetry(self.superview ?: self);
            return;
        }
        // 应用透明度设置
        NSString *transparencyValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYAvatarViewTransparency"];
        if (transparencyValue && transparencyValue.length > 0) {
            CGFloat alphaValue = [transparencyValue floatValue];
            self.alpha = alphaValue;
        }
    }
}
%end

%hook AWEPlayInteractionStaticFollowAnimationView
- (void)layoutSubviews {
    %orig;
    if (DYYYAvatarFollowOptionsEnabled()) {
        DYYYApplyAvatarFollowSettingsInView((UIView *)self, nil);
        DYYYApplyAvatarFollowPromptSettingsWithRetry(self.superview ?: self);
    }
}
%end

// 首页头像隐藏和透明
%hook AWEAdAvatarView
- (void)layoutSubviews {
    %orig;

    // 检查是否需要隐藏头像
    if (DYYYGetBool(@"DYYYHideAvatarButton")) {
        self.hidden = YES;
        return;
    }

    // 应用透明度设置
    NSString *transparencyValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYAvatarViewTransparency"];
    if (transparencyValue && transparencyValue.length > 0) {
        CGFloat alphaValue = [transparencyValue floatValue];
        if (alphaValue >= 0.0 && alphaValue <= 1.0) {
            self.alpha = alphaValue;
        }
    }
}
%end

// 移除同城吃喝玩乐提示框
%hook AWENearbySkyLightCapsuleView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideNearbyCapsuleView")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}
%end


// 隐藏右下音乐和取消静音按钮
%hook AFDCancelMuteAwemeView
- (void)layoutSubviews {
    %orig;

    UIView *superview = self.superview;

    if ([superview isKindOfClass:NSClassFromString(@"AWEBaseElementView")]) {
        if (DYYYGetBool(@"DYYYHideCancelMute")) {
            self.hidden = YES;
            return;
        }
    }
}
%end

// 隐藏弹幕按钮
%hook AWEPlayDanmakuInputContainView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideDanmuButton")) {
        self.hidden = YES;
        return;
    }
}

%end

// 隐藏评论区免费去看短剧
%hook AWEShowPlayletCommentHeaderView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideCommentViews")) {
        self.hidden = YES;
        return;
    }
}

%end

// 隐藏评论区定位
%hook AWEPOIEntryAnchorView

- (void)p_addViews {
    if (DYYYGetBool(@"DYYYHideCommentViews")) {
        return;
    }
    %orig;
}

%end

// 隐藏评论音乐
%hook AWECommentGuideLunaAnchorView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideCommentViews")) {
        [self setHidden:YES];
    }

    if (DYYYGetBool(@"DYYYMusicCopyText")) {
        UILabel *label = nil;
        if ([self respondsToSelector:@selector(preTitleLabel)]) {
            label = [self valueForKey:@"preTitleLabel"];
        }
        if (label && [label isKindOfClass:[UILabel class]]) {
            label.text = @"";
        }
    }
}

- (void)p_didClickSong {
    if (DYYYGetBool(@"DYYYMusicCopyText")) {
        // 通过 KVC 拿到内部的 songButton
        UIButton *btn = nil;
        if ([self respondsToSelector:@selector(songButton)]) {
            btn = (UIButton *)[self valueForKey:@"songButton"];
        }

        // 获取歌曲名并复制到剪贴板
        if (btn && [btn isKindOfClass:[UIButton class]]) {
            NSString *song = btn.currentTitle;
            if (song.length) {
                [UIPasteboard generalPasteboard].string = song;
                [DYYYToast showSuccessToastWithMessage:@"歌曲名已复制"];
            }
        }
    } else {
        %orig;
    }
}

%end

// Swift 类组
%group CommentHeaderGeneralGroup
%hook AWECommentPanelHeaderSwiftImpl_CommentHeaderGeneralView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideCommentViews")) {
        [self setHidden:YES];
    }
}
%end
%end
%group CommentHeaderGoodsGroup
%hook AWECommentPanelHeaderSwiftImpl_CommentHeaderGoodsView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideCommentViews")) {
        [self setHidden:YES];
    }
}
%end
%end
%group CommentHeaderTemplateGroup
%hook AWECommentPanelHeaderSwiftImpl_CommentHeaderTemplateAnchorView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideCommentViews")) {
        [self setHidden:YES];
    }
}
%end
%end
%group CommentBottomTipsVCGroup
%hook AWECommentPanelListSwiftImpl_CommentBottomTipsContainerViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    if (DYYYGetBool(@"DYYYHideCommentTips")) {
        ((UIViewController *)self).view.hidden = YES;
    }
}
%end
%end

// 去除隐藏大家都在搜后的留白
%hook AWESearchAnchorListModel

- (BOOL)hideWords {
    return DYYYGetBool(@"DYYYHideCommentViews");
}

%end

// 隐藏观看历史搜索
%hook AWEDiscoverFeedEntranceView
- (id)init {
    if (DYYYGetBool(@"DYYYHideInteractionSearch")) {
        return nil;
    }
    return %orig;
}
%end

// 隐藏校园提示
%hook AWETemplateTagsCommonView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideTemplateTags")) {
        UIView *parentView = self.superview;
        if (parentView) {
            parentView.hidden = YES;
        } else {
            self.hidden = YES;
        }
    }
}

%end



// 隐藏消息页顶栏头像气泡
%hook AFDSkylightCellBubble
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideAvatarBubble")) {
        [self removeFromSuperview];
    }
    %orig;
}
%end

// 隐藏消息页开启通知提示
%hook AWEIMMessageTabOptPushBannerView

- (instancetype)initWithFrame:(CGRect)frame {
    if (DYYYGetBool(@"DYYYHidePushBanner")) {
        return %orig(CGRectMake(frame.origin.x, frame.origin.y, 0, 0));
    }
    return %orig;
}

%end

// 隐藏消息页顶栏红包
%hook AWEIMMessageTabSideBarView
- (void)layoutSubviews {
    %orig;

    if (!DYYYGetBool(@"DYYYHideMessageTabRedPacket")) {
        return;
    }

    UIView *parentView = self.superview;
    if (!parentView) {
        return;
    }

    NSArray<UIView *> *siblings = [parentView.subviews copy];
    if (siblings.count <= 1) {
        return;
    }

    for (UIView *subview in siblings) {
        if (subview != self) {
            [subview removeFromSuperview];
        }
    }
}
%end

// 隐藏我的添加朋友
%hook AWEProfileNavigationButton
- (void)setupUI {

    if (DYYYGetBool(@"DYYYHideButton")) {
        return;
    }
    %orig;
}
%end

// 隐藏朋友"关注/不关注"按钮
%hook AWEFeedUnfollowFamiliarFollowAndDislikeView
- (void)showUnfollowFamiliarView {
    if (DYYYGetBool(@"DYYYHideFamiliar")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 隐藏朋友日常按钮
%hook AWEFamiliarNavView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideFamiliar")) {
        self.hidden = YES;
    }
    %orig;
}
%end

// 隐藏分享给朋友提示
%hook AWEPlayInteractionStrongifyShareContentView

- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideShareContentView")) {
        UIView *parentView = self.superview;
        if (parentView) {
            parentView.hidden = YES;
        } else {
            self.hidden = YES;
        }
    }
}

%end


%hook AWELeftSideBarEntranceView

- (void)setRedDot:(id)redDot {
    %orig(nil);
}

- (void)setNumericalRedDot:(id)numericalRedDot {
    %orig(nil);
}

- (void)layoutSubviews {
    %orig;

    // 隐藏左侧边栏的 badge
    for (UIView *subview in self.subviews) {
        if ([subview isKindOfClass:%c(DUXBadge)]) {
            subview.hidden = YES;
            break;
        }
    }

    UIResponder *responder = self;
    UIViewController *parentVC = nil;
    while ((responder = [responder nextResponder])) {
        if ([responder isKindOfClass:%c(AWEFeedContainerViewController)]) {
            parentVC = (UIViewController *)responder;
            break;
        }
    }

    if (!(parentVC && [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLeftSideBar"])) {
        return;
    }

    static char kDYLeftSideViewCacheKey;
    NSArray *cachedViews = objc_getAssociatedObject(self, &kDYLeftSideViewCacheKey);
    if (!cachedViews) {
        NSMutableArray *views = [NSMutableArray array];
        for (UIView *subview in self.subviews) {
            if ([subview isKindOfClass:%c(DUXBaseImageView)]) {
                [views addObject:subview];
            }
        }
        cachedViews = [views copy];
        objc_setAssociatedObject(self, &kDYLeftSideViewCacheKey, cachedViews, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIView *v in cachedViews) {
        v.hidden = YES;
    }
}

%end

%hook AWEFeedVideoButton

- (void)layoutSubviews {
    %orig;

    NSString *accessibilityLabel = self.accessibilityLabel;

    BOOL hideBtn = NO;
    BOOL hideLabel = NO;

    if ([accessibilityLabel isEqualToString:@"点赞"]) {
        hideBtn = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLikeButton"];
        hideLabel = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLikeLabel"];
    } else if ([accessibilityLabel isEqualToString:@"评论"]) {
        hideBtn = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideCommentButton"];
        hideLabel = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideCommentLabel"];
    } else if ([accessibilityLabel isEqualToString:@"分享"]) {
        hideBtn = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideShareButton"];
        hideLabel = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideShareLabel"];
    } else if ([accessibilityLabel isEqualToString:@"收藏"]) {
        hideBtn = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideCollectButton"];
        hideLabel = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideCollectLabel"];
    }

    if (!hideBtn && !hideLabel) {
        return; // 设置未启用，无需额外处理
    }

    if (hideBtn) {
        [self removeFromSuperview];
        return;
    }

    static char kDYLabelCacheKey;
    NSArray *cachedLabels = objc_getAssociatedObject(self, &kDYLabelCacheKey);
    if (!cachedLabels) {
        NSMutableArray *labels = [NSMutableArray array];
        for (UIView *subview in self.subviews) {
            if ([subview isKindOfClass:[UILabel class]]) {
                [labels addObject:subview];
            }
        }
        cachedLabels = [labels copy];
        objc_setAssociatedObject(self, &kDYLabelCacheKey, cachedLabels, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UILabel *label in cachedLabels) {
        label.hidden = hideLabel;
    }
}

%end

%hook UIButton

- (void)layoutSubviews {
    %orig;

    NSString *accessibilityLabel = self.accessibilityLabel;

    if ([accessibilityLabel isEqualToString:@"拍照搜同款"] || [accessibilityLabel isEqualToString:@"扫一扫"]) {
        if (DYYYGetBool(@"DYYYHideScancode")) {
            [self removeFromSuperview];
        }
    }

    if ([accessibilityLabel isEqualToString:@"返回"]) {
        if (DYYYGetBool(@"DYYYHideBack")) {
            UIView *parent = self.superview;
            // 父视图是AWEBaseElementView(排除用户主页返回按钮) 按钮类不是AWENoxusHighlightButton(排除横屏返回按钮)
            if ([parent isKindOfClass:%c(AWEBaseElementView)] && ![self isKindOfClass:%c(AWENoxusHighlightButton)]) {
                [self removeFromSuperview];
            }
            return;
        }
    }
}

%end

%hook AWEIMFeedVideoQuickReplayInputViewController

- (void)viewDidLayoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideReply")) {
        [self.view removeFromSuperview];
        return;
    }
}

%end

%hook AWEHPSearchBubbleEntranceView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideSearchBubble")) {
        [self removeFromSuperview];
        return;
    }
}

%end

%hook AWEFeedLiveTabTopSelectionView
- (void)setHideTimer:(id)timer {
    if (DYYYGetBool(@"DYYYDisableAutoHideLive")) {
        timer = nil;
    }
    %orig(timer);
}
%end

%hook AWEMusicCoverButton

- (void)layoutSubviews {
    %orig;
    NSString *accessibilityLabel = self.accessibilityLabel;
    if ([accessibilityLabel isEqualToString:@"音乐详情"]) {
        if (DYYYGetBool(@"DYYYHideMusicButton")) {
            UIView *parent = self.superview;
            if (parent) {
                [parent removeFromSuperview];
            }
            return;
        }
    }
}

%end

%hook AWEPlayInteractionListenFeedView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideMusicButton")) {
        [self removeFromSuperview];
        return;
    }
}
%end

%hook AWEPlayInteractionFollowPromptView

- (void)layoutSubviews {
    %orig;

    if (DYYYAvatarFollowOptionsEnabled()) {
        DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
        if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
            return;
        }
    }
}

- (void)didMoveToWindow {
    %orig;

    if (DYYYAvatarFollowOptionsEnabled()) {
        DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
    }
}

- (void)didMoveToSuperview {
    %orig;

    if (DYYYAvatarFollowOptionsEnabled()) {
        DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
        return;
    }
}

%end

%hook AWEPlayInteractionElementMaskView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideGradient")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook AWEGradientView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideGradient")) {
        UIView *parent = self.superview;
        if ([parent.accessibilityLabel isEqualToString:@"暂停，按钮"] || [parent.accessibilityLabel isEqualToString:@"播放，按钮"] || [parent.accessibilityLabel isEqualToString:@"“切换视角，按钮"] ||
            [parent isKindOfClass:%c(AWEStoryProgressContainerView)]) {
            self.hidden = YES;
        }
        return;
    }
    %orig;
}
%end

%hook AWEHotSpotBlurView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideGradient")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook AWEHotSearchInnerBottomView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideHotSearch")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}
%end

// 隐藏双指缩放虾线
%hook AWELoadingAndVolumeView

- (void)layoutSubviews {
    %orig;
    self.hidden = YES;
    return;
}

%end

// 隐藏状态栏
%hook AWEFeedRootViewController
- (BOOL)prefersStatusBarHidden {
    if (DYYYGetBool(@"DYYYHideStatusbar")) {
        return YES;
    }
    if (DYYYGetBool(@"DYYYHideStatusBarOnClear") && hideButton && hideButton.isElementsHidden) {
        return YES;
    }
    if (class_getInstanceMethod([self class], @selector(prefersStatusBarHidden)) != class_getInstanceMethod([%c(AWEFeedRootViewController) class], @selector(prefersStatusBarHidden))) {
        return %orig;
    }
    return NO;
}
%end

static const void *kDYYYLiveDurationViewKey = &kDYYYLiveDurationViewKey;
static const void *kDYYYLiveDurationTimerKey = &kDYYYLiveDurationTimerKey;
static const void *kDYYYLiveDurationRoomKey = &kDYYYLiveDurationRoomKey;
static NSString *const kDYYYLiveDurationCenterXPercentKey = @"DYYYLiveDurationCenterXPercent";
static NSString *const kDYYYLiveDurationCenterYPercentKey = @"DYYYLiveDurationCenterYPercent";
static NSString *const kDYYYLiveDurationPositionLockedKey = @"DYYYLiveDurationPositionLocked";

static UIEdgeInsets DYYYLiveDurationSafeInsets(UIView *root) {
    return [root respondsToSelector:@selector(safeAreaInsets)] ? root.safeAreaInsets : UIEdgeInsetsZero;
}

static CGPoint DYYYLiveDurationClampedCenter(CGPoint center, CGSize viewSize, UIView *root) {
    if (!root) {
        return center;
    }

    UIEdgeInsets safeInsets = DYYYLiveDurationSafeInsets(root);
    CGFloat halfWidth = viewSize.width / 2.0;
    CGFloat halfHeight = viewSize.height / 2.0;
    CGFloat minX = safeInsets.left + halfWidth + 4.0;
    CGFloat maxX = fmax(minX, CGRectGetWidth(root.bounds) - safeInsets.right - halfWidth - 4.0);
    CGFloat minY = safeInsets.top + halfHeight + 4.0;
    CGFloat maxY = fmax(minY, CGRectGetHeight(root.bounds) - safeInsets.bottom - halfHeight - 4.0);
    return CGPointMake(fmin(fmax(center.x, minX), maxX), fmin(fmax(center.y, minY), maxY));
}

@interface DYYYLiveDurationWeakViewBox : NSObject
@property(nonatomic, weak) UIView *view;
@end

@implementation DYYYLiveDurationWeakViewBox
@end

@interface DYYYLiveDurationView : UIView
@property(nonatomic, strong) UILabel *durationLabel;
@property(nonatomic, assign, getter=isDragging) BOOL dragging;
@property(nonatomic, assign, getter=isMovementLocked) BOOL movementLocked;
- (CGRect)frameByApplyingSavedPositionToFrame:(CGRect)frame inRoot:(UIView *)root;
@end

@implementation DYYYLiveDurationView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = YES;
        self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.42];
        self.layer.cornerRadius = 7.0;
        self.layer.masksToBounds = YES;
        self.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12].CGColor;
        self.layer.borderWidth = 0.5;
        self.accessibilityIdentifier = @"dyyy_live_duration_view";

        _durationLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _durationLabel.textColor = [UIColor whiteColor];
        _durationLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
        _durationLabel.textAlignment = NSTextAlignmentCenter;
        _durationLabel.adjustsFontSizeToFitWidth = YES;
        _durationLabel.minimumScaleFactor = 0.75;
        _durationLabel.shadowColor = [[UIColor blackColor] colorWithAlphaComponent:0.75];
        _durationLabel.shadowOffset = CGSizeMake(0.0, 1.0);
        [self addSubview:_durationLabel];

        _movementLocked = [[NSUserDefaults standardUserDefaults] boolForKey:kDYYYLiveDurationPositionLockedKey];

        UILongPressGestureRecognizer *longPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        longPressGesture.minimumPressDuration = 0.5;
        [self addGestureRecognizer:longPressGesture];

        UIPanGestureRecognizer *panGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [panGesture requireGestureRecognizerToFail:longPressGesture];
        [self addGestureRecognizer:panGesture];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.durationLabel.frame = CGRectInset(self.bounds, 7.0, 2.0);
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    UIView *root = self.superview;
    if (self.isMovementLocked || !root) {
        return;
    }

    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.dragging = YES;
        self.alpha = 0.8;
    }

    if (gesture.state == UIGestureRecognizerStateBegan || gesture.state == UIGestureRecognizerStateChanged) {
        CGPoint translation = [gesture translationInView:root];
        CGPoint newCenter = CGPointMake(self.center.x + translation.x, self.center.y + translation.y);
        self.center = DYYYLiveDurationClampedCenter(newCenter, self.bounds.size, root);
        [gesture setTranslation:CGPointZero inView:root];
    }

    if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) {
        self.dragging = NO;
        self.alpha = 1.0;
        [self savePosition];
    }
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }

    self.movementLocked = !self.isMovementLocked;
    [[NSUserDefaults standardUserDefaults] setBool:self.isMovementLocked forKey:kDYYYLiveDurationPositionLockedKey];
    if (self.isMovementLocked) {
        [self savePosition];
    }

    [DYYYUtils showToast:self.isMovementLocked ? @"开播时长位置已锁定" : @"开播时长位置已解锁"];
    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [generator prepare];
        [generator impactOccurred];
    }
}

- (void)savePosition {
    UIView *root = self.superview;
    if (!root) {
        return;
    }

    CGFloat rootWidth = CGRectGetWidth(root.bounds);
    CGFloat rootHeight = CGRectGetHeight(root.bounds);
    if (rootWidth <= 0.0 || rootHeight <= 0.0) {
        return;
    }

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:self.center.x / rootWidth forKey:kDYYYLiveDurationCenterXPercentKey];
    [defaults setDouble:self.center.y / rootHeight forKey:kDYYYLiveDurationCenterYPercentKey];
}

- (CGRect)frameByApplyingSavedPositionToFrame:(CGRect)frame inRoot:(UIView *)root {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults objectForKey:kDYYYLiveDurationCenterXPercentKey] || ![defaults objectForKey:kDYYYLiveDurationCenterYPercentKey]) {
        return frame;
    }

    CGFloat rootWidth = CGRectGetWidth(root.bounds);
    CGFloat rootHeight = CGRectGetHeight(root.bounds);
    if (rootWidth <= 0.0 || rootHeight <= 0.0) {
        return frame;
    }

    CGFloat centerXPercent = fmin(fmax([defaults doubleForKey:kDYYYLiveDurationCenterXPercentKey], 0.0), 1.0);
    CGFloat centerYPercent = fmin(fmax([defaults doubleForKey:kDYYYLiveDurationCenterYPercentKey], 0.0), 1.0);
    CGPoint center = CGPointMake(centerXPercent * rootWidth, centerYPercent * rootHeight);
    center = DYYYLiveDurationClampedCenter(center, frame.size, root);
    return CGRectIntegral(CGRectMake(center.x - frame.size.width / 2.0, center.y - frame.size.height / 2.0, frame.size.width, frame.size.height));
}

@end

static id DYYYLiveDurationSafeValue(id obj, NSString *key) {
    if (!obj || key.length == 0) {
        return nil;
    }

    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static long long DYYYLiveDurationLongValue(id obj, NSString *key) {
    id value = DYYYLiveDurationSafeValue(obj, key);
    return [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
}

static BOOL DYYYLiveDurationBoolValue(id obj, NSString *key) {
    id value = DYYYLiveDurationSafeValue(obj, key);
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}

static NSTimeInterval DYYYLiveDurationNowSeconds(void) {
    return [[NSDate date] timeIntervalSince1970];
}

static NSTimeInterval DYYYLiveDurationNormalizeTimestamp(long long timestamp) {
    if (timestamp <= 0) {
        return 0.0;
    }
    return timestamp > 20000000000LL ? ((NSTimeInterval)timestamp / 1000.0) : (NSTimeInterval)timestamp;
}

static long long DYYYLiveDurationFirstPositiveValue(id obj, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        long long value = DYYYLiveDurationLongValue(obj, key);
        if (value > 0) {
            return value;
        }
    }
    return 0;
}

static BOOL DYYYLiveDurationLooksLikeRoomObject(id obj) {
    if (!obj) {
        return NO;
    }

    NSString *className = NSStringFromClass([obj class]);
    NSArray<NSString *> *excludedParts = @[ @"Cell", @"Item", @"Aisle", @"Context", @"Config", @"Controller", @"View", @"Factory" ];
    for (NSString *part in excludedParts) {
        if ([className rangeOfString:part options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return NO;
        }
    }

    if ([className rangeOfString:@"LiveRoom" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [className rangeOfString:@"RoomModel" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [className rangeOfString:@"WebcastRoom" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        return YES;
    }

    return DYYYLiveDurationSafeValue(obj, @"roomID") || DYYYLiveDurationSafeValue(obj, @"idStr");
}

static NSTimeInterval DYYYLiveDurationElapsedSeconds(id roomModel) {
    if (!DYYYLiveDurationLooksLikeRoomObject(roomModel)) {
        return -1.0;
    }

    id rawRoom = DYYYLiveDurationSafeValue(roomModel, @"rawRoom") ?: roomModel;
    NSArray<NSString *> *startKeys = @[ @"startTime", @"createTime", @"liveStartTime", @"start_time", @"create_time" ];
    long long startTime = DYYYLiveDurationFirstPositiveValue(rawRoom, startKeys);
    if (startTime <= 0) {
        startTime = DYYYLiveDurationFirstPositiveValue(roomModel, startKeys);
    }

    NSTimeInterval timestamp = DYYYLiveDurationNormalizeTimestamp(startTime);
    NSTimeInterval now = DYYYLiveDurationNowSeconds();
    if (timestamp > 1000000000.0 && timestamp <= now + 3600.0) {
        return fmax(0.0, now - timestamp);
    }

    NSArray<NSString *> *durationKeys = @[ @"liveDuration", @"liveTime", @"duration", @"totalDuration" ];
    long long duration = DYYYLiveDurationFirstPositiveValue(rawRoom, durationKeys);
    if (duration <= 0) {
        duration = DYYYLiveDurationFirstPositiveValue(roomModel, durationKeys);
    }
    if (duration > 0 && duration < 365LL * 24LL * 3600LL) {
        return (NSTimeInterval)duration;
    }

    return -1.0;
}

static BOOL DYYYLiveDurationHasValidLiveTime(id obj) {
    return DYYYLiveDurationElapsedSeconds(obj) >= 0.0;
}

static id DYYYLiveDurationRoomFromCarrierDepth(id obj, NSUInteger depth);

static id DYYYLiveDurationRoomFromKnownKeys(id obj, NSUInteger depth) {
    if (!obj || depth > 3) {
        return nil;
    }

    NSArray<NSString *> *keys = @[
        @"rawHTSLiveRoomModel", @"rawDataRoomModel", @"roomModel", @"rawRoom", @"liveRoom", @"room", @"currentRoom",
        @"containerContext", @"roomDI", @"roomConfig", @"roomAisle"
    ];
    for (NSString *key in keys) {
        id value = DYYYLiveDurationSafeValue(obj, key);
        if (DYYYLiveDurationHasValidLiveTime(value)) {
            return value;
        }

        id nestedRawRoom = DYYYLiveDurationSafeValue(value, @"rawRoom");
        if (DYYYLiveDurationHasValidLiveTime(nestedRawRoom)) {
            return value;
        }

        id nestedRoom = DYYYLiveDurationRoomFromCarrierDepth(value, depth + 1);
        if (nestedRoom) {
            return nestedRoom;
        }
    }
    return nil;
}

static id DYYYLiveDurationRoomFromCarrierDepth(id obj, NSUInteger depth) {
    if (!obj || depth > 3) {
        return nil;
    }

    if (DYYYLiveDurationHasValidLiveTime(obj)) {
        return obj;
    }

    id room = DYYYLiveDurationRoomFromKnownKeys(obj, depth + 1);
    if (room) {
        return room;
    }

    if ([obj respondsToSelector:@selector(liveRoomModel)]) {
        @try {
            id value = ((id (*)(id, SEL))objc_msgSend)(obj, @selector(liveRoomModel));
            if (DYYYLiveDurationHasValidLiveTime(value)) {
                return value;
            }
        } @catch (__unused NSException *exception) {
        }
    }

    NSArray<NSString *> *carrierKeys = @[ @"itemModel", @"awemeModel", @"aweme", @"model", @"item" ];
    for (NSString *key in carrierKeys) {
        id carrier = DYYYLiveDurationSafeValue(obj, key);
        room = DYYYLiveDurationRoomFromCarrierDepth(carrier, depth + 1);
        if (room) {
            return room;
        }
    }

    return nil;
}

static id DYYYLiveDurationRoomFromCarrier(id obj) {
    return DYYYLiveDurationRoomFromCarrierDepth(obj, 0);
}

static NSString *DYYYLiveDurationFormatElapsed(NSTimeInterval seconds) {
    long long totalSeconds = (long long)fmax(0.0, floor(seconds));
    long long days = totalSeconds / 86400;
    long long hours = (totalSeconds % 86400) / 3600;
    long long minutes = (totalSeconds % 3600) / 60;
    long long secs = totalSeconds % 60;

    if (days > 0) {
        return [NSString stringWithFormat:@"已开播 %lld天%02lld:%02lld:%02lld", days, hours, minutes, secs];
    }
    return [NSString stringWithFormat:@"已开播 %02lld:%02lld:%02lld", hours, minutes, secs];
}

static DYYYLiveDurationView *DYYYLiveDurationEnsureView(UIView *root) {
    DYYYLiveDurationView *durationView = objc_getAssociatedObject(root, kDYYYLiveDurationViewKey);
    if (durationView && durationView.superview == root) {
        return durationView;
    }

    durationView = [[DYYYLiveDurationView alloc] initWithFrame:CGRectZero];
    objc_setAssociatedObject(root, kDYYYLiveDurationViewKey, durationView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [root addSubview:durationView];
    return durationView;
}

static CGRect DYYYLiveDurationFrameForRoot(UIView *root, id roomModel, NSString *text) {
    UIEdgeInsets safeInsets = DYYYLiveDurationSafeInsets(root);

    CGFloat rootWidth = CGRectGetWidth(root.bounds);
    CGFloat rootHeight = CGRectGetHeight(root.bounds);
    BOOL isLandscape = rootWidth > rootHeight || DYYYLiveDurationBoolValue(roomModel, @"isLandscape");
    if (!isLandscape) {
        long long orientation = DYYYLiveDurationLongValue(roomModel, @"orientation");
        isLandscape = orientation == 2 || orientation == 90 || orientation == 270;
    }

    UIFont *font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    CGSize textSize = [text ?: @"已开播 00:00:00" sizeWithAttributes:@{NSFontAttributeName : font}];
    CGFloat width = fmin(ceil(fmax(textSize.width + 18.0, 118.0)), isLandscape ? 190.0 : 170.0);
    CGFloat height = 26.0;

    CGFloat minX = safeInsets.left + 4.0;
    CGFloat maxX = fmax(minX, rootWidth - safeInsets.right - width - 4.0);
    CGFloat minY = safeInsets.top + 4.0;
    CGFloat maxY = fmax(minY, rootHeight - safeInsets.bottom - height - 4.0);

    CGFloat x = fmin(fmax(safeInsets.left + 12.0, minX), maxX);
    CGFloat y = fmin(fmax(safeInsets.top + (isLandscape ? 12.0 : 86.0), minY), maxY);
    return CGRectIntegral(CGRectMake(x, y, width, height));
}

static void DYYYLiveDurationRemoveFromView(UIView *root) {
    if (!root) {
        return;
    }

    NSTimer *timer = objc_getAssociatedObject(root, kDYYYLiveDurationTimerKey);
    [timer invalidate];
    objc_setAssociatedObject(root, kDYYYLiveDurationTimerKey, nil, OBJC_ASSOCIATION_ASSIGN);

    UIView *durationView = objc_getAssociatedObject(root, kDYYYLiveDurationViewKey);
    [durationView removeFromSuperview];
    objc_setAssociatedObject(root, kDYYYLiveDurationViewKey, nil, OBJC_ASSOCIATION_ASSIGN);
    objc_setAssociatedObject(root, kDYYYLiveDurationRoomKey, nil, OBJC_ASSOCIATION_ASSIGN);
}

static void DYYYLiveDurationUpdateView(UIView *root) {
    if (!root) {
        return;
    }

    if (!DYYYGetBool(@"DYYYShowLiveDuration")) {
        DYYYLiveDurationRemoveFromView(root);
        return;
    }

    id roomModel = objc_getAssociatedObject(root, kDYYYLiveDurationRoomKey);
    NSTimeInterval elapsed = DYYYLiveDurationElapsedSeconds(roomModel);
    DYYYLiveDurationView *durationView = objc_getAssociatedObject(root, kDYYYLiveDurationViewKey);
    if (elapsed < 0.0) {
        durationView.hidden = YES;
        return;
    }

    NSString *text = DYYYLiveDurationFormatElapsed(elapsed);
    durationView = DYYYLiveDurationEnsureView(root);
    durationView.durationLabel.text = text;
    if (!durationView.isDragging) {
        CGRect defaultFrame = DYYYLiveDurationFrameForRoot(root, roomModel, text);
        durationView.frame = [durationView frameByApplyingSavedPositionToFrame:defaultFrame inRoot:root];
        durationView.alpha = 1.0;
    }
    durationView.hidden = NO;
    [root bringSubviewToFront:durationView];
}

@interface DYYYLiveDurationTicker : NSObject
+ (instancetype)sharedTicker;
- (void)tick:(NSTimer *)timer;
@end

@implementation DYYYLiveDurationTicker

+ (instancetype)sharedTicker {
    static DYYYLiveDurationTicker *ticker = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      ticker = [DYYYLiveDurationTicker new];
    });
    return ticker;
}

- (void)tick:(NSTimer *)timer {
    DYYYLiveDurationWeakViewBox *box = (DYYYLiveDurationWeakViewBox *)timer.userInfo;
    UIView *root = box.view;
    if (![root isKindOfClass:[UIView class]]) {
        [timer invalidate];
        return;
    }
    if (!root.window) {
        DYYYLiveDurationRemoveFromView(root);
        return;
    }
    DYYYLiveDurationUpdateView(root);
}

@end

static void DYYYLiveDurationEnsureTimer(UIView *root) {
    NSTimer *timer = objc_getAssociatedObject(root, kDYYYLiveDurationTimerKey);
    if (timer && timer.isValid) {
        return;
    }

    DYYYLiveDurationWeakViewBox *box = [DYYYLiveDurationWeakViewBox new];
    box.view = root;
    timer = [NSTimer timerWithTimeInterval:1.0 target:[DYYYLiveDurationTicker sharedTicker] selector:@selector(tick:) userInfo:box repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    objc_setAssociatedObject(root, kDYYYLiveDurationTimerKey, timer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DYYYLiveDurationInstallOnView(UIView *root, id carrier) {
    if (!root) {
        return;
    }

    void (^installBlock)(void) = ^{
      if (!DYYYGetBool(@"DYYYShowLiveDuration")) {
          DYYYLiveDurationRemoveFromView(root);
          return;
      }

      id room = DYYYLiveDurationRoomFromCarrier(carrier);
      if (!DYYYLiveDurationHasValidLiveTime(room)) {
          UIViewController *viewController = [DYYYUtils firstAvailableViewControllerFromView:root];
          room = DYYYLiveDurationRoomFromCarrier(viewController);
      }

      if (DYYYLiveDurationHasValidLiveTime(room)) {
          objc_setAssociatedObject(root, kDYYYLiveDurationRoomKey, room, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      }

      DYYYLiveDurationUpdateView(root);
      if (DYYYLiveDurationHasValidLiveTime(objc_getAssociatedObject(root, kDYYYLiveDurationRoomKey))) {
          DYYYLiveDurationEnsureTimer(root);
      }
    };

    if ([NSThread isMainThread]) {
        installBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), installBlock);
    }
}

static UIViewController *DYYYLiveDurationContainerAudienceVC(id container) {
    UIViewController *viewController = DYYYLiveDurationSafeValue(container, @"audienceVC");
    if (![viewController isKindOfClass:[UIViewController class]] && [container respondsToSelector:@selector(audienceViewController)]) {
        @try {
            viewController = ((id (*)(id, SEL))objc_msgSend)(container, @selector(audienceViewController));
        } @catch (__unused NSException *exception) {
            viewController = nil;
        }
    }
    return [viewController isKindOfClass:[UIViewController class]] ? viewController : nil;
}

static void DYYYLiveDurationInstallFromContainer(id container) {
    UIViewController *viewController = DYYYLiveDurationContainerAudienceVC(container);
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationInstallOnView(viewController.view, DYYYLiveDurationSafeValue(container, @"roomModel") ?: container);
    }
}

static void DYYYLiveDurationInstallFromAudienceWrapper(id wrapper) {
    UIViewController *viewController = DYYYLiveDurationSafeValue(wrapper, @"audienceViewController");
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationInstallOnView(viewController.view, DYYYLiveDurationSafeValue(wrapper, @"roomModel") ?: wrapper);
    }
}

static void DYYYLiveDurationInstallFromInnerFeedCell(id cell) {
    UIViewController *viewController = DYYYLiveDurationSafeValue(cell, @"audienceVC");
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationInstallOnView(viewController.view, cell);
    }
}

%hook AWELiveAudienceContainerController

- (id)initWithRoomModel:(id)roomModel {
    id result = %orig;
    __weak id weakResult = result;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromContainer(weakResult);
    });
    return result;
}

- (id)initWithRoomModel:(id)roomModel config:(id)config {
    id result = %orig;
    __weak id weakResult = result;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromContainer(weakResult);
    });
    return result;
}

- (id)initWithRoomModel:(id)roomModel context:(id)context {
    id result = %orig;
    __weak id weakResult = result;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromContainer(weakResult);
    });
    return result;
}

- (id)initWithRoomModel:(id)roomModel context:(id)context player:(id)player {
    id result = %orig;
    __weak id weakResult = result;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromContainer(weakResult);
    });
    return result;
}

- (void)setAudienceVC:(UIViewController *)audienceVC {
    %orig;
    DYYYLiveDurationInstallFromContainer(self);
}

- (void)setRoomModel:(id)roomModel {
    %orig;
    DYYYLiveDurationInstallFromContainer(self);
}

- (void)createAudienceViewController:(id)arg beginTime:(double)beginTime {
    %orig;
    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromContainer(weakSelf);
    });
}

- (id)audienceControllerWithRoom:(id)room beginTime:(double)beginTime {
    id result = %orig;
    __weak id weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromContainer(weakSelf);
    });
    return result;
}

- (void)updateWithRoomModel:(id)roomModel config:(id)config {
    %orig;
    DYYYLiveDurationInstallFromContainer(self);
}

- (void)updateWithRoomModel:(id)roomModel context:(id)context {
    %orig;
    DYYYLiveDurationInstallFromContainer(self);
}

- (void)updateWithRoomModel:(id)roomModel context:(id)context player:(id)player {
    %orig;
    DYYYLiveDurationInstallFromContainer(self);
}

- (void)clearAudience {
    UIViewController *viewController = DYYYLiveDurationContainerAudienceVC(self);
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationRemoveFromView(viewController.view);
    }
    %orig;
}

- (void)prepareForReuse {
    UIViewController *viewController = DYYYLiveDurationContainerAudienceVC(self);
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationRemoveFromView(viewController.view);
    }
    %orig;
}

- (void)dealloc {
    UIViewController *viewController = DYYYLiveDurationContainerAudienceVC(self);
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationRemoveFromView(viewController.view);
    }
    %orig;
}

%end

%hook AWELiveAudienceViewController

- (id)initWithRoomModel:(id)roomModel {
    id result = %orig;
    __weak id weakResult = result;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      DYYYLiveDurationInstallFromAudienceWrapper(weakResult);
    });
    return result;
}

- (void)setRoomModel:(id)roomModel {
    %orig;
    DYYYLiveDurationInstallFromAudienceWrapper(self);
}

- (void)setAudienceViewController:(UIViewController *)audienceViewController {
    %orig;
    DYYYLiveDurationInstallFromAudienceWrapper(self);
}

- (void)attachAudienceViewControllerDelegate:(id)delegate {
    %orig;
    DYYYLiveDurationInstallFromAudienceWrapper(self);
}

- (void)exitLiveRoomWithType:(unsigned long long)type {
    UIViewController *viewController = DYYYLiveDurationSafeValue(self, @"audienceViewController");
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationRemoveFromView(viewController.view);
    }
    %orig;
}

- (void)dealloc {
    UIViewController *viewController = DYYYLiveDurationSafeValue(self, @"audienceViewController");
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationRemoveFromView(viewController.view);
    }
    %orig;
}

%end

%hook IESLiveInnerFeedLiveRoomCell

- (void)setItemModel:(id)itemModel {
    %orig;
    DYYYLiveDurationInstallFromInnerFeedCell(self);
}

- (void)setRoomAisle:(id)roomAisle {
    %orig;
    DYYYLiveDurationInstallFromInnerFeedCell(self);
}

- (void)setAudienceVC:(UIViewController *)audienceVC {
    %orig;
    DYYYLiveDurationInstallFromInnerFeedCell(self);
}

- (void)updateWithItemModel:(id)itemModel {
    %orig;
    DYYYLiveDurationInstallFromInnerFeedCell(self);
}

- (void)prepareForReuse {
    UIViewController *viewController = DYYYLiveDurationSafeValue(self, @"audienceVC");
    if ([viewController isKindOfClass:[UIViewController class]]) {
        DYYYLiveDurationRemoveFromView(viewController.view);
    }
    %orig;
}

%end

// 直播状态栏
%hook IESLiveAudienceViewController
- (BOOL)prefersStatusBarHidden {
    if (DYYYGetBool(@"DYYYHideStatusbar")) {
        return YES;
    }
    if (DYYYGetBool(@"DYYYHideStatusBarOnClear") && hideButton && hideButton.isElementsHidden) {
        return YES;
    }
    if (class_getInstanceMethod([self class], @selector(prefersStatusBarHidden)) !=
        class_getInstanceMethod([%c(IESLiveAudienceViewController) class], @selector(prefersStatusBarHidden))) {
        return %orig;
    }
    return NO;
}

- (void)viewDidLoad {
    %orig;
    DYYYLiveDurationInstallOnView(self.view, self);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    DYYYLiveDurationInstallOnView(self.view, self);
}

- (void)viewDidLayoutSubviews {
    %orig;
    DYYYLiveDurationInstallOnView(self.view, self);
    DYYYLiveDurationUpdateView(self.view);
}

- (void)didEnterRoom:(id)room {
    %orig;
    DYYYLiveDurationInstallOnView(self.view, room ?: self);
}

- (void)didPreloadRoom:(id)room {
    %orig;
    DYYYLiveDurationInstallOnView(self.view, room ?: self);
}

- (void)didCloseRoom:(id)room closeType:(unsigned long long)type {
    DYYYLiveDurationRemoveFromView(self.view);
    %orig;
}

- (void)dealloc {
    if (self.isViewLoaded) {
        DYYYLiveDurationRemoveFromView(self.view);
    }
    %orig;
}
%end

// 主页状态栏
%hook AWEAwemeDetailTableViewController
- (BOOL)prefersStatusBarHidden {
    if (DYYYGetBool(@"DYYYHideStatusbar")) {
        return YES;
    }
    if (DYYYGetBool(@"DYYYHideStatusBarOnClear") && hideButton && hideButton.isElementsHidden) {
        return YES;
    }
    if (class_getInstanceMethod([self class], @selector(prefersStatusBarHidden)) !=
        class_getInstanceMethod([%c(AWEAwemeDetailTableViewController) class], @selector(prefersStatusBarHidden))) {
        return %orig;
    }
    return NO;
}
%end

// 热点状态栏
%hook AWEAwemeHotSpotTableViewController
- (BOOL)prefersStatusBarHidden {
    if (DYYYGetBool(@"DYYYHideStatusbar")) {
        return YES;
    }
    if (DYYYGetBool(@"DYYYHideStatusBarOnClear") && hideButton && hideButton.isElementsHidden) {
        return YES;
    }
    if (class_getInstanceMethod([self class], @selector(prefersStatusBarHidden)) !=
        class_getInstanceMethod([%c(AWEAwemeHotSpotTableViewController) class], @selector(prefersStatusBarHidden))) {
        return %orig;
    }
    return NO;
}
%end

// 图文状态栏
%hook AWEFullPageFeedNewContainerViewController
- (BOOL)prefersStatusBarHidden {
    if (DYYYGetBool(@"DYYYHideStatusbar")) {
        return YES;
    }
    if (DYYYGetBool(@"DYYYHideStatusBarOnClear") && hideButton && hideButton.isElementsHidden) {
        return YES;
    }
    if (class_getInstanceMethod([self class], @selector(prefersStatusBarHidden)) !=
        class_getInstanceMethod([%c(AWEFullPageFeedNewContainerViewController) class], @selector(prefersStatusBarHidden))) {
        return %orig;
    }
    return NO;
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    DYYYReapplySpeedToCurrentPlayer(@"fullscreen");
}
%end

// 纯净模式状态栏
%hook AFDPureModePageContainerViewController
- (BOOL)prefersStatusBarHidden {
    if (DYYYGetBool(@"DYYYHideStatusbar")) {
        return YES;
    }
    if (DYYYGetBool(@"DYYYHideStatusBarOnClear") && hideButton && hideButton.isElementsHidden) {
        return YES;
    }
    if (class_getInstanceMethod([self class], @selector(prefersStatusBarHidden)) !=
        class_getInstanceMethod([%c(AFDPureModePageContainerViewController) class], @selector(prefersStatusBarHidden))) {
        return %orig;
    }
    return NO;
}
%end


%hook AWEPlayInteractionSearchAnchorView

- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideInteractionSearch")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}

%end


// 隐藏暂停关键词
%hook AWEFeedPauseRelatedWordComponent

- (id)updateViewWithModel:(id)arg0 {
    if (DYYYGetBool(@"DYYYHidePauseVideoRelatedWord")) {
        return nil;
    }
    return %orig;
}

- (id)pauseContentWithModel:(id)arg0 {
    if (DYYYGetBool(@"DYYYHidePauseVideoRelatedWord")) {
        return nil;
    }
    return %orig;
}

- (id)recommendsWords {
    if (DYYYGetBool(@"DYYYHidePauseVideoRelatedWord")) {
        return nil;
    }
    return %orig;
}

- (void)showRelatedRecommendPanelControllerWithSelectedText:(id)arg0 {
    if (DYYYGetBool(@"DYYYHidePauseVideoRelatedWord")) {
        return;
    }
    %orig;
}

- (void)setupUI {
    %orig;
    if (DYYYGetBool(@"DYYYHidePauseVideoRelatedWord")) {
        if (self.relatedView) {
            self.relatedView.hidden = YES;
        }
    }
}

%end

// 隐藏视频顶部搜索框、隐藏搜索框背景、应用全局透明
%hook AWESearchEntranceView

- (void)layoutSubviews {

    if (DYYYGetBool(@"DYYYHideSearchEntrance")) {
        self.hidden = YES;
        return;
    }
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideSearchEntranceIndicator"]) {
        static char kDYSearchIndicatorKey;
        NSArray *indicatorViews = objc_getAssociatedObject(self, &kDYSearchIndicatorKey);
        if (!indicatorViews) {
            NSMutableArray *tmp = [NSMutableArray array];
            for (UIView *subviews in self.subviews) {
                if ([subviews isKindOfClass:%c(UIImageView)] && [NSStringFromClass([((UIImageView *)subviews).image class]) isEqualToString:@"_UIResizableImage"]) {
                    [tmp addObject:subviews];
                }
            }
            indicatorViews = [tmp copy];
            objc_setAssociatedObject(self, &kDYSearchIndicatorKey, indicatorViews, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        for (UIImageView *imgView in indicatorViews) {
            imgView.hidden = YES;
        }
    }

    %orig;
}

%end

// 隐藏视频滑条
%hook AWEStoryProgressSlideView

- (void)layoutSubviews {
    %orig;

    BOOL shouldHide = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideStoryProgressSlide"];
    if (!shouldHide)
        return;

    static char kDYStoryProgressCacheKey;
    UIView *targetView = objc_getAssociatedObject(self, &kDYStoryProgressCacheKey);
    if (!targetView) {
        for (UIView *obj in self.subviews) {
            if ([obj isKindOfClass:NSClassFromString(@"UISlider")] || obj.frame.size.height < 5) {
                targetView = obj.superview;
                break;
            }
        }
        if (targetView) {
            objc_setAssociatedObject(self, &kDYStoryProgressCacheKey, targetView, OBJC_ASSOCIATION_ASSIGN);
        }
    }

    if (targetView) {
        targetView.hidden = YES;
    }
}

%end

// 隐藏好友分享私信
%hook AFDNewFastReplyView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHidePrivateMessages")) {
        UIView *parentView = self.superview;
        if (parentView) {
            parentView.hidden = YES;
        } else {
            self.hidden = YES;
        }
    }
}

%end



// 隐藏直播发现
%hook AWEFeedLiveTabRevisitControlView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideLiveDiscovery")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook IESLiveDynamicRankListEntranceView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideLiveDetail")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook _TtC18IESLiveRevenueImpl34IESLiveDynamicRankListEntranceView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideLiveDetail")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook IESLiveMatrixEntranceView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideLiveDetail")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook IESLiveShortTouchActionView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideTouchView")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook IESLiveLotteryAnimationViewNew
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideTouchView")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook IESLiveConfigurableShortTouchEntranceView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideTouchView")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook IESLiveRedEnvelopeAniLynxView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideTouchView")) {
        self.hidden = YES;
        return;
    }
}
%end

// 隐藏直播点歌
%hook IESLiveKTVSongIndicatorView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideKTVSongIndicator")) {
        self.hidden = YES;
        return;
    }
}
%end

// 隐藏昵称右侧
%hook UILabel

static NSHashTable *processedParentViews = nil;

+ (void)load {
    %orig;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      processedParentViews = [NSHashTable weakObjectsHashTable];
    });
}

- (void)layoutSubviews {
    %orig;

    BOOL hideRightLabel = DYYYGetBool(@"DYYYHideRightLabel");
    if (!hideRightLabel)
        return;

    NSString *accessibilityLabel = self.accessibilityLabel;
    if (!accessibilityLabel || accessibilityLabel.length == 0)
        return;

    // 避免重复处理同一个父视图
    UIView *parentView = self.superview;
    if (!parentView)
        return;

    @synchronized(processedParentViews) {
        if ([processedParentViews containsObject:parentView]) {
            return;
        }
    }

    NSString *trimmedLabel = [accessibilityLabel stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    BOOL shouldRemove = NO;

    if ([trimmedLabel hasSuffix:@"人共创"] && trimmedLabel.length > 3) {
        NSString *prefix = [trimmedLabel substringToIndex:trimmedLabel.length - 3];
        NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
        shouldRemove = ([prefix rangeOfCharacterFromSet:nonDigits].location == NSNotFound);
    }

    if (!shouldRemove) {
        shouldRemove = [trimmedLabel isEqualToString:@"章节要点"] || [trimmedLabel isEqualToString:@"图集"] || [trimmedLabel isEqualToString:@"下一章"];
    }

    if (shouldRemove) {
        @synchronized(processedParentViews) {
            [processedParentViews addObject:parentView];
        }

        UIView *grandparentView = parentView.superview; // 爷爷视图

        if (grandparentView) {

            dispatch_async(dispatch_get_main_queue(), ^{
              if ([grandparentView isKindOfClass:[UIStackView class]]) {
                  UIStackView *stackView = (UIStackView *)grandparentView;
                  [stackView removeArrangedSubview:parentView];
              }

              [parentView removeFromSuperview];

              // 强制刷新爷爷视图布局
              [grandparentView setNeedsLayout];
              [grandparentView layoutIfNeeded];
            });
        }
    }
}

%end

// 隐藏顶栏关注下的提示线
%hook AWEFeedMultiTabSelectedContainerView

- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideTopBarLine")) {
        self.hidden = YES;
    }
}

%end

%hook AFDRecommendToFriendEntranceLabel
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideRecommendTips")) {
        if (self.accessibilityLabel) {
            [self removeFromSuperview];
        }
    }
}

%end

// 隐藏自己无公开作品的视图
%hook AWEProfileMixItemCollectionViewCell
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHidePostView")) {
        if ([self.accessibilityLabel isEqualToString:@"私密作品"]) {
            self.hidden = YES;
            return;
        }
    }
}
%end

%hook AWEProfilePostEmptyPublishGuideCollectionViewCell

- (void)didMoveToSuperview {
    %orig;
    if (DYYYGetBool(@"DYYYHidePostView")) {
        if ([(UIView *)self superview]) {
            [(UIView *)self setHidden:YES];
        }
    }
}

%end

%hook AWEProfileTaskCardStyleListCollectionViewCell
- (BOOL)shouldShowPublishGuide {
    if (DYYYGetBool(@"DYYYHidePostView")) {
        return NO;
    }
    return %orig;
}
%end

%hook AWEProfileRichEmptyView

- (void)setTitle:(id)title {
    if (DYYYGetBool(@"DYYYHidePostView")) {
        return;
    }
    %orig(title);
}

- (void)setDetail:(id)detail {
    if (DYYYGetBool(@"DYYYHidePostView")) {
        return;
    }
    %orig(detail);
}
%end

// 隐藏关注直播顶端的直播视图
%hook AWENewLiveSkylightViewController

- (void)showSkylight:(BOOL)arg0 animated:(BOOL)arg1 actionMethod:(unsigned long long)arg2 {
    if (DYYYGetBool(@"DYYYHideLiveView")) {
        return;
    }
    %orig(arg0, arg1, arg2);
}

- (void)updateIsSkylightShowing:(BOOL)arg0 {
    if (DYYYGetBool(@"DYYYHideLiveView")) {
        %orig(NO);
    } else {
        %orig(arg0);
    }
}

%end

// 隐藏关注直播
%hook AWELiveSkylightViewModel

- (id)dataSource {
	BOOL DYYYHideConcernCapsuleView = DYYYGetBool(@"DYYYHideConcernCapsuleView");
	if (DYYYHideConcernCapsuleView) {
		return nil;
	}
	return %orig;
}

- (void)setDataSource:(id)dataSource {
	BOOL DYYYHideConcernCapsuleView = DYYYGetBool(@"DYYYHideConcernCapsuleView");
	if (DYYYHideConcernCapsuleView) {
		%orig(nil);
		return;
	}
	%orig;
}

%end

%hook AWELiveAutoEnterStyleAView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideLiveView")) {
        self.hidden = YES;
        return;
    }
}

%end

// 隐藏同城顶端
%hook AWENearbyFullScreenViewModel

- (void)setShowSkyLight:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideMenuView")) {
        arg1 = nil;
    }
    %orig(arg1);
}

- (void)setHaveSkyLight:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideMenuView")) {
        arg1 = nil;
    }
    %orig(arg1);
}

%end

// 隐藏笔记
%hook AWECorrelationItemTag

- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideItemTag")) {
        self.hidden = YES;
        return;
    }
}

%end

// 屏蔽模板按钮组件（底部互动）- hook button 方法返回 nil
%hook AWEPlayInteractionTemplateButton
- (id)button {
	BOOL DYYYHideBottomInteraction = DYYYGetBool(@"DYYYHideBottomInteraction");
	if (DYYYHideBottomInteraction) {
		return nil;
	}
	return %orig;
}

- (void)setButton:(id)button {
	BOOL DYYYHideBottomInteraction = DYYYGetBool(@"DYYYHideBottomInteraction");
	if (DYYYHideBottomInteraction) {
		return;  // 不设置按钮
	}
	%orig;
}
%end

// 隐藏右上搜索，但可点击
%hook AWEHPDiscoverFeedEntranceView

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideDiscover")) {
        UIView *firstSubview = self.subviews.firstObject;
        if ([firstSubview isKindOfClass:[UIImageView class]]) {
            ((UIImageView *)firstSubview).image = nil;
        }
    }
}

%end

// 隐藏点击进入直播间
%hook AWELiveFeedStatusLabel
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideEnterLive")) {
        UIView *parentView = self.superview;
        UIView *grandparentView = parentView.superview;

        if (grandparentView) {
            grandparentView.hidden = YES;
            return;
        } else if (parentView) {
            parentView.hidden = YES;
            return;
        } else {
            self.hidden = YES;
            return;
        }
    }
    %orig;
}
%end

// 去除消息群直播提示
%hook AWEIMCellLiveStatusContainerView

- (void)p_initUI {
    if (![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYHideGroupLiveIndicator"])
        %orig;
}
%end

%hook AWELiveStatusIndicatorView

- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideGroupLiveIndicator")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook AWELiveFeedLabelTagView
- (void)layoutSubviews {

    if (DYYYGetBool(@"DYYYHideLiveCapsuleView")) {
        UIView *parentView = self.superview;
        if (parentView) {
            parentView.hidden = YES;
            return;
        } else {
            self.hidden = YES;
            return;
        }
    }
    %orig;
}

%end

%hook AWEPlayInteractionLiveExtendGuideView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveCapsuleView")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}
%end

// 隐藏首页直播胶囊
%hook AWEHPTopTabItemBadgeContentView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideConcernCapsuleView")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 隐藏群商店
%hook AWEIMFansGroupTopDynamicDomainTemplateView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideGroupShop")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 去除群聊天输入框上方快捷方式
%hook AWEIMInputActionBarInteractor

- (void)p_setupUI {
    if (DYYYGetBool(@"DYYYHideGroupInputActionBar")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 隐藏相机定位
%hook AWETemplateCommonView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideCameraLocation")) {
        [self removeFromSuperview];
    }
}
%end

// 隐藏侧栏红点
%hook AWEHPTopBarCTAItemView

- (void)showRedDot {
    if (![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYHideSidebarDot"])
        %orig;
}

- (void)hideCountRedDot {
    if (![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYHideSidebarDot"])
        %orig;
}

- (void)layoutSubviews {
    %orig;

    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideSidebarDot"]) {
        return;
    }

    static char kDYSidebarBadgeCacheKey;
    NSArray *cachedBadges = objc_getAssociatedObject(self, &kDYSidebarBadgeCacheKey);
    if (!cachedBadges) {
        NSMutableArray *badges = [NSMutableArray array];
        for (UIView *subview in self.subviews) {
            if ([subview isKindOfClass:%c(DUXBadge)]) {
                [badges addObject:subview];
            }
        }
        cachedBadges = [badges copy];
        objc_setAssociatedObject(self, &kDYSidebarBadgeCacheKey, cachedBadges, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIView *badge in cachedBadges) {
        badge.hidden = YES;
    }
}
%end

// 隐藏搜同款
%hook ACCStickerContainerView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideSearchSame")) {
        [self removeFromSuperview];
    }
}
%end

// 隐藏礼物展馆
%hook BDXWebView
- (void)layoutSubviews {
    %orig;

    BOOL enabled = DYYYGetBool(@"DYYYHideGiftPavilion");
    if (!enabled)
        return;

    NSString *title = [self valueForKey:@"title"];

    if ([title containsString:@"任务Banner"] || [title containsString:@"活动Banner"]) {
        self.hidden = YES;
    }
}
%end

%hook AWEVideoTypeTagView

- (void)setupUI {
    if (![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYHideLiveGIF"])
        %orig;
}
%end

// 隐藏直播广场
%hook IESLiveFeedDrawerEntranceView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideLivePlayground")) {
        self.hidden = YES;
    }
}

%end

// 隐藏直播退出清屏、投屏按钮
%hook IESLiveButton

- (void)layoutSubviews {
    %orig;
    BOOL hideClear = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLiveRoomClear"];
    BOOL hideMirror = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLiveRoomMirroring"];
    BOOL hideFull = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLiveRoomFullscreen"];
    BOOL hideClose = [[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideLiveRoomClose"];

    if (!(hideClear || hideMirror || hideFull)) {
        return;
    }

    NSString *label = self.accessibilityLabel;
    if (hideClear && [label isEqualToString:@"退出清屏"] && self.superview) {
        [self.superview removeFromSuperview];
        return;
    } else if (hideMirror && [label isEqualToString:@"投屏"] && self.superview) {
        self.superview.hidden = YES;
        return;
    } else if (hideFull && [label isEqualToString:@"横屏"] && self.superview) {
        static char kDYLiveButtonCacheKey;
        NSArray *cached = objc_getAssociatedObject(self, &kDYLiveButtonCacheKey);
        if (!cached) {
            cached = [self.subviews copy];
            objc_setAssociatedObject(self, &kDYLiveButtonCacheKey, cached, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        for (UIView *subview in cached) {
            subview.hidden = YES;
        }
        return;
    } else if (hideClose && [self.superview isKindOfClass:%c(HTSLive4LayerContainerView)]) {
        self.hidden = YES;
        return;
    }
}

%end

// 隐藏直播间右上方关闭直播按钮
%hook IESLiveLayoutPlaceholderView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideLiveRoomClose")) {
        [self removeFromSuperview];
        return;
    }
}
%end

// 隐藏直播间流量弹窗
%hook AWELiveFlowAlertView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideCellularAlert")) {
        self.hidden = YES;
        return;
    }
}
%end

// 隐藏直播间商品和推广
%hook IESECLivePluginLayoutView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESECLiveCardSizeComponent
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESECLiveGoodsCardView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESLiveBottomRightCardView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESLiveGameCPExplainCardContainerImpl
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg")) {
        self.hidden = YES;
        return;
    }
}
%end

%hook AWEPOILivePurchaseAtmosphereView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg") && self.superview) {
        self.superview.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESLiveActivityBannnerView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveGoodsMsg")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}
%end

// 隐藏直播间点赞动画
%hook HTSLiveDiggView
- (void)setIconImageView:(UIImageView *)arg1 {
    if (DYYYGetBool(@"DYYYHideLiveLikeAnimation")) {
        %orig(nil);
    } else {
        %orig(arg1);
    }
}
%end

// 隐藏直播间文字贴纸
%hook IESLiveStickerView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideStickerView")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}
%end

// 隐藏直播间礼物挑战
%hook IESLiveGroupLiveComponentView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideGroupComponent")) {
        [self removeFromSuperview];
        return;
    }
    %orig;
}
%end

// 预约直播
%hook IESLivePreAnnouncementPanelViewNew
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideStickerView")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 隐藏会员进场特效
%hook IESLiveDynamicUserEnterView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLivePopup")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 会员进场特效: 高版本启用swift类名
%hook _TtC18IESLiveRevenueImpl32IESLiveSwiftDynamicUserEnterView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLivePopup")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

// 隐藏特殊进场特效
%hook PlatformCanvasView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHideLivePopup")) {
        UIView *pview = self.superview;
        UIView *gpview = pview.superview;
        // 基于accessibilitylabel的判断
        BOOL isLynxView = [pview isKindOfClass:%c(UILynxView)] && [gpview isKindOfClass:%c(LynxView)] && [gpview.accessibilityLabel isEqualToString:@"lynxview"];
        // 基于最近的视图控制器IESLiveAudienceViewController的判断
        UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
        BOOL isLiveAudienceVC = [vc isKindOfClass:%c(IESLiveAudienceViewController)];
        if (isLynxView && isLiveAudienceVC) {
            self.hidden = YES;
        }
    }
    return;
}
%end

// 特殊视频进场特效:高版本启用swift类名
%hook _TtC18IESLiveRevenueImpl35IESLiveSwiftVideoLayerUserEnterView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLivePopup")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESLiveDanmakuVariousView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveDanmaku")) {
        self.hidden = YES;
        return;
    }
    %orig;
}

%end

%hook IESLiveDanmakuSupremeView
- (void)layoutSubviews {
    if (DYYYGetBool(@"DYYYHideLiveDanmaku")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook IESLiveHotMessageView
- (void)layoutSubviews {

    if (DYYYGetBool(@"DYYYHideLiveHotMessage")) {
        self.hidden = YES;
        return;
    }
    %orig;
}
%end

%hook AWEListDataController

- (void)setDataSource:(NSMutableArray *)dataSource {
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    %orig(filtered);
}

- (NSMutableArray *)dataSource {
    NSMutableArray *dataSource = %orig;
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    if (filtered != dataSource && [dataSource isKindOfClass:[NSMutableArray class]]) {
        [dataSource setArray:filtered];
    } else if (filtered != dataSource) {
        return [filtered mutableCopy];
    }
    return dataSource;
}

- (void)setFilteredDataSource:(NSMutableArray *)filteredDataSource {
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:filteredDataSource];
    %orig(filtered);
}

- (NSMutableArray *)filteredDataSource {
    NSMutableArray *filteredDataSource = %orig;
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:filteredDataSource];
    if (filtered != filteredDataSource && [filteredDataSource isKindOfClass:[NSMutableArray class]]) {
        [filteredDataSource setArray:filtered];
    } else if (filtered != filteredDataSource) {
        return [filtered mutableCopy];
    }
    return filteredDataSource;
}

%end

%hook AWEMixVideoListDataController

- (void)setDataSource:(id)dataSource {
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    %orig(filtered);
}

- (id)dataSource {
    id dataSource = %orig;
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    if (filtered != dataSource && [dataSource isKindOfClass:[NSMutableArray class]]) {
        [dataSource setArray:filtered];
    } else if (filtered != dataSource) {
        return filtered;
    }
    return dataSource;
}

%end

%hook AWEMixVideoDetailPlayListDataController

- (void)setDataSource:(id)dataSource {
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    %orig(filtered);
}

%end

%hook AWEMixVideoRelatedListDataController

- (void)setDataSource:(id)dataSource {
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    %orig(filtered);
}

- (id)dataSource {
    id dataSource = %orig;
    NSArray *filtered = [DYYYUtils arrayByRemovingAdvertisements:dataSource];
    if (filtered != dataSource && [dataSource isKindOfClass:[NSMutableArray class]]) {
        [dataSource setArray:filtered];
    } else if (filtered != dataSource) {
        return filtered;
    }
    return dataSource;
}

%end

%hook AWEHotListDataController

%new
- (NSNumber *)dyyy_numberValueForLowLikesFilter:(id)rawValue {
    if (!rawValue || rawValue == [NSNull null]) {
        return nil;
    }

    if ([rawValue isKindOfClass:[NSNumber class]]) {
        return (NSNumber *)rawValue;
    }

    if ([rawValue isKindOfClass:[NSString class]]) {
        NSString *trimmed = [(NSString *)rawValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0) {
            return nil;
        }

        NSString *normalized = [[trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@""];
        normalized = [normalized stringByReplacingOccurrencesOfString:@"," withString:@""];
        normalized = [normalized stringByReplacingOccurrencesOfString:@"+" withString:@""];
        if ([normalized hasSuffix:@"赞"]) {
            normalized = [normalized substringToIndex:normalized.length - 1];
        }

        double multiplier = 1.0;
        NSString *lowercaseValue = [normalized lowercaseString];
        if ([normalized hasSuffix:@"亿"]) {
            multiplier = 100000000.0;
            normalized = [normalized substringToIndex:normalized.length - 1];
        } else if ([normalized hasSuffix:@"万"] || [lowercaseValue hasSuffix:@"w"]) {
            multiplier = 10000.0;
            normalized = [normalized substringToIndex:normalized.length - 1];
        } else if ([normalized hasSuffix:@"千"] || [lowercaseValue hasSuffix:@"k"]) {
            multiplier = 1000.0;
            normalized = [normalized substringToIndex:normalized.length - 1];
        }

        NSScanner *doubleScanner = [NSScanner scannerWithString:normalized];
        double doubleValue = 0.0;
        if ([doubleScanner scanDouble:&doubleValue] && doubleScanner.isAtEnd) {
            return @((long long)llround(doubleValue * multiplier));
        }
    }

    return nil;
}

%new
- (NSNumber *)dyyy_resolvedDiggCountForAweme:(AWEAwemeModel *)aweme {
    if (!aweme) {
        return nil;
    }

    static NSArray<NSString *> *diggKeyPaths = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        diggKeyPaths = @[
            @"statistics.diggCount",
            @"statistics.digg_count",
            @"diggCount",
            @"digg_count",
            @"feedSequenceExtendFeature.digg_count",
            @"feedSequenceExtendFeature.diggCount",
            @"recommendFeedExtendFeature.digg_count",
            @"recommendFeedExtendFeature.diggCount"
        ];
    });

    for (NSString *keyPath in diggKeyPaths) {
        id rawValue = nil;
        @try {
            rawValue = [aweme valueForKeyPath:keyPath];
        } @catch (__unused NSException *exception) {
            rawValue = nil;
        }

        NSNumber *resolved = [self dyyy_numberValueForLowLikesFilter:rawValue];
        if (resolved) {
            return resolved;
        }
    }

    return nil;
}

- (id)transferAwemeListIfNeededWithArray:(id)arg1 isInitFetch:(BOOL)arg2 {
    NSArray *orig = %orig;
    if (![orig isKindOfClass:[NSArray class]] || orig.count == 0) {
        return orig;
    }

    // --- 配置读取 ---
    NSInteger daysThreshold = DYYYGetInteger(@"DYYYFilterTimeLimit");
    BOOL skipLive = DYYYGetBool(@"DYYYSkipLive"); // 读取直播过滤开关
    NSInteger minLikesThreshold = DYYYGetInteger(@"DYYYFilterLowLikes"); // 读取低赞过滤阈值 (例如: 1000)
    BOOL skipPhotoText = DYYYGetBool(@"DYYYSkipPhotoText"); // 图文过滤
    BOOL skipPhoto = DYYYGetBool(@"DYYYSkipPhoto"); // 图集过滤
    BOOL skipMusic = DYYYGetBool(@"DYYYSkipMusic"); // 音乐过滤
    BOOL shouldDisableHDR = DYYYShouldDisableAllHDR();
    BOOL noAds = DYYYGetBool(@"DYYYNoAds");

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval thresholdInSeconds = MAX(daysThreshold, 0) * 86400.0;

    // 第一阶段：先做稳定字段过滤（直播/时间/类型）
    NSMutableArray *baseFiltered = [NSMutableArray arrayWithCapacity:orig.count];

    for (id obj in orig) {
        if (![obj isKindOfClass:%c(AWEAwemeModel)]) {
            [baseFiltered addObject:obj];
            continue;
        }

        AWEAwemeModel *m = (AWEAwemeModel *)obj;

        // 1. 广告过滤：合集、搜索内流、分页追加等旁路也会进入此共享转换。
        if (noAds && [DYYYUtils isAdvertisementAwemeModel:m]) {
            continue;
        }

        // 2. 直播过滤逻辑 (仅依赖 cellRoom)
        if (skipLive && [m respondsToSelector:@selector(cellRoom)] && m.cellRoom != nil) {
            continue; // 命中直播过滤，跳过
        }

        // 2.1 图文模式过滤逻辑（推荐页）
        if (skipPhotoText &&
            [m respondsToSelector:@selector(isNewTextMode)] &&
            m.isNewTextMode &&
            [m respondsToSelector:@selector(referString)] &&
            [m.referString isEqualToString:@"homepage_hot"]) {
            continue; // 图文模式且来自推荐页，跳过
        }

        // 2.2 图集过滤逻辑（推荐页）
        if (skipPhoto &&
            [m respondsToSelector:@selector(awemeType)] &&
            m.awemeType == 68 &&
            [m respondsToSelector:@selector(referString)] &&
            [m.referString isEqualToString:@"homepage_hot"]) {
            continue; // 图集且来自推荐页，跳过
        }

        // 2.3 音乐过滤逻辑（推荐页）
        if (skipMusic &&
            [m respondsToSelector:@selector(referString)] &&
            [m.referString isEqualToString:@"homepage_hot"] &&
            [m respondsToSelector:@selector(musicCard)] &&
            m.musicCard) {
            continue; // 音乐卡片且来自推荐页，跳过
        }

        // 3. 时间限制过滤
        if (daysThreshold > 0 && [m respondsToSelector:@selector(createTime)]) {
            NSTimeInterval vTs = [m.createTime doubleValue];
            if (vTs > 1e12) {
                vTs /= 1000.0; // 毫秒转秒
            }

            if (vTs > 0 && (now - vTs) > thresholdInSeconds) {
                continue; // 超过设定时限，跳过
            }
        }

        // 4. 全局屏蔽 HDR 时，若作品没有 SDR 码率档，直接过滤，避免强播纯 HDR 源导致黑屏或 HDR 漏出。
        if (shouldDisableHDR &&
            ![m dyyy_shouldExcludeFromGlobalHDRFilter] &&
            DYYYAwemeModelHasOnlyHDRBitrateModels(m)) {
            continue;
        }

        if (shouldDisableHDR) {
            DYYYStripHDRHintsFromAwemeModel(m);
        }

        [baseFiltered addObject:obj];
    }

    if (minLikesThreshold <= 0 || baseFiltered.count == 0) {
        return [baseFiltered copy];
    }

    // 第二阶段：低赞过滤。字段缺失时放行；只要能解析到数值，就严格按阈值过滤。
    NSMutableArray *lowLikesFiltered = [NSMutableArray arrayWithCapacity:baseFiltered.count];

    for (id obj in baseFiltered) {
        if (![obj isKindOfClass:%c(AWEAwemeModel)]) {
            [lowLikesFiltered addObject:obj];
            continue;
        }

        AWEAwemeModel *m = (AWEAwemeModel *)obj;
        NSNumber *diggCountValue = [self dyyy_resolvedDiggCountForAweme:m];

        if (!diggCountValue) {
            [lowLikesFiltered addObject:obj];
            continue;
        }

        if (diggCountValue.integerValue < minLikesThreshold) {
            continue;
        }

        [lowLikesFiltered addObject:obj];
    }

    return [lowLikesFiltered copy];
}

%end

// ===================== 推荐过滤「限时日常 / 日常」（抖音内部叫 Story / OneDay）=====================
// 需求：关注的人发的「限时日常」刷到后不会自动下一条（story 播放器自己 loop 重播本轮），
//   一直放一直放，内容也不好看 ⇒ 和「过滤图文 / 过滤直播」完全一样，在模型解析阶段直接过滤掉。
//
// 【规则写法和 DYYY 现有的「过滤直播 / 过滤图文 / 过滤音乐卡」一模一样：开关 && 模型字段】
//   shouldFilterAllLive = skipAllLive && [self.videoFeedTag isEqualToString:@"直播中"];
//   shouldskipPhoto     = skipPhoto     && (self.awemeType == 68) && isRecommendFeed;
//   shouldskipPhotoText = skipPhotoText && self.isNewTextMode     && isRecommendFeed;
//   shouldFilterMusic   = skipMusic     && self.musicCard         && isRecommendFeed;
//   shouldFilterStory   = skipStory     && (self.is24Story || self.is25Story || self.isStory ||
//                                           self.storyGroup || self.story25Group || self.storyCreationID);
// 字段名全部来自实机 dump 的 AWEAwemeModel 属性表（1316 个属性里确认存在），
// 已和其他字段一起声明在 AwemeHeaders.h，编译期直接读，不走运行时字符串查找。
//
// 【踩过的坑，别再重试】二进制字符串 grep 拿不到这些字段：storyInfo / storyType 全是 Hi-story
//   （HistoryInfoModel / HistoryTypeValue）的误命中，isOneDayStory / oneDayInfo 根本不存在（0 次）。
//   唯一可靠办法是运行时 dump 类属性表 —— 已做完，结论就是上面那几个字段。
//
// 【第二道兜底】万一某种日常形态不经 AWEAwemeModel（独立页面/独立数据源），
//   AWEOneDayFeedViewController 出现时会按开关自动弹走，见下方 hook。
// 【v78 第二道兜底】抖音的「日常」独立页：AWEOneDayFeedViewController。
// 内容级过滤（AWEAwemeModel.contentFilter → 返回 nil）能挡掉流内的日常条目；
// 但如果某种形态根本不经 AWEAwemeModel（独立页面/独立数据源），就靠这里兜底：
// 开关打开时把页面直接弹走，绝不会停在那儿「一直放一直放」。
%hook AWEOneDayFeedViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (DYYYDiagOn()) {
        DYYYSpeedDiag(@"[od] OneDayFeedViewController 出现（限时日常独立页面）");
    }
    if (!DYYYGetBool(@"DYYYSkipStory")) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (DYYYDiagOn()) {
            DYYYSpeedDiag(@"[od] 兜底：日常独立页面已自动关闭");
        }
        // 类只有前向声明（拿不到父类属性），强转成 UIViewController 再用标准 API
        UIViewController *vc = (UIViewController *)self;
        UINavigationController *nav = vc.navigationController;
        if (nav && nav.viewControllers.count > 1) {
            [nav popViewControllerAnimated:NO];
        } else if (vc.presentingViewController) {
            [vc dismissViewControllerAnimated:NO completion:nil];
        }
    });
}
%end

%hook AWEAwemeModel

- (id)initWithDictionary:(id)arg1 error:(id *)arg2 {
    id orig = %orig;
    if (orig) {
        BOOL shouldDisableHDR = DYYYShouldDisableAllHDR();
        BOOL shouldFilterOnlyHDRSource = NO;
        if (shouldDisableHDR && ![self dyyy_shouldExcludeFromGlobalHDRFilter]) {
            shouldFilterOnlyHDRSource = DYYYAwemeModelHasOnlyHDRBitrateModels(self);
            if (!shouldFilterOnlyHDRSource) {
                shouldFilterOnlyHDRSource = DYYYRawObjectHasOnlyHDRBitrateModels(arg1);
                if (shouldFilterOnlyHDRSource) {
                    objc_setAssociatedObject(self, &kDYYYHDROnlyAwemeModelKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
        }
        BOOL shouldFilter = DYYYGetBool(@"DYYYNoAds") &&
                            ([DYYYUtils isAdvertisementAwemeModel:self] || [DYYYUtils isAdvertisementRawData:arg1]);
        if (!shouldFilter) {
            shouldFilter = [self contentFilter];
        }
        if (!shouldFilter && shouldFilterOnlyHDRSource) {
            shouldFilter = YES;
        }
        if (!shouldFilter && DYYYShouldFilterGlobalHDR() &&
            ![self dyyy_shouldExcludeFromGlobalHDRFilter] &&
            [self dyyy_containsHDRMetadataInObject:arg1 depth:0]) {
            shouldFilter = YES;
        }
        if (shouldFilter) {
            return nil;
        }
        if (shouldDisableHDR) {
            DYYYStripHDRHintsFromAwemeModel(self);
        }
    }
    return orig;
}

- (void)setVideo:(AWEVideoModel *)video {
    DYYYStripHDRHintsFromVideoModel(video);
    %orig;
}

- (AWEVideoModel *)video {
    return %orig;
}

- (void)setAlbumImages:(NSArray<AWEImageAlbumImageModel *> *)albumImages {
    if (DYYYShouldDisableAllHDR()) {
        for (AWEImageAlbumImageModel *imageModel in albumImages) {
            DYYYStripHDRHintsFromVideoModel(DYYYValuePreferringIvar(imageModel, "_clipVideo", @"clipVideo"));
        }
    }
    %orig;
}

- (NSArray<AWEImageAlbumImageModel *> *)albumImages {
    return %orig;
}

- (BOOL)awe_enableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (id)awe_HDRValueFor:(long long)value enableHDR:(BOOL)enableHDR {
    return %orig(value, DYYYShouldDisableAllHDR() ? NO : enableHDR);
}

%new
- (BOOL)dyyy_shouldExcludeFromGlobalHDRFilter {
    NSString *referString = [self.referString lowercaseString];
    if (referString.length == 0) {
        return NO;
    }

    return [referString isEqualToString:@"chat"] ||
           [referString containsString:@"chat_room"] ||
           [referString containsString:@"message"] ||
           [referString containsString:@"forward"] ||
           [referString containsString:@"private"] ||
           [referString containsString:@"share"] ||
           [referString hasPrefix:@"im_"] ||
           [referString containsString:@"_im_"];
}

%new
- (BOOL)dyyy_containsHDRMetadataInObject:(id)object depth:(NSUInteger)depth {
    if (!object || depth > 8) {
        return NO;
    }

    if ([object isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dictionary = (NSDictionary *)object;
        for (id rawKey in dictionary) {
            id value = dictionary[rawKey];
            NSString *key = [[rawKey description] lowercaseString];
            NSInteger numericValue = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;

            if (([key isEqualToString:@"is_source_hdr"] || [key isEqualToString:@"has_filter_hdr"]) && numericValue > 0) {
                return YES;
            }
            if ([key isEqualToString:@"hdr_type"] && numericValue > 0) {
                return YES;
            }
            if ([key isEqualToString:@"hdr_bit"] && numericValue >= 10) {
                return YES;
            }
            if (([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) &&
                [self dyyy_containsHDRMetadataInObject:value depth:depth + 1]) {
                return YES;
            }
        }
    } else if ([object isKindOfClass:[NSArray class]]) {
        for (id value in (NSArray *)object) {
            if ([self dyyy_containsHDRMetadataInObject:value depth:depth + 1]) {
                return YES;
            }
        }
    }

    return NO;
}

%new
- (BOOL)contentFilter {
    BOOL noAds = DYYYGetBool(@"DYYYNoAds");
    BOOL skipAllLive = DYYYGetBool(@"DYYYSkipAllLive");
    BOOL skipHotSpot = DYYYGetBool(@"DYYYSkipHotSpot");
    BOOL skipPhoto = DYYYGetBool(@"DYYYSkipPhoto");
    BOOL skipPhotoText = DYYYGetBool(@"DYYYSkipPhotoText");
    BOOL skipMusic = DYYYGetBool(@"DYYYSkipMusic");
    BOOL skipAIInteraction = DYYYGetBool(@"DYYYSkipAIInteraction");
    BOOL skipStory = DYYYGetBool(@"DYYYSkipStory");   // 【v76】过滤限时日常/日常
    BOOL filterHDR = DYYYShouldFilterGlobalHDR();


    BOOL shouldFilterAds = noAds && [DYYYUtils isAdvertisementAwemeModel:self];
    BOOL shouldFilterHotSpot = skipHotSpot && self.hotSpotLynxCardModel;
    BOOL shouldFilterAllLive = skipAllLive && [self.videoFeedTag isEqualToString:@"直播中"];
    BOOL isRecommendFeed = [self.referString isEqualToString:@"homepage_hot"];
    BOOL shouldskipPhoto = skipPhoto && (self.awemeType == 68) && isRecommendFeed;
    BOOL shouldskipPhotoText = skipPhotoText && self.isNewTextMode && isRecommendFeed;
    BOOL shouldFilterMusic = skipMusic && self.musicCard && isRecommendFeed;
    BOOL shouldFilterAIInteraction = skipAIInteraction && (self.awemeType == 162) && isRecommendFeed;

    // 限时日常/日常：这类是 24h 限时 Story，播完不会自动下一条（一直放一直放），直接过滤掉。
    // 【v79】写法和上面几条完全一致：开关 && 模型字段。
    // 字段来自实机 dump 的 AWEAwemeModel 属性表（1316 个属性里确认存在），已声明进 AwemeHeaders.h，
    // 和 musicCard / isNewTextMode / videoFeedTag 一样直接读，不再运行时按字符串查：
    //   is24Story（24h 限时日常）/ is25Story（日常 2.5）/ isStory（通用 story 标记）
    //   storyGroup、story25Group（所属日常分组，非 nil）/ storyCreationID（创建日常带的 id，非 nil）
    // 不做 referString 限制 —— 推荐页、关注页、搜索都要挡掉，本来就不想看。
    BOOL shouldFilterStory = skipStory && (self.is24Story || self.is25Story || self.isStory ||
                                           self.storyGroup != nil || self.story25Group != nil ||
                                           self.storyCreationID != nil);
    if (shouldFilterStory && DYYYDiagOn()) {
        DYYYSpeedDiag([NSString stringWithFormat:
            @"[od] 拦截日常 type=%ld ref=%@ is24=%d is25=%d story=%d group=%d aid=%@",
            (long)self.awemeType,
            self.referString ?: @"-",
            (int)self.is24Story, (int)self.is25Story, (int)self.isStory,
            (int)(self.storyGroup != nil || self.story25Group != nil),
            self.itemID ?: @"-"]);
    }
    BOOL shouldFilterHDR = NO;
    BOOL shouldFilterLowLikes = NO;
    BOOL shouldFilterKeywords = NO;
    BOOL shouldFilterProp = NO;
    BOOL shouldFilterTime = NO;
    BOOL shouldFilterUser = NO;

    // 获取用户设置的需要过滤的关键词
    NSString *filterKeywords = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYFilterKeywords"];
    NSArray *keywordsList = nil;

    if (filterKeywords.length > 0) {
        keywordsList = [filterKeywords componentsSeparatedByString:@","];
    }

    // 过滤包含指定拍同款的视频
    NSString *filterProp = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYFilterProp"];
    NSArray *propKeywordsList = nil;

    if (filterProp.length > 0) {
        propKeywordsList = [filterProp componentsSeparatedByString:@","];
    }

    // 获取需要过滤的用户列表
    NSString *filterUsers = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYFilterUsers"];
    BOOL disableHDR = DYYYShouldDisableAllHDR();

    // 检查是否需要过滤特定用户
    if (isRecommendFeed && filterUsers.length > 0 && self.author) {
        NSArray *usersList = [filterUsers componentsSeparatedByString:@","];
        NSString *currentShortID = self.author.shortID;
        NSString *currentNickname = self.author.nickname;

        if (currentShortID.length > 0) {
            for (NSString *userInfo in usersList) {
                // 解析"昵称-id"格式
                NSArray *components = [userInfo componentsSeparatedByString:@"-"];
                if (components.count >= 2) {
                    NSString *userId = [components lastObject];
                    NSString *userNickname = [[components subarrayWithRange:NSMakeRange(0, components.count - 1)] componentsJoinedByString:@"-"];

                    if ([userId isEqualToString:currentShortID]) {
                        shouldFilterUser = YES;
                        break;
                    }
                }
            }
        }
    }

    // 仅在推荐页过滤关键词和道具
    if (isRecommendFeed) {
        // 过滤包含特定关键词的视频
        if (keywordsList.count > 0) {
            // 检查视频标题
            if (self.descriptionString.length > 0) {
                for (NSString *keyword in keywordsList) {
                    NSString *trimmedKeyword = [keyword stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (trimmedKeyword.length > 0 && [self.descriptionString containsString:trimmedKeyword]) {
                        shouldFilterKeywords = YES;
                        break;
                    }
                }
            }
        }

        // 过滤包含特定道具的视频
        if (propKeywordsList.count > 0 && self.propGuideV2) {
            NSString *propName = self.propGuideV2.propName;
            if (propName.length > 0) {
                for (NSString *propKeyword in propKeywordsList) {
                    NSString *trimmedKeyword = [propKeyword stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (trimmedKeyword.length > 0 && [propName containsString:trimmedKeyword]) {
                        shouldFilterProp = YES;
                        break;
                    }
                }
            }
        }
    }

    // 全局屏蔽 HDR 时，仍允许有 SDR 档的作品降档播放；纯 HDR 档作品直接过滤，避免黑屏或 HDR 漏出。
    if (disableHDR &&
        ![self dyyy_shouldExcludeFromGlobalHDRFilter] &&
        DYYYAwemeModelHasOnlyHDRBitrateModels(self)) {
        shouldFilterHDR = YES;
    }

    // 全场景过滤 HDR 作品，但保留私信、消息详情和转发链路。
    if (filterHDR && ![self dyyy_shouldExcludeFromGlobalHDRFilter] && self.video) {
        AWEVideoModel *video = self.video;
        if ([video respondsToSelector:@selector(isSourceHDR)] && video.isSourceHDR > 0) {
            shouldFilterHDR = YES;
        } else if ([video respondsToSelector:@selector(hasFilterHDR)] && video.hasFilterHDR) {
            shouldFilterHDR = YES;
        }

        if (!shouldFilterHDR) {
            for (id bitrateModel in video.bitrateModels) {
                @try {
                    NSNumber *hdrType = [bitrateModel valueForKey:@"hdrType"];
                    NSNumber *hdrBit = [bitrateModel valueForKey:@"hdrBit"];

                    // hdrType 覆盖 HDR10、HLG、HDR Vivid 等类型；无类型字段时保留 10bit 兜底。
                    if ((hdrType && [hdrType integerValue] > 0) ||
                        (!hdrType && hdrBit && [hdrBit integerValue] >= 10)) {
                        shouldFilterHDR = YES;
                        break;
                    }
                } @catch (__unused NSException *exception) {
                }
            }
        }
    }

    return shouldFilterAds || shouldFilterAllLive || shouldFilterHotSpot || shouldFilterMusic || shouldFilterHDR || shouldFilterKeywords || shouldFilterProp ||
           shouldFilterTime || shouldFilterUser || shouldFilterStory;
}

- (AWEECommerceLabel *)ecommerceBelowLabel {
    if (DYYYGetBool(@"DYYYHideHisShop")) {
        return nil;
    }
    return %orig;
}

- (void)setEcommerceBelowLabel:(id)label {
	if (DYYYGetBool(@"DYYYHideHisShop")) {
		%orig(nil);
		return;
	}
	%orig;
}

- (void)setDescriptionString:(NSString *)desc {
    NSString *labelStyle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYLabelStyle"];
    BOOL hideLabel = [labelStyle isEqualToString:@"文案标签隐藏"];
    if (hideLabel) {
        // 过滤掉所有以 # 开头的标签
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"#\\S+" options:0 error:nil];
        NSString *filtered = [regex stringByReplacingMatchesInString:desc options:0 range:NSMakeRange(0, desc.length) withTemplate:@""];
        // 去除首尾空白字符
        filtered = [filtered stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        // 为空则赋nil，避免显示空行
        desc = filtered.length > 0 ? filtered : nil;
    }
    %orig(desc);
}

- (void)setTextExtras:(NSArray *)extras {
    NSString *labelStyle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYLabelStyle"];
    BOOL disableLabelSearch = [labelStyle isEqualToString:@"文案标签禁止跳转搜索"] || [labelStyle isEqualToString:@"文案标签隐藏"];
    if (disableLabelSearch && [extras isKindOfClass:[NSArray class]]) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (AWEAwemeTextExtraModel *model in extras) {
            if (model.userID.length > 0) {
                [filtered addObject:model];
            }
        }
        extras = [filtered copy];
    }
    %orig(extras);
}

// 固定设置为 1，启用自定义背景色
- (NSUInteger)awe_playerBackgroundViewShowType {
    if ([[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYVideoBGColor"]) {
        return 1;
    }
    return %orig;
}

- (UIColor *)awe_smartBackgroundColor {
    NSString *colorHex = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYVideoBGColor"];
    if (colorHex && colorHex.length > 0) {
        // 方向判据用活跃窗口（DYYYIsLandscapeFullscreenNow）而非 UIScreen.bounds：
        // 后者不随抖音进入横屏而更新，系统自动旋转路径下会取到与当前方向相反的值，
        // 导致背景色与全屏状态搞反。活跃窗口判据在两种进全屏方式下都实时准确。
        if (DYYYIsLandscapeFullscreenNow()) {
            return [UIColor blackColor];
        }
        CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
        UIColor *customColor = [DYYYUtils colorFromSchemeHexString:colorHex targetWidth:screenWidth];
        if (customColor)
            return customColor;
    }
    return %orig;
}

//屏蔽章节要点数据
- (NSArray *)chapterList {
	BOOL hideChapterList = DYYYGetBool(@"DYYYHideChapterProgress");
	if (hideChapterList) {
		return @[]; // 返回空数组
	}
	return %orig;
}

// 屏蔽共创数据
- (id)acceptedCoCreators {
	BOOL DYYYHideGongChuang = DYYYGetBool(@"DYYYHideGongChuang");
	if (DYYYHideGongChuang) {
		return @[]; // 永远为空
	}
	return %orig;
}

- (id)unAcceptedCoCreators {
	BOOL DYYYHideGongChuang = DYYYGetBool(@"DYYYHideGongChuang");
	if (DYYYHideGongChuang) {
		return @[];
	}
	return %orig;
}

- (NSInteger)acceptedCoCreatorsNums {
	BOOL DYYYHideGongChuang = DYYYGetBool(@"DYYYHideGongChuang");
	if (DYYYHideGongChuang) {
		return 0;
	}
	return %orig;
}

- (id)awe_coCreatorPoster {
	BOOL DYYYHideGongChuang = DYYYGetBool(@"DYYYHideGongChuang");
	if (DYYYHideGongChuang) {
		return nil;
	}
	return %orig;
}

- (id)awe_coCreatorFromAuthor {
	BOOL DYYYHideGongChuang = DYYYGetBool(@"DYYYHideGongChuang");
	if (DYYYHideGongChuang) {
		return nil;
	}
	return %orig;
}

- (id)awe_userModelWithCoCreator:(id)creator {
	BOOL DYYYHideGongChuang = DYYYGetBool(@"DYYYHideGongChuang");
	if (DYYYHideGongChuang) {
		return nil;
	}
	return %orig;
}


// 屏蔽相关视频推荐
- (id)relatedVideoExtra {
	BOOL DYYYHideBottomRelated = DYYYGetBool(@"DYYYHideBottomRelated");
	if (DYYYHideBottomRelated) {
		return nil;
	}
	return %orig;
}

- (id)relatedVideo {
	BOOL DYYYHideBottomRelated = DYYYGetBool(@"DYYYHideBottomRelated");
	if (DYYYHideBottomRelated) {
		return nil;
	}
	return %orig;
}

- (id)playletRelatedVideoInfoModel {
	BOOL DYYYHideBottomRelated = DYYYGetBool(@"DYYYHideBottomRelated");
	if (DYYYHideBottomRelated) {
		return nil;
	}
	return %orig;
}

// 屏蔽评论搜索锚点
- (id)commonSearchAnchor {
	BOOL DYYYHideCommentLongPressSearch = DYYYGetBool(@"DYYYHideCommentLongPressSearch");
	if (DYYYHideCommentLongPressSearch) {
		return nil;
	}
	return %orig;
}

- (void)setCommonSearchAnchor:(id)arg {
	BOOL DYYYHideCommentLongPressSearch = DYYYGetBool(@"DYYYHideCommentLongPressSearch");
	if (DYYYHideCommentLongPressSearch) {
		%orig(nil);
		return;
	}
	%orig;
}

// 屏蔽汽水音乐锚点
- (id)relatedMusicAnchor {
	BOOL DYYYHideQuqishuiting = DYYYGetBool(@"DYYYHideQuqishuiting");
	if (DYYYHideQuqishuiting) {
		return nil;
	}
	return %orig;
}

- (void)setRelatedMusicAnchor:(id)anchor {
	BOOL DYYYHideQuqishuiting = DYYYGetBool(@"DYYYHideQuqishuiting");
	if (DYYYHideQuqishuiting) {
		%orig(nil);
		return;
	}
	%orig;
}

// 屏蔽底栏热点
- (id)hotSpotRawData {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return nil;
	}
	return %orig;
}

- (void)setHotSpotRawData:(id)data {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		%orig(nil);
		return;
	}
	%orig;
}

- (id)hotSpotListModel {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return nil;
	}
	return %orig;
}

- (void)setHotSpotListModel:(id)model {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		%orig(nil);
		return;
	}
	%orig;
}

- (NSString *)templateBarsString {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @"";
	}
	return %orig;
}

- (void)setTemplateBarsString:(NSString *)string {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		%orig(@"");
		return;
	}
	%orig;
}

// 屏蔽底部合集（只对推荐页生效）
- (id)mixInfo {
	BOOL DYYYHideTemplateVideo = DYYYGetBool(@"DYYYHideTemplateVideo");
	if (DYYYHideTemplateVideo && [self.referString isEqualToString:@"homepage_hot"]) {
		return nil;
	}
	return %orig;
}

// 屏蔽短剧信息（复用屏蔽合集开关，只对推荐页生效）
- (id)playletInfoModel {
	BOOL DYYYHideTemplatePlaylet = DYYYGetBool(@"DYYYHideTemplatePlaylet");
	if (DYYYHideTemplatePlaylet && [self.referString isEqualToString:@"homepage_hot"]) {
		return nil;
	}
	return %orig;
}

// 屏蔽锚点信息
- (id)anchorInfo {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		return nil;
	}
	return %orig;
}

- (void)setAnchorInfo:(id)info {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		%orig(nil);
		return;
	}
	%orig;
}

- (id)localLifeAnchorInfo {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		return nil;
	}
	return %orig;
}

- (void)setLocalLifeAnchorInfo:(id)info {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		%orig(nil);
		return;
	}
	%orig;
}

- (id)nearbyFeedDualAnchorInfo {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		return nil;
	}
	return %orig;
}

- (void)setNearbyFeedDualAnchorInfo:(id)info {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		%orig(nil);
		return;
	}
	%orig;
}

- (id)minorAnchorInfo {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		return nil;
	}
	return %orig;
}

- (void)setMinorAnchorInfo:(id)info {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		%orig(nil);
		return;
	}
	%orig;
}

// 屏蔽通用锚点（合并到锚点信息）
- (id)commonAnchor {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) { 
		return nil;
	}
	return %orig;
}

- (void)setCommonAnchor:(id)anchor {
	BOOL DYYYHideFeedAnchorContainer = DYYYGetBool(@"DYYYHideFeedAnchorContainer");
	if (DYYYHideFeedAnchorContainer) {
		%orig(nil);
		return;
	}
	%orig;
}

// 屏蔽作者声明及风险提示
- (id)riskInfoModel {
	BOOL DYYYHideAntiAddictedNotice = DYYYGetBool(@"DYYYHideAntiAddictedNotice");
	if (DYYYHideAntiAddictedNotice) {
		return nil;
	}
	return %orig;
}

- (void)setRiskInfoModel:(id)model {
	BOOL DYYYHideAntiAddictedNotice = DYYYGetBool(@"DYYYHideAntiAddictedNotice");
	if (DYYYHideAntiAddictedNotice) {
		%orig(nil);
		return;
	}
	%orig;
}

%end



//以下部分为新增
// 屏蔽头像直播
%hook AWEUserModel

- (NSNumber *)roomID {
	BOOL DYYYHideAvatarLive = DYYYGetBool(@"DYYYHideAvatarLive") || DYYYGetBool(@"DYYYHideAvatarButton");
	if (DYYYHideAvatarLive) {
		return @(0);
	}
	return %orig;
}

%end


// 屏蔽头像光圈
%hook AWEUserModel

- (id)storyRing {
	BOOL DYYYHideAvatarButton = DYYYGetBool(@"DYYYHideAvatarButton");
	if (DYYYHideAvatarButton) {
		return nil;
	}
	return %orig;
}

- (void)setStoryRing:(id)ring {
	BOOL DYYYHideAvatarButton = DYYYGetBool(@"DYYYHideAvatarButton");
	if (DYYYHideAvatarButton) {
		%orig(nil);
		return;
	}
	%orig;
}

%end

%hook AWECodeGenStoryRingInfoModel

- (NSArray *)storyRingsModelArray {
	BOOL DYYYHideAvatarButton = DYYYGetBool(@"DYYYHideAvatarButton");
	if (DYYYHideAvatarButton) {
		return @[];
	}
	return %orig;
}

- (void)setStoryRingsModelArray:(NSArray *)array {
	BOOL DYYYHideAvatarButton = DYYYGetBool(@"DYYYHideAvatarButton");
	if (DYYYHideAvatarButton) {
		%orig(@[]);
		return;
	}
	%orig;
}

%end

// 屏蔽挑战贴纸
%hook AWEInteractionHashtagStickerModel

- (id)hashtagInfo {
	BOOL DYYYHideChallengeStickers = DYYYGetBool(@"DYYYHideChallengeStickers");
	if (DYYYHideChallengeStickers) {
		return nil;
	}
	return %orig;
}

- (void)setHashtagInfo:(id)info {
	BOOL DYYYHideChallengeStickers = DYYYGetBool(@"DYYYHideChallengeStickers");
	if (DYYYHideChallengeStickers) {
		%orig(nil);
		return;
	}
	%orig;
}

- (id)hashtagId {
	BOOL DYYYHideChallengeStickers = DYYYGetBool(@"DYYYHideChallengeStickers");
	if (DYYYHideChallengeStickers) {
		return nil;
	}
	return %orig;
}

- (id)hashtagName {
	BOOL DYYYHideChallengeStickers = DYYYGetBool(@"DYYYHideChallengeStickers");
	if (DYYYHideChallengeStickers) {
		return nil;
	}
	return %orig;
}

%end

// 屏蔽互动贴纸
%hook AWEInteractionEditTagStickerModel

- (id)editTagInfo {
	if (DYYYGetBool(@"DYYYHideEditTag")) {
		return nil;
	}
	return %orig;
}

- (void)setEditTagInfo:(id)info {
	if (DYYYGetBool(@"DYYYHideEditTag")) {
		%orig(nil);
		return;
	}
	%orig;
}

%end


// 隐藏下面底部热点框
%hook AWEHotSpotListModel

- (BOOL)disableDisplay {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return YES;
	}
	return %orig;
}

- (BOOL)disableDisplayInner {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return YES;
	}
	return %orig;
}

- (NSString *)hotSpotTipTitleHeader {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @"";
	}
	return %orig;
}

- (NSString *)hotSpotTipTitle {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @"";
	}
	return %orig;
}

- (NSString *)hotSpotTipTitleFooter {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @"";
	}
	return %orig;
}

- (NSString *)hotInfoWord {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @"";
	}
	return %orig;
}

- (NSString *)i18NTipTitle {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @"";
	}
	return %orig;
}

- (NSString *)tipSchema {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return nil;
	}
	return %orig;
}

- (NSDictionary *)extraDictionary {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @{};
	}
	return %orig;
}

- (NSDictionary *)relativityExtra {
	BOOL DYYYHideHotspot = DYYYGetBool(@"DYYYHideHotspot");
	if (DYYYHideHotspot) {
		return @{};
	}
	return %orig;
}

%end

// 屏蔽精选标签
%hook AWETemplateStaticLabelInfoModel

- (NSArray *)containers {
	if (DYYYGetBool(@"DYYYHideTemplateLabel")) {
		return @[];
	}
	return %orig;
}

- (void)setContainers:(NSArray *)containers {
	if (DYYYGetBool(@"DYYYHideTemplateLabel")) {
		%orig(@[]);
		return;
	}
	%orig;
}

%end

// 隐藏好友推荐
%hook AFDFriendRecommendTagView

- (void)layoutSubviews {
	if (DYYYGetBool(@"DYYYHideFriendRecommend")) {
		self.hidden = YES;
		return;
	}
	%orig;
}

%end

// 屏蔽汽水音乐锚点 - hook AWERelatedMusicAnchorModel
%hook AWERelatedMusicAnchorModel

- (instancetype)init {
	BOOL DYYYHideQuqishuiting = DYYYGetBool(@"DYYYHideQuqishuiting");
	if (DYYYHideQuqishuiting) {
		return nil;
	}
	return %orig;
}

- (instancetype)initWithDictionary:(id)dict error:(NSError **)error {
	BOOL DYYYHideQuqishuiting = DYYYGetBool(@"DYYYHideQuqishuiting");
	if (DYYYHideQuqishuiting) {
		return nil;
	}
	return %orig;
}

%end

// 屏蔽汽水音乐 - 清空 commentTopBarInfo
%hook AWEMusicExtraModel

- (id)commentTopBarInfo {
	BOOL DYYYHideQuqishuiting = DYYYGetBool(@"DYYYHideQuqishuiting");
	if (DYYYHideQuqishuiting) {
		return nil;
	}
	return %orig;
}

- (void)setCommentTopBarInfo:(id)info {
	BOOL DYYYHideQuqishuiting = DYYYGetBool(@"DYYYHideQuqishuiting");
	if (DYYYHideQuqishuiting) {
		%orig(nil);
		return;
	}
	%orig;
}

%end


// 拦截开屏广告 - hook TTAdSplashModel，直接返回 nil
%hook TTAdSplashModel

+ (id)alloc {
	if (DYYYGetBool(@"DYYYNoAds")) {
		return nil;  // 直接返回 nil，阻止对象创建
	}
	return %orig;
}

%end

%hook AWEOriginalAdModel
- (instancetype)init {
	BOOL noAds = DYYYGetBool(@"DYYYNoAds");
	if (noAds) {
		return nil;  // 阻止创建，直接返回 nil
	}
	return %orig;
}

- (instancetype)initWithDictionary:(id)dict error:(NSError **)error {
	BOOL noAds = DYYYGetBool(@"DYYYNoAds");
	if (noAds) {
		return nil;  // 阻止创建，直接返回 nil
	}
	return %orig;
}
%end

// 屏蔽 AWEGeneralSearchModel 中的广告卡（搜索卡片、动态卡及其作品模型统一判定）
%hook AWEGeneralSearchModel
- (instancetype)initWithDictionary:(id)dict error:(NSError **)error {
	id orig = %orig;
	
	BOOL noAds = DYYYGetBool(@"DYYYNoAds");
	if (!noAds || !orig) {
		return orig;
	}
	
	if ([DYYYUtils isAdvertisementContainerModel:orig] || [DYYYUtils isAdvertisementRawData:dict]) {
		return nil;
	}
	
	return orig;
}
%end

// 去除启动视频广告
%hook AWEAwesomeSplashFeedCellOldAccessoryView

// 在方法入口处添加控制逻辑
- (id)ddExtraView {
	if (DYYYGetBool(@"DYYYNoAds")) {
		return NULL; // 返回空视图
	}

	// 正常模式调用原始方法
	return %orig;
}

%end

// 屏蔽青少年模式弹窗
%hook AWETeenModeAlertView
- (BOOL)show {
	if (DYYYGetBool(@"DYYYHideTeenMode")) {
		return NO;
	}
	return %orig;
}
%end

// 屏蔽青少年模式弹窗
%hook AWETeenModeSimpleAlertView
- (BOOL)show {
	if (DYYYGetBool(@"DYYYHideTeenMode")) {
		return NO;
	}
	return %orig;
}
%end













%hook AWEFeedCommentConfigModel
- (void)setCommentInputConfigText:(NSString *)text {
    NSString *customText = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYCommentContent"];
    if (customText && customText.length > 0) {
        text = customText;
    }
    %orig(text);
}
%end

%hook AWEAwemeStatusModel
- (void)setListenVideoStatus:(NSInteger)status {
    if (status == 1 && DYYYGetBool(@"DYYYEnableBackgroundListen")) {
        status = 2;
    }
    %orig(status);
}
%end

%hook MTKView

- (void)layoutSubviews {
    %orig;
    DYYYDisableExtendedRangeForLayer(self.layer);
    UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
    Class playVCClass = NSClassFromString(@"AWEPlayVideoViewController");
    if (vc && playVCClass && [vc isKindOfClass:playVCClass]) {
        NSString *colorHex = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYVideoBGColor"];
        if (colorHex && colorHex.length > 0) {
            CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
            UIColor *customColor = [DYYYUtils colorFromSchemeHexString:colorHex targetWidth:screenWidth];
            if (customColor)
                self.backgroundColor = customColor;
        }
    }
}

%end

%hook AWEPlayInteractionUserAvatarView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideAvatarButton")) {
        DYYYHideAvatarVisualForSelector(self, NSSelectorFromString(@"userAvatarView"));
        DYYYApplyAvatarSurroundingSettingsForOwner(self);
    }

    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)didMoveToWindow {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)didMoveToSuperview {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)updateRightContainerElement {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)p_resetFollowAnimation {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)playFollowAnimation:(id)completion {
    %orig(completion);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)playUnFollowAnimation {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)changeSendMessageViewWithFlag:(BOOL)flag {
    %orig(flag);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}
%end

%hook AWEPlayInteractionUserAvatarFollowPromptController
- (void)onFollowViewClicked:(UITapGestureRecognizer *)gesture {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }

    if (DYYYGetBool(@"DYYYFollowTips")) {
        AWEPlayInteractionUserAvatarContext *context = nil;
        if ([self respondsToSelector:@selector(userAvatarContext)]) {
            context = [self valueForKey:@"userAvatarContext"];
        }

        AWEUserModel *author = context.model.author;
        NSString *nickname = @"";
        NSString *signature = @"";
        NSString *avatarURL = @"";

        if (author) {
            if ([author respondsToSelector:@selector(nickname)]) {
                nickname = [author valueForKey:@"nickname"] ?: @"";
            }

            if ([author respondsToSelector:@selector(signature)]) {
                signature = [author valueForKey:@"signature"] ?: @"";
            }

            if ([author respondsToSelector:@selector(avatarThumb)]) {
                AWEURLModel *avatarThumb = [author valueForKey:@"avatarThumb"];
                if (avatarThumb && avatarThumb.originURLList.count > 0) {
                    avatarURL = avatarThumb.originURLList.firstObject;
                }
            }
        }

        NSMutableString *messageContent = [NSMutableString string];
        if (signature.length > 0) {
            [messageContent appendFormat:@"%@", signature];
        }

        NSString *title = nickname.length > 0 ? nickname : @"关注确认";

        [DYYYBottomAlertView showAlertWithTitle:title
                                        message:messageContent
                                      avatarURL:avatarURL
                               cancelButtonText:@"取消"
                              confirmButtonText:@"关注"
                                   cancelAction:nil
                                    closeAction:nil
                                  confirmAction:^{
                                    %orig(gesture);
                                  }];
    } else {
        %orig;
    }
}

- (void)onUnFollowViewClicked:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }
    %orig(arg1);
}

- (void)followPromptViewClicked:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }
    %orig(arg1);
}

- (void)layoutElementView {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (BOOL)shouldShowFollowAddWithModel:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return NO;
    }
    return %orig(arg1);
}

- (BOOL)shouldShowSpecialFollowWithModel:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return NO;
    }
    return %orig(arg1);
}

- (void)showFollowAddView:(BOOL)show {
    %orig(show);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_willDisplay {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_viewDidAppear {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)updateFollowStatus {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)followStatusChanged:(id)arg1 {
    %orig(arg1);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)playFollowAnimation {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)playFollowAnimation:(id)completion {
    %orig(completion);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)playUnFollowAnimation {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)_ensureStaticFollowAnimationView {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}
%end

%hook AWEPlayInteractionUserAvatarMainBusinessController
- (void)layoutElementView {
    %orig;
    if (DYYYGetBool(@"DYYYHideAvatarButton")) {
        DYYYHideAvatarVisualForSelector(self, NSSelectorFromString(@"avatarPicView"));
        id context = DYYYAvatarObjectForSelector(self, NSSelectorFromString(@"userAvatarContext"));
        DYYYHideAvatarVisualForSelector(context, NSSelectorFromString(@"avatarPicView"));
        DYYYApplyAvatarSurroundingSettingsForOwner(self);
    }
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}
%end

%hook AWEPlayInteractionUserAvatarOptElementElement
- (void)layoutElementView {
    %orig;
    if (DYYYGetBool(@"DYYYHideAvatarButton")) {
        id context = DYYYAvatarObjectForSelector(self, NSSelectorFromString(@"userAvatarContext"));
        DYYYHideAvatarVisualForSelector(context, NSSelectorFromString(@"avatarPicView"));
        DYYYApplyAvatarSurroundingSettingsForOwner(self);
    }
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_willDisplay {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_viewDidAppear {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)setAppear:(BOOL)appear {
    %orig(appear);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}
%end

%hook AWEPlayInteractionUserAvatarStoryController
- (void)layoutElementView {
    %orig;
    DYYYApplyAvatarSurroundingSettingsForOwner(self);
}

- (void)showStory25RingView {
    %orig;
    DYYYApplyAvatarSurroundingSettingsForOwner(self);
}
%end

%hook AWEPlayInteractionUserAvatarDecorationController
- (void)layoutElementView {
    %orig;
    DYYYApplyAvatarSurroundingSettingsForOwner(self);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_willDisplay {
    %orig;
    DYYYApplyAvatarSurroundingSettingsForOwner(self);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)setDecorationStyle:(long long)style {
    %orig(style);
    DYYYApplyAvatarSurroundingSettingsForOwner(self);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}
%end

%hook AWEPlayInteractionUserAvatarSendMessageController
- (void)controllerViewDidLayout {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)controllerStartConfigAvatarView:(id)view {
    %orig(view);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(view);
}

- (void)controllerWillDisplay {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)controllerPlay {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)controllerReset {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)updateSendMessageView:(BOOL)show {
    %orig(show);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)p_updateSendMessageView:(BOOL)show {
    %orig(show);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)p_showSendMessageView:(id)view shouldShowSendMessageView:(BOOL)show animated:(BOOL)animated completion:(id)completion {
    %orig(view, show, animated, completion);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(view);
}

- (BOOL)shouldShowSendMessageView {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return NO;
    }
    return %orig;
}

- (BOOL)shouldShowSendMessageGuideAnimation {
    if (DYYYAvatarFollowOptionsEnabled()) {
        return NO;
    }
    return %orig;
}

- (void)playSendMessageGuideAnimationIfNeeded {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)onSendMessageViewClicked:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }
    %orig(arg1);
}
%end

%hook AWEPlayInteractionUserAvatarSendMsgController
- (void)layoutElementView {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_willDisplay {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_viewDidDisappear {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)play {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)reset {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)changeSendMessageViewWithFlag:(BOOL)flag {
    %orig(flag);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)showSendMessageView:(id)view show:(BOOL)show animated:(BOOL)animated completion:(id)completion {
    %orig(view, show, animated, completion);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(view);
}

- (void)showSendMessageViewWithAnimation:(BOOL)animated {
    %orig(animated);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (BOOL)shouldShowSendMessageView:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return NO;
    }
    return %orig(arg1);
}

- (BOOL)shouldShowSendMessageGuideAnimation {
    if (DYYYAvatarFollowOptionsEnabled()) {
        return NO;
    }
    return %orig;
}

- (void)updateSendMsgWithFollowShow:(BOOL)show animation:(BOOL)animated {
    %orig(show, animated);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)handleAvatarFollowStatusChange:(id)arg1 {
    %orig(arg1);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)playSendMessageGuideAnimationIfNeeded {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)onSendMessageViewClicked:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }
    %orig(arg1);
}
%end

%hook AWEPlayInteractionUserAvatarEnterStoreController
- (void)layoutElementView {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_willDisplay {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)viewController_viewDidAppear {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)play {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)reset {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)showEnterStore {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)hideEnterStore {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (BOOL)shouldShowEnterStoreView {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return NO;
    }
    return %orig;
}

- (BOOL)shouldShowEnterStoreGuideAnimation {
    if (DYYYAvatarFollowOptionsEnabled()) {
        return NO;
    }
    return %orig;
}

- (void)playEnterStoreGuideAnimationIfNeeded {
    if (DYYYAvatarFollowOptionsEnabled()) {
        DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
        return;
    }
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)handleAvatarFollowStatusChange:(id)arg1 {
    %orig(arg1);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)onEnterStoreViewClicked:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }
    %orig(arg1);
}
%end

%hook AWEPlayInteractionUserAvatarAdLinkController
- (void)layoutElementView {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)reset {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)updateCommerceHotSplashLinkIconImageIfNeeded:(id)arg1 {
    %orig(arg1);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)onLinkIconContainerViewClicked:(id)arg1 {
    if (DYYYGetBool(@"DYYYHideFollowPromptView")) {
        return;
    }
    %orig(arg1);
}
%end

%hook AWEPlayInteractionViewController

- (void)performCommentAction {
    %orig;
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)setIsCommentVCShowing:(BOOL)showing {
    %orig(showing);
    DYYYApplyAvatarFollowPromptSettingsWithRetry(self);
}

- (void)onPlayer:(id)arg0 didDoubleClick:(id)arg1 {
    BOOL isPopupEnabled = DYYYGetBool(@"DYYYEnableDoubleTapMenu");
    BOOL isDirectCommentEnabled = DYYYGetBool(@"DYYYEnableDoubleOpenComment");

    // 直接打开评论区的情况
    if (isDirectCommentEnabled) {
        [self performCommentAction];
        return;
    }

    if (isPopupEnabled) {
        AWEAwemeModel *awemeModel = nil;

        awemeModel = [self performSelector:@selector(awemeModel)];

        AWEVideoModel *videoModel = awemeModel.video;
        AWEMusicModel *musicModel = awemeModel.music;
        NSURL *audioURL = nil;
        if (musicModel && musicModel.playURL && musicModel.playURL.originURLList.count > 0) {
            audioURL = [NSURL URLWithString:musicModel.playURL.originURLList.firstObject];
        }

        // 确定内容类型（视频或图片）
        BOOL isImageContent = (awemeModel.awemeType == 68);
        // 判断是否为新版实况照片
        BOOL isNewLivePhoto = (awemeModel.video && awemeModel.animatedImageVideoInfo != nil);
        NSString *downloadTitle;

        if (isImageContent) {
            AWEImageAlbumImageModel *currentImageModel = nil;
            if (awemeModel.currentImageIndex > 0 && awemeModel.currentImageIndex <= awemeModel.albumImages.count) {
                currentImageModel = awemeModel.albumImages[awemeModel.currentImageIndex - 1];
            } else {
                currentImageModel = awemeModel.albumImages.firstObject;
            }

            if (awemeModel.albumImages.count > 1) {
                downloadTitle = (currentImageModel.clipVideo != nil || awemeModel.isLivePhoto) ? @"保存当前实况" : @"保存当前图片";
            } else {
                downloadTitle = (currentImageModel.clipVideo != nil || awemeModel.isLivePhoto) ? @"保存实况" : @"保存图片";
            }
        } else if (isNewLivePhoto) {
            downloadTitle = @"保存实况";
        } else {
            downloadTitle = @"保存视频";
        }

        AWEUserActionSheetView *actionSheet = [[NSClassFromString(@"AWEUserActionSheetView") alloc] init];
        NSMutableArray *actions = [NSMutableArray array];

        // 添加下载选项
        if (DYYYGetBool(@"DYYYDoubleTapDownload") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapDownload"]) {

            AWEUserSheetAction *downloadAction = [NSClassFromString(@"AWEUserSheetAction")
                actionWithTitle:downloadTitle
                        imgName:nil
                        handler:^{
                          if (isImageContent) {
                              // 图片内容
                              AWEImageAlbumImageModel *currentImageModel = nil;
                              if (awemeModel.currentImageIndex > 0 && awemeModel.currentImageIndex <= awemeModel.albumImages.count) {
                                  currentImageModel = awemeModel.albumImages[awemeModel.currentImageIndex - 1];
                              } else {
                                  currentImageModel = awemeModel.albumImages.firstObject;
                              }

                              // 查找非.image后缀的URL
                              NSURL *downloadURL = nil;
                              for (NSString *urlString in currentImageModel.urlList) {
                                  NSURL *url = [NSURL URLWithString:urlString];
                                  NSString *pathExtension = [url.path.lowercaseString pathExtension];
                                  if (![pathExtension isEqualToString:@"image"]) {
                                      downloadURL = url;
                                      break;
                                  }
                              }

                              if (currentImageModel.clipVideo != nil) {
                                  NSURL *videoURL = [currentImageModel.clipVideo.playURL getDYYYSrcURLDownload];
                                  [DYYYManager downloadLivePhoto:downloadURL
                                                        videoURL:videoURL
                                                      completion:^{
                                                      }];
                              } else if (currentImageModel && currentImageModel.urlList.count > 0) {
                                  if (downloadURL) {
                                      [DYYYManager downloadMedia:downloadURL
                                                       mediaType:MediaTypeImage
                                                           audio:nil
                                                      completion:^(BOOL success) {
                                                        if (success) {
                                                        } else {
                                                            [DYYYUtils showToast:@"图片保存已取消"];
                                                        }
                                                      }];
                                  } else {
                                      [DYYYUtils showToast:@"没有找到合适格式的图片"];
                                  }
                              }
                          } else if (isNewLivePhoto) {
                              // 新版实况照片
                              // 使用封面URL作为图片URL
                              NSURL *imageURL = nil;
                              if (videoModel.coverURL && videoModel.coverURL.originURLList.count > 0) {
                                  imageURL = [NSURL URLWithString:videoModel.coverURL.originURLList.firstObject];
                              }

                              // 视频URL从视频模型获取
                              NSURL *videoURL = nil;
                              if (videoModel && videoModel.playURL && videoModel.playURL.originURLList.count > 0) {
                                  videoURL = [NSURL URLWithString:videoModel.playURL.originURLList.firstObject];
                              } else if (videoModel && videoModel.h264URL && videoModel.h264URL.originURLList.count > 0) {
                                  videoURL = [NSURL URLWithString:videoModel.h264URL.originURLList.firstObject];
                              }

                              // 下载实况照片
                              if (imageURL && videoURL) {
                                  [DYYYManager downloadLivePhoto:imageURL
                                                        videoURL:videoURL
                                                      completion:^{
                                                      }];
                              }
                          } else {
                              // 【v99】把 originURLList 的全部 CDN 候选一起传下去，首个失败自动换下一个
                              NSArray *videoCandidates = nil;
                              if (videoModel.h264URL.originURLList.count > 0) {
                                  videoCandidates = [DYYYManager candidateURLsFromList:videoModel.h264URL.originURLList];
                              }
                              if (videoCandidates.count > 0) {
                                  [DYYYManager downloadMediaFromURLs:videoCandidates
                                                           mediaType:MediaTypeVideo
                                                               audio:audioURL
                                                          completion:^(BOOL success){
                                                          }];
                              }
                          }
                        }];
            [actions addObject:downloadAction];

            // 如果是图集，添加下载所有图片选项
            if (isImageContent && awemeModel.albumImages.count > 1) {
                // 检查是否有实况照片
                BOOL hasLivePhoto = NO;
                for (AWEImageAlbumImageModel *imageModel in awemeModel.albumImages) {
                    if (imageModel.clipVideo != nil) {
                        hasLivePhoto = YES;
                        break;
                    }
                }

                NSString *actionTitle = hasLivePhoto ? @"保存所有实况" : @"保存所有图片";

                AWEUserSheetAction *downloadAllAction = [NSClassFromString(@"AWEUserSheetAction")
                    actionWithTitle:actionTitle
                            imgName:nil
                            handler:^{
                              NSMutableArray *imageURLs = [NSMutableArray array];
                              NSMutableArray *livePhotos = [NSMutableArray array];

                              for (AWEImageAlbumImageModel *imageModel in awemeModel.albumImages) {
                                  if (imageModel.urlList.count > 0) {
                                      // 查找非.image后缀的URL
                                      NSURL *downloadURL = nil;
                                      for (NSString *urlString in imageModel.urlList) {
                                          NSURL *url = [NSURL URLWithString:urlString];
                                          NSString *pathExtension = [url.path.lowercaseString pathExtension];
                                          if (![pathExtension isEqualToString:@"image"]) {
                                              downloadURL = url;
                                              break;
                                          }
                                      }

                                      if (!downloadURL && imageModel.urlList.count > 0) {
                                          downloadURL = [NSURL URLWithString:imageModel.urlList.firstObject];
                                      }

                                      // 检查是否是实况照片
                                      if (imageModel.clipVideo != nil) {
                                          NSURL *videoURL = [imageModel.clipVideo.playURL getDYYYSrcURLDownload];
                                          [livePhotos addObject:@{@"imageURL" : downloadURL.absoluteString, @"videoURL" : videoURL.absoluteString}];
                                      } else {
                                          [imageURLs addObject:downloadURL.absoluteString];
                                      }
                                  }
                              }

                              // 分别处理普通图片和实况照片
                              if (livePhotos.count > 0) {
                                  [DYYYManager downloadAllLivePhotos:livePhotos];
                              }

                              if (imageURLs.count > 0) {
                                  [DYYYManager downloadAllImages:imageURLs];
                              }

                              if (livePhotos.count == 0 && imageURLs.count == 0) {
                                  [DYYYUtils showToast:@"没有找到合适格式的图片"];
                              }
                            }];
                [actions addObject:downloadAllAction];
            }
        }

        // 添加下载音频选项
        if (DYYYGetBool(@"DYYYDoubleTapDownloadAudio") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapDownloadAudio"]) {

            AWEUserSheetAction *downloadAudioAction = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"保存音频"
                                                                                                        imgName:nil
                                                                                                        handler:^{
                                                                                                          if (musicModel && musicModel.playURL && musicModel.playURL.originURLList.count > 0) {
                                                                                                              NSURL *url = [NSURL URLWithString:musicModel.playURL.originURLList.firstObject];
                                                                                                              [DYYYManager downloadMedia:url mediaType:MediaTypeAudio audio:nil completion:nil];
                                                                                                          }
                                                                                                        }];
            [actions addObject:downloadAudioAction];
        }

        // 添加接口保存选项
        if (DYYYGetBool(@"DYYYDoubleInterfaceDownload")) {
            NSString *apiKey = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYInterfaceDownload"];
            if (apiKey.length > 0) {
                AWEUserSheetAction *apiDownloadAction = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"接口保存"
                                                                                                          imgName:nil
                                                                                                          handler:^{
                                                                                                            NSString *shareLink = [awemeModel valueForKey:@"shareURL"];
                                                                                                            if (shareLink.length == 0) {
                                                                                                                [DYYYUtils showToast:@"无法获取分享链接"];
                                                                                                                return;
                                                                                                            }

                                                                                                            // 使用封装的方法进行解析下载
                                                                                                            [DYYYManager parseAndDownloadVideoWithShareLink:shareLink apiKey:apiKey];
                                                                                                          }];
                [actions addObject:apiDownloadAction];
            }
        }

        // 添加制作视频功能
        if (DYYYGetBool(@"DYYYDoubleCreateVideo") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleCreateVideo"]) {
            if (isImageContent) {
                AWEUserSheetAction *createVideoAction = [NSClassFromString(@"AWEUserSheetAction")
                    actionWithTitle:@"制作视频"
                            imgName:nil
                            handler:^{
                              // 收集普通图片URL
                              NSMutableArray *imageURLs = [NSMutableArray array];
                              // 收集实况照片信息（图片URL+视频URL）
                              NSMutableArray *livePhotos = [NSMutableArray array];

                              // 获取背景音乐URL
                              NSString *bgmURL = nil;
                              if (musicModel && musicModel.playURL && musicModel.playURL.originURLList.count > 0) {
                                  bgmURL = musicModel.playURL.originURLList.firstObject;
                              }

                              // 处理所有图片和实况
                              for (AWEImageAlbumImageModel *imageModel in awemeModel.albumImages) {
                                  if (imageModel.urlList.count > 0) {
                                      // 查找非.image后缀的URL
                                      NSString *bestURL = nil;
                                      for (NSString *urlString in imageModel.urlList) {
                                          NSURL *url = [NSURL URLWithString:urlString];
                                          NSString *pathExtension = [url.path.lowercaseString pathExtension];
                                          if (![pathExtension isEqualToString:@"image"]) {
                                              bestURL = urlString;
                                              break;
                                          }
                                      }

                                      if (!bestURL && imageModel.urlList.count > 0) {
                                          bestURL = imageModel.urlList.firstObject;
                                      }

                                      // 如果是实况照片，需要收集图片和视频URL
                                      if (imageModel.clipVideo != nil) {
                                          NSURL *videoURL = [imageModel.clipVideo.playURL getDYYYSrcURLDownload];
                                          if (videoURL) {
                                              [livePhotos addObject:@{@"imageURL" : bestURL, @"videoURL" : videoURL.absoluteString}];
                                          }
                                      } else {
                                          // 普通图片
                                          [imageURLs addObject:bestURL];
                                      }
                                  }
                              }

                              // 调用视频创建API
                              [DYYYManager createVideoFromMedia:imageURLs
                                  livePhotos:livePhotos
                                  bgmURL:bgmURL
                                  progress:^(NSInteger current, NSInteger total, NSString *status) {
                                  }
                                  completion:^(BOOL success, NSString *message) {
                                    if (success) {
                                    } else {
                                        [DYYYUtils showToast:[NSString stringWithFormat:@"视频制作失败: %@", message]];
                                    }
                                  }];
                            }];
                [actions addObject:createVideoAction];
            }
        }

        // 添加复制文案选项
        if (DYYYGetBool(@"DYYYDoubleTapCopyDesc") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapCopyDesc"]) {

            AWEUserSheetAction *copyTextAction = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"复制文案"
                                                                                                   imgName:nil
                                                                                                   handler:^{
                                                                                                     NSString *descText = [awemeModel valueForKey:@"descriptionString"];
                                                                                                     [[UIPasteboard generalPasteboard] setString:descText];
                                                                                                     [DYYYToast showSuccessToastWithMessage:@"文案已复制"];
                                                                                                   }];
            [actions addObject:copyTextAction];
        }

        // 添加打开评论区选项
        if (DYYYGetBool(@"DYYYDoubleTapComment") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapComment"]) {

            AWEUserSheetAction *openCommentAction = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"打开评论"
                                                                                                      imgName:nil
                                                                                                      handler:^{
                                                                                                        [self performCommentAction];
                                                                                                      }];
            [actions addObject:openCommentAction];
        }

        // 添加分享选项
        if (DYYYGetBool(@"DYYYDoubleTapshowSharePanel") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapshowSharePanel"]) {

            AWEUserSheetAction *showSharePanel = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"分享视频"
                                                                                                   imgName:nil
                                                                                                   handler:^{
                                                                                                     [self showSharePanel];
                                                                                                   }];
            [actions addObject:showSharePanel];
        }

        // 添加点赞视频选项
        if (DYYYGetBool(@"DYYYDoubleTapLike") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapLike"]) {

            AWEUserSheetAction *likeAction = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"点赞视频"
                                                                                               imgName:nil
                                                                                               handler:^{
                                                                                                 [self performLikeAction];
                                                                                               }];
            [actions addObject:likeAction];
        }

        // 添加长按面板
        if (DYYYGetBool(@"DYYYDoubleTapshowDislikeOnVideo") || ![[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYDoubleTapshowDislikeOnVideo"]) {

            AWEUserSheetAction *showDislikeOnVideo = [NSClassFromString(@"AWEUserSheetAction") actionWithTitle:@"长按面板"
                                                                                                       imgName:nil
                                                                                                       handler:^{
                                                                                                         [self showDislikeOnVideo];
                                                                                                       }];
            [actions addObject:showDislikeOnVideo];
        }

        // 显示操作表
        [actionSheet setActions:actions];
        [actionSheet show];

        return;
    }

    // 默认行为
    %orig;
}

%end

%hook AFDPrivacyHalfScreenViewController

%new
- (void)updateDarkModeAppearance {
    BOOL isDarkMode = [DYYYUtils isDarkMode];

    UIView *contentView = self.view.subviews.count > 1 ? self.view.subviews[1] : nil;
    if (contentView) {
        if (isDarkMode) {
            contentView.backgroundColor = [UIColor colorWithRed:0.13 green:0.13 blue:0.13 alpha:1.0];
        } else {
            contentView.backgroundColor = [UIColor whiteColor];
        }
    }

    // 修改标题文本颜色
    if (self.titleLabel) {
        if (isDarkMode) {
            self.titleLabel.textColor = [UIColor whiteColor];
        } else {
            self.titleLabel.textColor = [UIColor blackColor];
        }
    }

    // 修改内容文本颜色
    if (self.contentLabel) {
        if (isDarkMode) {
            self.contentLabel.textColor = [UIColor lightGrayColor];
        } else {
            self.contentLabel.textColor = [UIColor darkGrayColor];
        }
    }

    // 修改左侧按钮颜色和文字颜色
    if (self.leftCancelButton) {
        if (isDarkMode) {
            [self.leftCancelButton setBackgroundColor:[UIColor colorWithRed:0.25 green:0.25 blue:0.25 alpha:1.0]]; // 暗色模式按钮背景色
            [self.leftCancelButton setTitleColor:[UIColor lightGrayColor] forState:UIControlStateNormal];          // 暗色模式文字颜色
        } else {
            [self.leftCancelButton setBackgroundColor:[UIColor colorWithRed:0.9 green:0.9 blue:0.9 alpha:1.0]]; // 默认按钮背景色
            [self.leftCancelButton setTitleColor:[UIColor darkTextColor] forState:UIControlStateNormal];        // 默认文字颜色
        }
    }
}

- (void)viewDidLoad {
    %orig;
    [self updateDarkModeAppearance];
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    [self updateDarkModeAppearance];
}

- (void)configWithImageView:(UIImageView *)imageView
                  lockImage:(UIImage *)lockImage
           defaultLockState:(BOOL)defaultLockState
             titleLabelText:(NSString *)titleText
           contentLabelText:(NSString *)contentText
       leftCancelButtonText:(NSString *)leftButtonText
     rightConfirmButtonText:(NSString *)rightButtonText
       rightBtnClickedBlock:(void (^)(void))rightBtnBlock
     leftButtonClickedBlock:(void (^)(void))leftBtnBlock {

    %orig;
    [self updateDarkModeAppearance];
}

%end

%hook UITextField

- (void)willMoveToWindow:(UIWindow *)newWindow {
    %orig;

    if (newWindow) {
        BOOL isDarkMode = [DYYYUtils isDarkMode];
        self.keyboardAppearance = isDarkMode ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
    }
}

- (BOOL)becomeFirstResponder {
    BOOL isDarkMode = [DYYYUtils isDarkMode];
    self.keyboardAppearance = isDarkMode ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
    return %orig;
}

%end

%hook UITextView

- (void)willMoveToWindow:(UIWindow *)newWindow {
    %orig;

    if (newWindow) {
        BOOL isDarkMode = [DYYYUtils isDarkMode];
        self.keyboardAppearance = isDarkMode ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
    }
}

- (BOOL)becomeFirstResponder {
    BOOL isDarkMode = [DYYYUtils isDarkMode];
    self.keyboardAppearance = isDarkMode ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
    return %orig;
}

%end

// 底栏高度
%hook AWENormalModeTabBarPlusButton

- (void)setHidden:(BOOL)hidden {
    BOOL hidePlus = DYYYGetBool(@"DYYYHidePlusButton");
    %orig(hidePlus ? YES : hidden);

    if (hidePlus) {
        self.userInteractionEnabled = NO;
    }
}

- (void)didMoveToWindow {
    %orig;

    if (self.window && DYYYGetBool(@"DYYYHidePlusButton")) {
        self.userInteractionEnabled = NO;
        self.hidden = YES;
    }
}

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHidePlusButton")) {
        self.userInteractionEnabled = NO;
        self.hidden = YES;
    }
}

%end

%hook AWENormalModeTabBar

static Class barBackgroundClass = nil;
static Class generalButtonClass = nil;
static Class plusContainerButtonClass = nil;
static Class plusButtonClass = nil;
static Class plusInnerButtonClass = nil;
static Class tabBarButtonClass = nil;

+ (void)initialize {
    if (self == [%c(AWENormalModeTabBar) class]) {
        barBackgroundClass = NSClassFromString(@"_UIBarBackground");
        generalButtonClass = %c(AWENormalModeTabBarGeneralButton);
        plusContainerButtonClass = %c(AWENormalModeTabBarPlusButton);
        plusButtonClass = %c(AWENormalModeTabBarGeneralPlusButton);
        plusInnerButtonClass = %c(AWENormalModeTabBarGeneralPlusInnerButton);
        tabBarButtonClass = %c(UITabBarButton);
    }
}

%new
- (void)initializeOriginalTabBarHeight {
    if (originalTabBarHeight != kInvalidHeight) {
        if (gCurrentTabBarHeight == kInvalidHeight) {
            gCurrentTabBarHeight = originalTabBarHeight;
        }
        DYYYLog(@"[DYYY] initializeOriginalTabBarHeight: Skipped! originalTabBarHeight already initialized as %.1f.", originalTabBarHeight);
        return;
    }

    UIWindow *targetWindow = self.window ?: [DYYYUtils getActiveWindow];
    if (self.frame.size.height >= 30) {
        originalTabBarHeight = self.frame.size.height;
        DYYYLog(@"[DYYY] initializeOriginalTabBarHeight: Success! originalTabBarHeight set to %.1f (from self.frame.size.height)", originalTabBarHeight);
    } else if (targetWindow) {
        CGFloat bottomInset = targetWindow.safeAreaInsets.bottom;
        originalTabBarHeight = 49 + bottomInset;
        DYYYLog(@"[DYYY] initializeOriginalTabBarHeight: Success! originalTabBarHeight set to %.1f (fallback calculation: 49.0 + %.1f)", originalTabBarHeight, bottomInset);
    } else {
        DYYYLog(@"[DYYY] initializeOriginalTabBarHeight: Failed! No window available.");
    }
    if (originalTabBarHeight != kInvalidHeight) {
        gCurrentTabBarHeight = originalTabBarHeight;
        DYYYLog(@"[DYYY] initializeOriginalTabBarHeight: gCurrentTabBarHeight synced to %.1f.", gCurrentTabBarHeight);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self initializeOriginalTabBarHeight];
    }
}

- (void)layoutSubviews {
    %orig;

    if (originalTabBarHeight == kInvalidHeight) {
        DYYYLog(@"[DYYY] layoutSubviews: Fallback! originalTabBarHeight initialization triggered.");
        [self initializeOriginalTabBarHeight];
    }

    if (gCurrentTabBarHeight == kInvalidHeight) {
        gCurrentTabBarHeight = originalTabBarHeight;
        DYYYLog(@"[DYYY] layoutSubviews: gCurrentTabBarHeight fallback synced to %.1f.", gCurrentTabBarHeight);
    }

    BOOL hideShop = DYYYGetBool(@"DYYYHideShopButton");
    BOOL hideMsg = DYYYGetBool(@"DYYYHideMessageButton");
    BOOL hideFri = DYYYGetBool(@"DYYYHideFriendsButton");
    BOOL hideMe = DYYYGetBool(@"DYYYHideMyButton");
    BOOL hidePlus = DYYYGetBool(@"DYYYHidePlusButton");
    BOOL isPad = (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad);

    NSMutableArray *visibleButtons = [NSMutableArray array];
    UIView *ipadContainerView = nil;

    for (UIView *subview in self.subviews) {
        if ([subview isKindOfClass:generalButtonClass] || [subview isKindOfClass:plusContainerButtonClass] || [subview isKindOfClass:plusButtonClass] ||
            [subview isKindOfClass:plusInnerButtonClass]) {
            NSString *label = subview.accessibilityLabel;
            BOOL isPlusButton = [subview isKindOfClass:plusContainerButtonClass] || [subview isKindOfClass:plusButtonClass] || [subview isKindOfClass:plusInnerButtonClass] ||
                                [label isEqualToString:@"拍摄"];
            BOOL shouldHide = (isPlusButton && hidePlus) || ([label containsString:@"商城"] && hideShop) || ([label containsString:@"消息"] && hideMsg) || ([label containsString:@"朋友"] && hideFri) ||
                              ([label isEqualToString:@"我"] && hideMe);

            subview.userInteractionEnabled = !shouldHide;
            subview.hidden = shouldHide;

            if (!shouldHide) {
                [visibleButtons addObject:subview];
            }
        } else if ([subview isKindOfClass:tabBarButtonClass]) {
            subview.userInteractionEnabled = NO;
            subview.hidden = YES;
        } else if (isPad && !ipadContainerView && [subview isMemberOfClass:UIView.class] && fabs(subview.frame.size.width - self.bounds.size.width) > 0.1) {
            ipadContainerView = subview;
        }
    }

    [visibleButtons sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
      return [@(a.frame.origin.x) compare:@(b.frame.origin.x)];
    }];

    CGFloat offsetX, totalWidth;
    if (ipadContainerView) {
        offsetX = ipadContainerView.frame.origin.x;
        totalWidth = ipadContainerView.bounds.size.width;
    } else {
        offsetX = 0;
        totalWidth = self.bounds.size.width;
    }
    CGFloat buttonWidth = (visibleButtons.count > 0) ? (totalWidth / visibleButtons.count) : 0;

    // 均匀布局按钮
    for (NSInteger i = 0; i < visibleButtons.count; i++) {
        UIView *button = visibleButtons[i];
        button.frame = CGRectMake(offsetX + i * buttonWidth, button.frame.origin.y, buttonWidth, button.frame.size.height);
    }

    // 禁用首页刷新功能
    if (DYYYGetBool(@"DYYYDisableHomeRefresh")) {
        for (UIView *subview in self.subviews) {
            if ([subview isKindOfClass:generalButtonClass]) {
                AWENormalModeTabBarGeneralButton *button = (AWENormalModeTabBarGeneralButton *)subview;
                if ([button.accessibilityLabel isEqualToString:@"首页"]) {
                    // status == 2 表示选中状态
                    button.userInteractionEnabled = (button.status != 2);
                }
            }
        }
    }

    // 背景和分隔线处理
    BOOL hideBottomBg = DYYYGetBool(@"DYYYHideBottomBg");
    BOOL enableFullScreen = DYYYGetBool(@"DYYYEnableFullScreen");

    if (hideBottomBg || enableFullScreen) {
        if (self.skinContainerView) {
            self.skinContainerView.hidden = YES;
        }

        BOOL isHomeSelected = NO;
        BOOL isFriendsSelected = NO;

        if (enableFullScreen && !hideBottomBg) {
            for (UIView *subview in self.subviews) {
                if ([subview isKindOfClass:generalButtonClass]) {
                    AWENormalModeTabBarGeneralButton *button = (AWENormalModeTabBarGeneralButton *)subview;
                    if (button.status == 2) {
                        if ([button.accessibilityLabel isEqualToString:@"首页"])
                            isHomeSelected = YES;
                        else if ([button.accessibilityLabel containsString:@"朋友"])
                            isFriendsSelected = YES;
                    }
                }
            }
        }

        BOOL hideFriendsButton = DYYYGetBool(@"DYYYHideFriendsButton");
        BOOL shouldHideBackgrounds = hideBottomBg || (enableFullScreen && (isHomeSelected || (isFriendsSelected && !hideFriendsButton)));

        // 单次遍历处理所有背景和分割线
        for (UIView *subview in self.subviews) {
            // 跳过底栏按钮
            if ([subview isKindOfClass:generalButtonClass] || [subview isKindOfClass:plusContainerButtonClass] || [subview isKindOfClass:plusButtonClass] ||
                [subview isKindOfClass:plusInnerButtonClass]) {
                continue;
            }
            // 隐藏底栏背景
            if ([subview isKindOfClass:barBackgroundClass] || ([subview isMemberOfClass:[UIView class]] && originalTabBarHeight > 0 && fabs(subview.frame.size.height - gCurrentTabBarHeight) < 0.1)) {
                subview.hidden = shouldHideBackgrounds;
            }
            // 隐藏细分割线
            if (subview.frame.size.height > 0 && subview.frame.size.height < 1 && subview.frame.size.width > 300) {
                subview.hidden = enableFullScreen;
            }
        }
    } else {
        if (self.skinContainerView) {
            self.skinContainerView.hidden = NO;
        }

        for (UIView *subview in self.subviews) {
            if ([subview isKindOfClass:barBackgroundClass] || [subview isMemberOfClass:[UIView class]]) {
                subview.hidden = NO;
            }
        }
    }
}

- (void)setHidden:(BOOL)hidden {
    %orig(hidden);

    BOOL disableHomeRefresh = DYYYGetBool(@"DYYYDisableHomeRefresh");
    BOOL enableFullScreen = DYYYGetBool(@"DYYYEnableFullScreen");
    BOOL hideBottomBg = DYYYGetBool(@"DYYYHideBottomBg");
    BOOL hideFriendsButton = DYYYGetBool(@"DYYYHideFriendsButton");

    BOOL isHomeSelected = NO;
    BOOL isFriendsSelected = NO;

    for (UIView *subview in self.subviews) {
        if ([subview isKindOfClass:generalButtonClass]) {
            AWENormalModeTabBarGeneralButton *button = (AWENormalModeTabBarGeneralButton *)subview;

            // 禁用首页刷新功能
            if (disableHomeRefresh && [button.accessibilityLabel isEqualToString:@"首页"]) {
                button.userInteractionEnabled = (button.status != 2);
            }

            // 检查当前选中的页
            if (enableFullScreen && button.status == 2) {
                if ([button.accessibilityLabel isEqualToString:@"首页"]) {
                    isHomeSelected = YES;
                } else if ([button.accessibilityLabel containsString:@"朋友"]) {
                    isFriendsSelected = YES;
                }
            }
        }
    }

    if (hideBottomBg || enableFullScreen) {
        if (self.skinContainerView) {
            self.skinContainerView.hidden = YES;
        }

        BOOL shouldHideBackgrounds = NO;
        if (hideBottomBg) {
            shouldHideBackgrounds = YES;
        } else if (enableFullScreen) {
            shouldHideBackgrounds = isHomeSelected || (isFriendsSelected && !hideFriendsButton);
        }

        // 处理所有背景和分割线
        for (UIView *subview in self.subviews) {
            CGFloat subviewHeight = subview.frame.size.height;
            // 跳过底栏按钮
            if ([subview isKindOfClass:generalButtonClass] || [subview isKindOfClass:plusContainerButtonClass] || [subview isKindOfClass:plusButtonClass] ||
                [subview isKindOfClass:plusInnerButtonClass]) {
                continue;
            }
            // 隐藏底栏背景
            if ([subview isKindOfClass:barBackgroundClass] || ([subview isMemberOfClass:[UIView class]] && originalTabBarHeight > 0 && fabs(subviewHeight - gCurrentTabBarHeight) < 0.1)) {
                subview.hidden = shouldHideBackgrounds;
            }
            // 隐藏细分割线
            if (subviewHeight > 0 && subviewHeight < 1 && subview.frame.size.width > 300) {
                subview.hidden = enableFullScreen;
            }
        }
    } else {
        if (self.skinContainerView) {
            self.skinContainerView.hidden = NO;
        }
        for (UIView *subview in self.subviews) {
            if ([subview isKindOfClass:barBackgroundClass] || [subview isMemberOfClass:[UIView class]]) {
                subview.hidden = NO;
            }
        }
    }
}

%end

// 精简平板底栏
%hook AWETabBarElementContainerView

- (void)setHidden:(BOOL)hidden {
    if (DYYYGetBool(@"DYYYHidePadTabBarElements")) {
        %orig(YES);
        return;
    }

    %orig(hidden);
}

%end

%hook AWENormalModeTabBarBadgeContainerView

- (void)layoutSubviews {
    %orig;
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideBottomDot"]) {
        return;
    }

    static char kDYBadgeCacheKey;
    NSArray *badges = objc_getAssociatedObject(self, &kDYBadgeCacheKey);
    if (!badges) {
        NSMutableArray *tmp = [NSMutableArray array];
        for (UIView *subview in [self subviews]) {
            if ([subview isKindOfClass:NSClassFromString(@"DUXBadge")]) {
                [tmp addObject:subview];
            }
        }
        badges = [tmp copy];
        objc_setAssociatedObject(self, &kDYBadgeCacheKey, badges, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIView *badge in badges) {
        badge.hidden = YES;
    }
}

%end

// 禁用点击首页刷新
%hook AWENormalModeTabBarGeneralButton

- (BOOL)enableRefresh {
    if ([self.accessibilityLabel isEqualToString:@"首页"]) {
        if (DYYYGetBool(@"DYYYDisableHomeRefresh")) {
            return NO;
        }
    }
    return %orig;
}

%end

%hook AWENormalModeTabBarTextView

- (void)layoutSubviews {
    @try {
        %orig;

        if (![NSThread isMainThread]) {
            dispatch_async(dispatch_get_main_queue(), ^{
              [self layoutSubviews];
            });
            return;
        }

        if (!self || !self.superview) {
            return;
        }

        NSString *indexTitle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYIndexTitle"];
        NSString *friendsTitle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYFriendsTitle"];
        NSString *msgTitle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYMsgTitle"];
        NSString *selfTitle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYSelfTitle"];

        if (!(indexTitle.length || friendsTitle.length || msgTitle.length || selfTitle.length)) {
            return;
        }

        static char kDYTabTextLabelCacheKey;
        NSArray *labelCache = objc_getAssociatedObject(self, &kDYTabTextLabelCacheKey);
        if (!labelCache) {
            NSMutableArray *tmp = [NSMutableArray array];
            if (!tmp) {
                return;
            }

            NSArray *subviews = [self subviews];
            if (!subviews) {
                return;
            }

            for (UIView *subview in subviews) {
                if (subview && [subview isKindOfClass:[UILabel class]]) {
                    [tmp addObject:subview];
                }
            }

            labelCache = [tmp copy];
            if (labelCache) {
                objc_setAssociatedObject(self, &kDYTabTextLabelCacheKey, labelCache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }

        if (!labelCache) {
            return;
        }

        for (UILabel *label in labelCache) {
            if (!label || ![label isKindOfClass:[UILabel class]]) {
                continue;
            }

            NSString *labelText = label.text;
            if (!labelText) {
                continue;
            }

            if ([labelText isEqualToString:@"首页"] && indexTitle.length > 0) {
                label.text = indexTitle;
                dispatch_async(dispatch_get_main_queue(), ^{
                  [self setNeedsLayout];
                });
            } else if ([labelText isEqualToString:@"朋友"] && friendsTitle.length > 0) {
                label.text = friendsTitle;
                dispatch_async(dispatch_get_main_queue(), ^{
                  [self setNeedsLayout];
                });
            } else if ([labelText isEqualToString:@"消息"] && msgTitle.length > 0) {
                label.text = msgTitle;
                dispatch_async(dispatch_get_main_queue(), ^{
                  [self setNeedsLayout];
                });
            } else if ([labelText isEqualToString:@"我"] && selfTitle.length > 0) {
                label.text = selfTitle;
                dispatch_async(dispatch_get_main_queue(), ^{
                  [self setNeedsLayout];
                });
            }
        }

    } @catch (NSException *exception) {
        return;
    }
}
%end

%hook AWENormalModeTabBarFeedView

- (void)layoutSubviews {
    @try {
        %orig;
        if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYHideDoubleColumnEntry"]) {
            return;
        }

        static char kDYDoubleColumnCacheKey;
        static char kDYDoubleColumnCountKey;
        NSArray *cachedViews = objc_getAssociatedObject(self, &kDYDoubleColumnCacheKey);
        NSNumber *cachedCount = objc_getAssociatedObject(self, &kDYDoubleColumnCountKey);
        if (!cachedViews || cachedCount.unsignedIntegerValue != self.subviews.count) {
            NSMutableArray *views = [NSMutableArray array];
            for (UIView *subview in self.subviews) {
                if (![subview isKindOfClass:[UILabel class]]) {
                    [views addObject:subview];
                }
            }
            cachedViews = [views copy];
            objc_setAssociatedObject(self, &kDYDoubleColumnCacheKey, cachedViews, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(self, &kDYDoubleColumnCountKey, @(self.subviews.count), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        for (UIView *v in cachedViews) {
            v.hidden = YES;
        }

        if (![NSThread isMainThread]) {
            dispatch_async(dispatch_get_main_queue(), ^{
              [self layoutSubviews];
            });
            return;
        }

        if (!self || !self.superview) {
            return;
        }

        NSString *indexTitle = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYIndexTitle"];

        if (!(indexTitle.length)) {
            return;
        }

        static char kDYTabFeedLabelCacheKey;
        NSArray *labelCache = objc_getAssociatedObject(self, &kDYTabFeedLabelCacheKey);
        if (!labelCache) {
            NSMutableArray *tmp = [NSMutableArray array];
            if (!tmp) {
                return;
            }

            NSArray *subviews = [self subviews];
            if (!subviews) {
                return;
            }

            for (UIView *subview in subviews) {
                if (subview && [subview isKindOfClass:[UILabel class]]) {
                    [tmp addObject:subview];
                }
            }

            labelCache = [tmp copy];
            if (labelCache) {
                objc_setAssociatedObject(self, &kDYTabFeedLabelCacheKey, labelCache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }

        if (!labelCache) {
            return;
        }

        for (UILabel *label in labelCache) {
            if (!label || ![label isKindOfClass:[UILabel class]]) {
                continue;
            }

            NSString *labelText = label.text;
            if (!labelText) {
                continue;
            }

            if ([labelText isEqualToString:@"首页"] && indexTitle.length > 0) {
                label.text = indexTitle;
                dispatch_async(dispatch_get_main_queue(), ^{
                  [self setNeedsLayout];
                });
            }
        }

    } @catch (NSException *exception) {
        return;
    }
}
%end

%hook AWEConcernCellLastView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYEnableFullScreen") && gCurrentTabBarHeight > 0) {
        for (UIView *subview in self.subviews) {
            CGRect frame = subview.frame;
            frame.origin.y -= gCurrentTabBarHeight;
            subview.frame = frame;
        }
    }
}
%end

%hook AWECommentInputBackgroundView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYHideComment")) {
        [self removeFromSuperview];
        return;
    }

    CGAffineTransform newTransform = CGAffineTransformMakeTranslation(0, originalTabBarHeight - gCurrentTabBarHeight);

    if (!CGAffineTransformEqualToTransform(self.transform, newTransform)) {
        self.transform = newTransform;
    }
}
%end

%hook AWECommentContainerViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    dyyyCommentViewVisible = YES;
    updateSpeedButtonVisibility();
    updateClearButtonVisibility();
    NSString *transparentValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYTopBarTransparent"];
    if (transparentValue && transparentValue.length > 0) {
        CGFloat alphaValue = [transparentValue floatValue];
        if (alphaValue >= 0.0 && alphaValue <= 1.0) {

            UIView *parentView = self.view.superview;
            if (parentView) {
                for (UIView *subview in parentView.subviews) {
                    if ([subview.accessibilityLabel isEqualToString:@"搜索"]) {
                        CGFloat finalAlpha = (alphaValue < 0.011) ? 0.011 : alphaValue;
                        subview.alpha = finalAlpha;
                    }
                }
            }
        }
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    dyyyCommentViewVisible = NO;
    updateSpeedButtonVisibility();
    updateClearButtonVisibility();
}

- (void)viewDidLayoutSubviews {
    %orig;

    if (!DYYYGetBool(@"DYYYEnableCommentBlur"))
        return;

    Class containerViewClass = NSClassFromString(@"AWECommentInputViewSwiftImpl.CommentInputContainerView");
    NSArray<UIView *> *containerViews = [DYYYUtils findAllSubviewsOfClass:containerViewClass inContainer:self.view];
    for (UIView *containerView in containerViews) {
        for (UIView *subview in containerView.subviews) {
            if (subview.hidden == NO && subview.backgroundColor && CGColorGetAlpha(subview.backgroundColor.CGColor) == 1) {
                float userTransparency = [[[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYCommentBlurTransparent"] floatValue];
                if (userTransparency <= 0 || userTransparency > 1) {
                    userTransparency = 0.8;
                }
                [DYYYUtils applyBlurEffectToView:subview transparency:userTransparency blurViewTag:999];
            }
        }
    }

    Class middleContainerClass = NSClassFromString(@"AWECommentInputViewSwiftImpl.CommentInputViewMiddleContainer");
    NSArray<UIView *> *middleContainers = [DYYYUtils findAllSubviewsOfClass:middleContainerClass inContainer:self.view];
    for (UIView *middleContainer in middleContainers) {
        BOOL containsDanmu = NO;
        for (UIView *innerSubviewCheck in middleContainer.subviews) {
            if ([innerSubviewCheck isKindOfClass:[UILabel class]] && [((UILabel *)innerSubviewCheck).text containsString:@"弹幕"]) {
                containsDanmu = YES;
                break;
            }
        }

        if (containsDanmu) {
            UIView *parentView = middleContainer.superview;
            for (UIView *innerSubview in parentView.subviews) {
                if ([innerSubview isKindOfClass:[UIView class]]) {
                    if (innerSubview.subviews.count > 0) {
                        innerSubview.subviews[0].hidden = YES;
                    }

                    UIView *whiteBackgroundView = [[UIView alloc] initWithFrame:innerSubview.bounds];
                    whiteBackgroundView.backgroundColor = [UIColor whiteColor];
                    whiteBackgroundView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                    [innerSubview addSubview:whiteBackgroundView];
                    break;
                }
            }
        } else {
            for (UIView *subview in middleContainer.subviews) {
                if (subview.hidden == NO && subview.backgroundColor && CGColorGetAlpha(subview.backgroundColor.CGColor) == 1) {
                    [DYYYUtils applyBlurEffectToView:subview transparency:0.2f blurViewTag:999];
                }
            }
        }
    }
}

%end

// 开启评论区毛玻璃后滚动区域填满底部
%hook AWEListKitMagicCollectionView

- (void)layoutSubviews {
    %orig;

    if (!DYYYGetBool(@"DYYYEnableCommentBlur")) {
        return;
    }

    UICollectionView *collectionView = (UICollectionView *)self;

    UIView *superview = collectionView.superview;
    CGRect targetFrame = superview.bounds;
    if (superview == nil || CGSizeEqualToSize(targetFrame.size, CGSizeZero) || CGRectEqualToRect(collectionView.frame, targetFrame)) {
        return;
    }

    collectionView.frame = targetFrame;

    CGFloat commentOffset = 166.0;

    UIEdgeInsets inset = collectionView.contentInset;
    inset.bottom = commentOffset;
    collectionView.contentInset = inset;
    collectionView.scrollIndicatorInsets = inset;
}

%end

%hook UIView

- (void)setHidden:(BOOL)hidden {
    BOOL shouldForceHidden = DYYYShouldForceAvatarActionViewHidden(self) || DYYYShouldForceAvatarSurroundingViewHidden(self);
    %orig(shouldForceHidden ? YES : hidden);
}

- (void)didAddSubview:(UIView *)subview {
    %orig(subview);

    if (!subview) {
        return;
    }

    BOOL hasSuppressedChrome = objc_getAssociatedObject(self, &kDYYYAvatarActionChromeViewKey) != nil;
    BOOL isAvatarFollowScope = objc_getAssociatedObject(self, &kDYYYAvatarFollowScopeViewKey) != nil;
    if ((!hasSuppressedChrome && !isAvatarFollowScope) || !DYYYAvatarFollowOptionsEnabled()) {
        return;
    }

    if (hasSuppressedChrome) {
        DYYYClearAvatarActionSubviewChrome(subview);
        DYYYHideAvatarAuxiliaryActionVisualsInView(subview);
    }

    if (isAvatarFollowScope) {
        DYYYApplyAvatarFollowSettingsInView(subview, self);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (!hideButton || !hideButton.isElementsHidden) {
        DYYYRestoreClearTargetViewStateIfNeeded(self);
    }
}

- (id)initWithFrame:(CGRect)frame {
    UIView *view = %orig;
    if (hideButton && hideButton.isElementsHidden) {
        for (NSString *className in targetClassNames) {
            if ([view isKindOfClass:NSClassFromString(className)]) {
                if ([view isKindOfClass:NSClassFromString(@"AWELeftSideBarEntranceView")]) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                      UIViewController *controller = [hideButton findViewController:view];
                      if ([controller isKindOfClass:NSClassFromString(@"AWEFeedContainerViewController")]) {
                          DYYYApplyClearTargetViewHiddenState(view);
                      }
                    });
                    break;
                }
                DYYYApplyClearTargetViewHiddenState(view);
                break;
            }
        }
    }
    return view;
}

- (void)setBackgroundColor:(UIColor *)backgroundColor {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [self setBackgroundColor:backgroundColor];
        });
        return;
    }

    if (DYYYShouldClearAvatarActionViewChrome(self)) {
        %orig([UIColor clearColor]);
        return;
    }

    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
        if ([vc isKindOfClass:%c(AWEAwemeDetailTableViewController)] ||
            [vc isKindOfClass:%c(AWEAwemeDetailCellViewController)]) {
            %orig([UIColor clearColor]);
            return;
        }
    }

    %orig(backgroundColor);
}

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        if (self.frame.size.height == originalTabBarHeight && originalTabBarHeight > 0) {
            UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
            if ([vc isKindOfClass:NSClassFromString(@"AWEMixVideoPanelDetailTableViewController")] || [vc isKindOfClass:NSClassFromString(@"AWECommentInputViewController")] ||
                [vc isKindOfClass:NSClassFromString(@"AWEAwemeDetailTableViewController")]) {
                self.backgroundColor = [UIColor clearColor];
            }
        }
    }

    if (DYYYGetBool(@"DYYYEnableFullScreen") || DYYYGetBool(@"DYYYEnableCommentBlur")) {
        UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
        if ([vc isKindOfClass:%c(AWEPlayInteractionViewController)]) {
            for (UIView *subview in self.subviews) {
                if ([subview isKindOfClass:[UIView class]] && subview.backgroundColor && CGColorEqualToColor(subview.backgroundColor.CGColor, [UIColor blackColor].CGColor)) {
                    subview.hidden = YES;
                }
            }
        }
    }
}

- (void)setFrame:(CGRect)frame {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [self setFrame:frame];
        });
        return;
    }

    BOOL enableBlur = DYYYGetBool(@"DYYYEnableCommentBlur");
    BOOL enableFS = DYYYGetBool(@"DYYYEnableFullScreen");

    UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
    Class DetailVCClass = NSClassFromString(@"AWEMixVideoPanelDetailTableViewController");
    Class PlayVCClass1 = NSClassFromString(@"AWEAwemePlayVideoViewController");
    Class PlayVCClass2 = NSClassFromString(@"AWEDPlayerFeedPlayerViewController");
    Class PlayVCClass3 = NSClassFromString(@"AWEDPlayerViewController_Merge");

    BOOL isDetailVC = (DetailVCClass && [vc isKindOfClass:DetailVCClass]);
    BOOL isPlayVC = ((PlayVCClass1 && [vc isKindOfClass:PlayVCClass1]) ||
                     (PlayVCClass2 && [vc isKindOfClass:PlayVCClass2]) ||
                     (PlayVCClass3 && [vc isKindOfClass:PlayVCClass3]));

    if (isPlayVC && enableBlur) {
        if (frame.origin.x != 0) {
            return;
        }
    }

    if (isPlayVC && enableFS) {
        if (frame.origin.x != 0 && frame.origin.y != 0) {
            %orig(frame);
            return;
        }
        CGRect superF = self.superview.frame;
        if (CGRectGetHeight(superF) > 0 && CGRectGetHeight(frame) > 0 && CGRectGetHeight(frame) < CGRectGetHeight(superF)) {
            CGFloat diff = CGRectGetHeight(superF) - CGRectGetHeight(frame);
            if (fabs(diff - gCurrentTabBarHeight) < 1.0) {
                frame.size.height = CGRectGetHeight(superF);
            }
        }

        %orig(frame);
        return;
    }
    %orig(frame);
}

%new
- (void)dyyy_applyGlobalTransparency {
    if ([NSThread isMainThread]) {
        if (self.window && self.tag != DYYY_IGNORE_GLOBAL_ALPHA_TAG) {
            NSNumber *stored = objc_getAssociatedObject(self, &kDYYYGlobalTransparencyBaseAlphaKey);
            CGFloat baseAlpha = stored ? stored.floatValue : self.alpha;
            if (!stored) {
                objc_setAssociatedObject(self, &kDYYYGlobalTransparencyBaseAlphaKey, @(baseAlpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CGFloat finalAlpha = baseAlpha;
            if (gGlobalTransparency != kInvalidAlpha) {
                CGFloat clampedAlpha = MIN(MAX(baseAlpha, 0.0), 1.0);
                finalAlpha = clampedAlpha * gGlobalTransparency;
            }
            if (fabs(self.alpha - finalAlpha) >= 0.01) {
                [UIView animateWithDuration:0.2
                                 animations:^{
                                   dyyyGlobalTransparencyMutationDepth++;
                                   self.alpha = finalAlpha;
                                   if (dyyyGlobalTransparencyMutationDepth > 0) {
                                       dyyyGlobalTransparencyMutationDepth--;
                                   }
                                 }];
            }
        }
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
          [self dyyy_applyGlobalTransparency];
        });
    }
}

%end

%hook AWEIMSkylightListView
- (void)setFrame:(CGRect)frame {
    if (DYYYGetBool(@"DYYYHideAvatarList")) {
        CGFloat scale = [UIScreen mainScreen].scale ?: 2.0;
        CGFloat minH = MAX(1.0 / scale, 0.5);
        frame.size.height = minH;
    }
    %orig(frame);
}
%end

%hook AFDPureModePageTapController

- (void)onVideoPlayerViewDoubleClicked:(id)arg1 {
    BOOL isSwitchOn = DYYYGetBool(@"DYYYDisableDoubleTapLike");
    if (!isSwitchOn) {
        %orig;
    }
}

%end

%hook AWEPlayInteractionViewController

- (void)onVideoPlayerViewDoubleClicked:(id)arg1 {
    BOOL isSwitchOn = DYYYGetBool(@"DYYYDisableDoubleTapLike");
    if (!isSwitchOn) {
        %orig;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    isInPlayInteractionVC = YES;
    dyyyCurrentSpeedAweme = self.model;
    DYYYRestoreFloatSpeedButtonForAwemeIfNeeded(self.model);
    DYYYEnsureFloatSpeedButton(self);
    reloadClearButtonConfiguration();
}

- (void)viewDidLayoutSubviews {
    %orig;

    if (self.view.window && !self.view.hidden) {
        DYYYEnsureFloatSpeedButton(self);
        reloadClearButtonConfiguration();
    } else {
        [FloatingSpeedButton reloadConfiguration];
        updateClearButtonVisibility();
    }

    UIWindow *keyWindow = [DYYYUtils getActiveWindow];
    if (keyWindow && keyWindow.safeAreaInsets.bottom == 0) {
        return;
    }

    if (!DYYYGetBool(@"DYYYEnableFullScreen")) {
        return;
    }

    UIViewController *directParentVC = self.parentViewController;
    UIViewController *parentVC = directParentVC;
    int maxIterations = 3;
    int count = 0;

    while (parentVC && count < maxIterations) {
        if ([parentVC isKindOfClass:%c(AFDPlayRemoteFeedTableViewController)]) {
            return;
        }
        parentVC = parentVC.parentViewController;
        count++;
    }

    if (!self.view.superview) {
        return;
    }

    CGRect frame = self.view.frame;
    CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
    CGFloat superviewHeight = self.view.superview.frame.size.height;

    if (frame.size.width != screenWidth && frame.size.height < superviewHeight) {
        return;
    }

    NSString *currentReferString = self.referString;

    BOOL useFullHeight = [currentReferString isEqualToString:@"general_search"] || [currentReferString isEqualToString:@"search_result"] || [currentReferString isEqualToString:@"search_ecommerce"] ||
                         [currentReferString isEqualToString:@"close_friends_moment"] || [currentReferString isEqualToString:@"offline_mode"] || [currentReferString isEqualToString:@"challenge"] ||
                         [currentReferString isEqualToString:@"general_search_scan"] || currentReferString == nil;

    if (!useFullHeight && [currentReferString isEqualToString:@"co_play_watch"]) {
        Class richContentVCClass = NSClassFromString(@"AWEFriendsImpl.RichContentNewListViewController");
        if (richContentVCClass && [directParentVC isKindOfClass:richContentVCClass]) {
            useFullHeight = YES;
        }
    }

    if (!useFullHeight && [currentReferString isEqualToString:@"chat"]) {
        NSString *currentVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        if (currentVersion.length == 0) {
            Class managerClass = %c(AWEVersionUpdateManager);
            if (managerClass && [managerClass respondsToSelector:@selector(sharedInstance)]) {
                AWEVersionUpdateManager *manager = [managerClass sharedInstance];
                if ([manager respondsToSelector:@selector(currentVersion)]) {
                    currentVersion = manager.currentVersion;
                }
            }
        }

        // 39.2.0 及更早版本的私信播放页以完整高度布局信息区，否则底部约束会整体上移。 （靠版本号判断不靠谱，这个是 abtest 的）
        if (currentVersion.length > 0 && [DYYYUtils compareVersion:currentVersion toVersion:@"39.2.0"] != NSOrderedDescending) {
            useFullHeight = YES;
        }
    }

    if (useFullHeight) {
        frame.size.height = superviewHeight;
    } else {
        frame.size.height = superviewHeight - gCurrentTabBarHeight;
    }

    if (fabs(frame.size.height - self.view.frame.size.height) > 0.5) {
        self.view.frame = frame;
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if (dyyyActiveSpeedInteractionController == self) {
        AWEPlayInteractionViewController *replacementController = DYYYResolveCurrentSpeedInteractionController(nil);
        if (replacementController && replacementController != self) {
            DYYYEnsureFloatSpeedButton(replacementController);
        } else {
            dyyyActiveSpeedInteractionController = nil;
            dyyyInteractionViewVisible = NO;
            dyyyCommentViewVisible = self.isCommentVCShowing;
            updateSpeedButtonVisibility();
            dispatch_async(dispatch_get_main_queue(), ^{
              DYYYEnsureFloatSpeedButton(nil);
            });
        }
        updateClearButtonVisibility();
    }
}

%new
- (void)speedButtonTapped:(UIButton *)sender {
    [(FloatingSpeedButton *)sender resetFadeTimer];
    NSArray *speeds = getSpeedOptions();
    if (speeds.count == 0)
        return;

    NSInteger currentIndex = getCurrentSpeedIndex();
    NSInteger newIndex = (currentIndex + 1) % speeds.count;

    setCurrentSpeedIndex(newIndex);

    float newSpeed = [speeds[newIndex] floatValue];
    updateSpeedButtonUI();
    DYYYClearLongPressSpeedState();

    [UIView animateWithDuration:0.1
        delay:0
        options:UIViewAnimationOptionCurveEaseOut
        animations:^{
          sender.transform = CGAffineTransformMakeScale(1.1, 1.1);
        }
        completion:^(BOOL finished) {
          [UIView animateWithDuration:0.1
                                delay:0
                              options:UIViewAnimationOptionCurveEaseIn
                           animations:^{
                             sender.transform = CGAffineTransformIdentity;
                           }
                           completion:nil];
        }];

    AWEPlayInteractionViewController *currentController = DYYYResolveCurrentSpeedInteractionController(self);
    if (currentController) {
        speedButton.interactionController = currentController;
    }
    if (!DYYYApplyPlaybackSpeed(currentController, newSpeed)) {
        [DYYYUtils showToast:@"无法找到视频控制器"];
    }
}

%new
- (void)buttonTouchDown:(UIButton *)sender {
    [UIView animateWithDuration:0.1
                     animations:^{
                       sender.alpha = 0.7;
                       sender.transform = CGAffineTransformMakeScale(0.95, 0.95);
                     }];
}

%new
- (void)buttonTouchUp:(UIButton *)sender {
    [UIView animateWithDuration:0.1
                     animations:^{
                       sender.alpha = 1.0;
                       sender.transform = CGAffineTransformIdentity;
                     }];
}

%end

%hook AWEAwemePlayVideoViewController

- (void)setIsAutoPlay:(BOOL)arg0 {
    %orig(arg0);
    DYYYApplyPreparedPlaybackSpeedToPlayer(self);
}

- (void)prepareForDisplay {
    %orig;
    if (!DYYYShouldHandleSpeedFeatures()) {
        return;
    }

    DYYYApplyPreparedPlaybackSpeedToPlayer(self);
    updateSpeedButtonUI();
}

%new
- (void)adjustPlaybackSpeed:(float)speed {
    [self setVideoControllerPlaybackRate:speed];
}

%end

%hook AWEDPlayerFeedPlayerViewController

- (BOOL)enableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)viewDidLayoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        UIView *contentView = self.contentView;
        if (contentView && contentView.superview) {
            CGRect frame = contentView.frame;
            CGFloat parentHeight = contentView.superview.frame.size.height;

            if (frame.size.height == parentHeight - gCurrentTabBarHeight) {
                frame.size.height = parentHeight;
                contentView.frame = frame;
            } else if (frame.size.height == parentHeight - (gCurrentTabBarHeight * 2)) {
                frame.size.height = parentHeight - gCurrentTabBarHeight;
                contentView.frame = frame;
            }
        }
    }
}

- (void)setIsAutoPlay:(BOOL)arg0 {
    %orig(arg0);
    DYYYApplyPreparedPlaybackSpeedToPlayer(self);
}

- (void)prepareForDisplay {
    %orig;
    if (!DYYYShouldHandleSpeedFeatures()) {
        return;
    }
    DYYYApplyPreparedPlaybackSpeedToPlayer(self);
    updateSpeedButtonUI();
}

%new
- (void)adjustPlaybackSpeed:(float)speed {
    [self setVideoControllerPlaybackRate:speed];
}

%end

%hook AWEDPlayerViewController_Merge

- (BOOL)enableHDR {
    if (DYYYShouldDisableAllHDR()) {
        return NO;
    }
    return %orig;
}

- (void)viewDidLayoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        UIView *contentView = self.contentView;
        if (contentView && contentView.superview) {
            CGRect frame = contentView.frame;
            CGFloat parentHeight = contentView.superview.frame.size.height;

            if (frame.size.height == parentHeight - gCurrentTabBarHeight) {
                frame.size.height = parentHeight;
                contentView.frame = frame;
            } else if (frame.size.height == parentHeight - (gCurrentTabBarHeight * 2)) {
                frame.size.height = parentHeight - gCurrentTabBarHeight;
                contentView.frame = frame;
            }
        }
    }
}

- (void)setIsAutoPlay:(BOOL)arg0 {
    %orig(arg0);
    DYYYApplyPreparedPlaybackSpeedToPlayer(self);
}

- (void)prepareForDisplay {
    %orig;
    if (!DYYYShouldHandleSpeedFeatures()) {
        return;
    }
    DYYYApplyPreparedPlaybackSpeedToPlayer(self);
    updateSpeedButtonUI();
}

%new
- (void)adjustPlaybackSpeed:(float)speed {
    [self setVideoControllerPlaybackRate:speed];
}

%end

%hook AWEFeedTableView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        CGRect frame = self.frame;
        frame.size.height = self.superview.frame.size.height;
        self.frame = frame;
    } else if (gCurrentTabBarHeight > 0) {
        UIWindow *keyWindow = [DYYYUtils getActiveWindow];
        if (keyWindow && keyWindow.safeAreaInsets.bottom == 0) {
            return;
        }

        CGRect frame = self.frame;
        frame.size.height = self.superview.frame.size.height - gCurrentTabBarHeight;
        self.frame = frame;
    }
}
%end

%hook AWEFeedTableViewCell
- (void)prepareForReuse {
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
    %orig;
}

- (void)layoutSubviews {
    %orig;
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
}
%end

%hook AWEFeedViewCell
- (void)layoutSubviews {
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
    %orig;
}

- (void)setModel:(id)model {
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
    %orig;
}
%end

%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    // 【v77 取证】限时日常如果走独立页面/独立容器，这里会把类名打出来
    // （判断它是「流内卡片」还是「独立 story 页」）。只看 OneDay / Story，且排除 History 误命中。
    if (DYYYDiagOn()) {
        NSString *dyyyVCName = NSStringFromClass([self class]);
        if ([dyyyVCName rangeOfString:@"History"].location == NSNotFound &&
            ([dyyyVCName rangeOfString:@"OneDay"].location != NSNotFound ||
             [dyyyVCName rangeOfString:@"Story"].location != NSNotFound) &&
            ![dyyyVCName hasPrefix:@"DYYY"]) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[od] 日常相关页面出现 %@", dyyyVCName]);
        }
    }
    isAppInTransition = YES;
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      isAppInTransition = NO;
    });
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    isAppInTransition = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      isAppInTransition = NO;
    });
}
%end

%hook AFDPureModePageContainerViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    isPureViewVisible = YES;
    updateClearButtonVisibility();
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    isPureViewVisible = NO;
    updateClearButtonVisibility();
}
%end

%hook AWEFeedContainerViewController
- (void)aweme:(id)arg1 currentIndexWillChange:(NSInteger)arg2 {
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
    %orig;
}

- (void)aweme:(id)arg1 currentIndexDidChange:(NSInteger)arg2 {
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
    %orig;
    DYYYHandleCurrentSpeedAwemeChanged(arg1);
}

- (void)viewWillLayoutSubviews {
    %orig;
    if (hideButton && hideButton.isElementsHidden) {
        [hideButton hideUIElements];
    }
}
%end

static id dyyyWindowKeyObserverToken = nil;
static id dyyyDidBecomeActiveToken = nil;
static id dyyyWillResignActiveToken = nil;
static id dyyyKeyboardWillShowToken = nil;
static void *DYYYGlobalTransparencyContext = &DYYYGlobalTransparencyContext;

static void DYYYRemoveAppLifecycleObservers(void) {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (dyyyWindowKeyObserverToken) {
        [center removeObserver:dyyyWindowKeyObserverToken];
        dyyyWindowKeyObserverToken = nil;
    }
    if (dyyyDidBecomeActiveToken) {
        [center removeObserver:dyyyDidBecomeActiveToken];
        dyyyDidBecomeActiveToken = nil;
    }
    if (dyyyWillResignActiveToken) {
        [center removeObserver:dyyyWillResignActiveToken];
        dyyyWillResignActiveToken = nil;
    }
}

static void DYYYRemoveKeyboardObserver(void) {
    if (dyyyKeyboardWillShowToken) {
        [[NSNotificationCenter defaultCenter] removeObserver:dyyyKeyboardWillShowToken];
        dyyyKeyboardWillShowToken = nil;
    }
}

%hook AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    BOOL result = %orig;
    initTargetClassNames();

    updateGlobalTransparencyCache();

    [[NSUserDefaults standardUserDefaults] addObserver:(NSObject *)self forKeyPath:kDYYYGlobalTransparencyKey options:NSKeyValueObservingOptionNew context:DYYYGlobalTransparencyContext];

    reloadClearButtonConfiguration();
    DYYYRemoveAppLifecycleObservers();

    dyyyWindowKeyObserverToken = [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification
                                                                                   object:nil
                                                                                    queue:[NSOperationQueue mainQueue]
                                                                               usingBlock:^(NSNotification *_Nonnull notification) {
                                                                                 reloadClearButtonConfiguration();
                                                                               }];

    dyyyDidBecomeActiveToken = [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                                                 object:nil
                                                                                  queue:[NSOperationQueue mainQueue]
                                                                             usingBlock:^(NSNotification *_Nonnull notification) {
                                                                               isAppActive = YES;
                                                                               reloadClearButtonConfiguration();
                                                                             }];

    dyyyWillResignActiveToken = [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillResignActiveNotification
                                                                                  object:nil
                                                                                   queue:[NSOperationQueue mainQueue]
                                                                              usingBlock:^(NSNotification *_Nonnull notification) {
                                                                                isAppActive = NO;
                                                                                updateClearButtonVisibility();
                                                                              }];

    return result;
}

- (void)applicationWillTerminate:(UIApplication *)application {
    DYYYRemoveAppLifecycleObservers();
    DYYYRemoveKeyboardObserver();
    %orig;
}

- (void)dealloc {
    DYYYRemoveAppLifecycleObservers();
    DYYYRemoveKeyboardObserver();
    @try {
        [[NSUserDefaults standardUserDefaults] removeObserver:(NSObject *)self forKeyPath:kDYYYGlobalTransparencyKey context:DYYYGlobalTransparencyContext];
    } @catch (NSException *exception) {
        DYYYLog(@"[DYYY] KVO removeObserver failed: %@", exception);
    } 
    %orig;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey, id> *)change context:(void *)context {
    if (context == DYYYGlobalTransparencyContext) {
        dispatch_async(dispatch_get_main_queue(), ^{
          updateGlobalTransparencyCache();
          [[NSNotificationCenter defaultCenter] postNotificationName:kDYYYGlobalTransparencyDidChangeNotification object:nil];
        });
    } else {
        %orig(keyPath, object, change, context);
    }
}

%end

static Class GuideViewClass = nil;
static Class MuteViewClass = nil;
static Class TagViewClass = nil;

%hook AWEElementStackView

- (void)setAlpha:(CGFloat)alpha {
    BOOL isApplyingGlobal = (dyyyGlobalTransparencyMutationDepth > 0);
    if (!isApplyingGlobal) {
        objc_setAssociatedObject(self, &kDYYYGlobalTransparencyBaseAlphaKey, @(alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // 纯净模式功能
    static AWMSafeDispatchTimer *pureModeTimer = nil;
    static int attempts = 0;
    static BOOL pureModeSet = NO;
    if (DYYYGetBool(@"DYYYEnablePure")) {
        %orig(0.0);
        if (pureModeSet) {
            return;
        }
        if (!pureModeTimer) {
            pureModeTimer = [[AWMSafeDispatchTimer alloc] init];
        }
        if (!pureModeTimer.isRunning) {
            attempts = 0;
            __weak AWMSafeDispatchTimer *weakTimer = pureModeTimer;
            [pureModeTimer startWithInterval:0.5
                                      leeway:0.1
                                       queue:dispatch_get_main_queue()
                                     repeats:YES
                                     handler:^{
                                       AWMSafeDispatchTimer *strongTimer = weakTimer;
                                       UIWindow *keyWindow = [DYYYUtils getActiveWindow];
                                       if (keyWindow && keyWindow.rootViewController) {
                                           UIViewController *feedVC = [DYYYUtils findViewControllerOfClass:NSClassFromString(@"AWEFeedTableViewController")
                                                                                          inViewController:keyWindow.rootViewController];
                                           if (feedVC) {
                                               [feedVC setValue:@YES forKey:@"pureMode"];
                                               pureModeSet = YES;
                                               [strongTimer cancel];
                                               pureModeTimer = nil;
                                               attempts = 0;
                                               return;
                                           }
                                       }
                                       attempts++;
                                       if (attempts >= 10) {
                                           [strongTimer cancel];
                                           pureModeTimer = nil;
                                           attempts = 0;
                                       }
                                     }];
        }
        return;
    }

    // 清理纯净模式的残留状态
    if (pureModeTimer) {
        [pureModeTimer cancel];
        pureModeTimer = nil;
    }
    attempts = 0;
    pureModeSet = NO;

    // 倍速和清屏按钮的状态控制
    BOOL hasFloatingButtons = (speedButton && isFloatSpeedButtonEnabled) || hideButton;
    if (!isApplyingGlobal && hasFloatingButtons && !dyyyIsPerformingFloatClearOperation) {
        const CGFloat threshold = 0.01f;
        if (alpha <= threshold) {
            dyyyCommentViewVisible = YES;
        } else if (alpha >= (1.0f - threshold)) {
            dyyyCommentViewVisible = NO;
        }
        updateSpeedButtonVisibility();
        updateClearButtonVisibility();
    }

    // 值守全局透明度
    CGFloat finalAlpha = alpha;
    if (!isApplyingGlobal && self.tag != DYYY_IGNORE_GLOBAL_ALPHA_TAG && gGlobalTransparency != kInvalidAlpha) {
        CGFloat clampedAlpha = MIN(MAX(alpha, 0.0), 1.0);
        finalAlpha = clampedAlpha * gGlobalTransparency;
    }

    // 统一应用透明度
    if (fabs(self.alpha - finalAlpha) >= 0.01) {
        %orig(finalAlpha);
    }
}

+ (void)initialize {
    GuideViewClass = NSClassFromString(@"AWELivePrestreamGuideView");
    MuteViewClass = NSClassFromString(@"AFDCancelMuteAwemeView");
    TagViewClass = NSClassFromString(@"AWELiveFeedLabelTagView");
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    dyyyCommentViewVisible = NO;
    updateSpeedButtonVisibility();
    updateClearButtonVisibility();
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    dyyyCommentViewVisible = YES;
    updateSpeedButtonVisibility();
    updateClearButtonVisibility();
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self dyyy_applyGlobalTransparency];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dyyy_applyGlobalTransparency) name:kDYYYGlobalTransparencyDidChangeNotification object:nil];
    } else {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:kDYYYGlobalTransparencyDidChangeNotification object:nil];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    %orig;
}

- (void)layoutSubviews {
    %orig;

    UIViewController *viewController = [DYYYUtils firstAvailableViewControllerFromView:self];

    if ([viewController isKindOfClass:%c(AWELiveNewPreStreamViewController)]) {
        const BOOL shouldShiftUp = DYYYGetBool(@"DYYYEnableFullScreen");
        const CGFloat labelScaleValue = DYYYGetFloat(@"DYYYNicknameScale");
        const CGFloat targetLabelScale = (labelScaleValue != 0.0) ? MAX(0.01, labelScaleValue) : 1.0;
        const CGFloat elementScaleValue = DYYYGetFloat(@"DYYYElementScale");
        const CGFloat targetElementScale = (elementScaleValue != 0.0) ? MAX(0.01, elementScaleValue) : 1.0;

        CGAffineTransform targetTransform = CGAffineTransformIdentity;
        CGFloat boundsWidth = self.bounds.size.width;
        CGFloat currentScale = 1.0;
        CGFloat targetHeight, tx, ty = 0;
        UIWindow *keyWindow = [DYYYUtils getActiveWindow];
        if (keyWindow && keyWindow.safeAreaInsets.bottom == 0) {
            targetHeight = gCurrentTabBarHeight - originalTabBarHeight;
        } else {
            targetHeight = gCurrentTabBarHeight;
        }

        if ([DYYYUtils containsSubviewOfClass:GuideViewClass inContainer:self]) {
            currentScale = targetLabelScale;
            tx = 0; // 中对齐
        } else if ([DYYYUtils containsSubviewOfClass:MuteViewClass inContainer:self]) {
            currentScale = targetElementScale;
            tx = (boundsWidth - boundsWidth * currentScale) / 2; // 右对齐
        } else if ([DYYYUtils containsSubviewOfClass:TagViewClass inContainer:self]) {
            currentScale = targetLabelScale;
            tx = (boundsWidth - boundsWidth * currentScale) / -2; // 左对齐
        }

        NSArray *subviews = [self.subviews copy];
        for (UIView *view in subviews) {
            CGFloat viewHeight = view.bounds.size.height;
            ty += (viewHeight - viewHeight * currentScale) / 2;
        }

        if (shouldShiftUp) {
            ty -= targetHeight;
        }

        targetTransform = CGAffineTransformMake(currentScale, 0, 0, currentScale, tx, ty);

        if (!CGAffineTransformEqualToTransform(self.transform, targetTransform)) {
            self.transform = targetTransform;
        }
    }

    if ([viewController isKindOfClass:%c(AWEPlayInteractionViewController)]) {
        NSString *label = self.accessibilityLabel ?: @"";
        BOOL hasAnchor = [DYYYUtils containsSubviewOfClass:NSClassFromString(@"AWEFeedAnchorContainerView") inContainer:self];
        BOOL hasAvatar = [DYYYUtils containsSubviewOfClass:NSClassFromString(@"AWEPlayInteractionUserAvatarView") inContainer:self];

        BOOL isRightStack = ([label isEqualToString:@"right"] || hasAvatar);
        if (!isRightStack) {
            NSArray *subviews = [self.subviews copy];
            for (NSInteger i = (NSInteger)subviews.count - 1; i >= 0; i--) {
                UIView *sub = subviews[i];
                if ([sub respondsToSelector:@selector(elementClassName)]) {
                    NSString *elementClassName = [sub performSelector:@selector(elementClassName)];
                    if ([elementClassName isEqualToString:@"AWEPlayInteractionUserAvatarOptElementElement"]) {
                        isRightStack = YES;
                        break;
                    }
                }
            }
        }

        BOOL isLeftStack = ([label isEqualToString:@"left"] || hasAnchor);
        if (!isLeftStack) {
            NSArray *subviews = [self.subviews copy];
            for (NSInteger i = (NSInteger)subviews.count - 1; i >= 0; i--) {
                UIView *sub = subviews[i];
                if ([sub respondsToSelector:@selector(elementClassName)]) {
                    NSString *elementClassName = [sub performSelector:@selector(elementClassName)];
                    if ([elementClassName isEqualToString:@"AWEPlayInteractionDescriptionElement"]) {
                        isLeftStack = YES;
                        break;
                    }
                }
            }
        }

        // 右侧元素的处理逻辑
        if (isRightStack) {
            NSString *scaleValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYElementScale"];
            self.transform = CGAffineTransformIdentity;
            if (scaleValue.length > 0) {
                CGFloat scale = [scaleValue floatValue];
                if (scale > 0 && scale != 1.0) {
                    NSArray *subviews = [self.subviews copy];
                    CGFloat ty = 0;
                    for (UIView *view in subviews) {
                        CGFloat viewHeight = view.frame.size.height;
                        ty += (viewHeight - viewHeight * scale) / 2;
                    }
                    CGFloat frameWidth = self.frame.size.width;
                    CGFloat right_tx = (frameWidth - frameWidth * scale) / 2;
                    self.transform = CGAffineTransformMake(scale, 0, 0, scale, right_tx, ty);
                } else {
                    self.transform = CGAffineTransformIdentity;
                }
            }
        }
        // 左侧元素的处理逻辑
        else if (isLeftStack) {
            NSString *scaleValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNicknameScale"];
            if (scaleValue.length > 0) {
                CGFloat scale = [scaleValue floatValue];
                self.transform = CGAffineTransformIdentity;
                if (scale > 0 && scale != 1.0) {
                    NSArray *subviews = [self.subviews copy];
                    CGFloat ty = 0;
                    for (UIView *view in subviews) {
                        CGFloat viewHeight = view.frame.size.height;
                        ty += (viewHeight - viewHeight * scale) / 2;
                    }
                    CGFloat frameWidth = self.frame.size.width;
                    CGFloat left_tx = (frameWidth - frameWidth * scale) / 2 - frameWidth * (1 - scale);
                    CGAffineTransform newTransform = CGAffineTransformMakeScale(scale, scale);
                    newTransform = CGAffineTransformTranslate(newTransform, left_tx / scale, ty / scale);
                    self.transform = newTransform;
                }
            }
        }
    }
}

- (NSArray<__kindof UIView *> *)arrangedSubviews {

    UIViewController *viewController = [DYYYUtils firstAvailableViewControllerFromView:self];
    if ([viewController isKindOfClass:%c(AWEPlayInteractionViewController)]) {

        if ([self.accessibilityLabel isEqualToString:@"left"] || [DYYYUtils containsSubviewOfClass:NSClassFromString(@"AWEFeedAnchorContainerView") inContainer:self]) {
            NSString *scaleValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNicknameScale"];
            if (scaleValue.length > 0) {
                CGFloat scale = [scaleValue floatValue];
                self.transform = CGAffineTransformIdentity;
                if (scale > 0 && scale != 1.0) {
                    NSArray *subviews = [self.subviews copy];
                    CGFloat ty = 0;
                    for (UIView *view in subviews) {
                        CGFloat viewHeight = view.frame.size.height;
                        ty += (viewHeight - viewHeight * scale) / 2;
                    }
                    CGFloat frameWidth = self.frame.size.width;
                    CGFloat left_tx = (frameWidth - frameWidth * scale) / 2 - frameWidth * (1 - scale);
                    CGAffineTransform newTransform = CGAffineTransformMakeScale(scale, scale);
                    newTransform = CGAffineTransformTranslate(newTransform, left_tx / scale, ty / scale);
                    self.transform = newTransform;
                }
            }
        }
    }

    NSArray *originalSubviews = %orig;
    return originalSubviews;
}

%end

%hook IESLiveStackView

+ (void)initialize {
    GuideViewClass = NSClassFromString(@"AWELivePrestreamGuideView");
    MuteViewClass = NSClassFromString(@"AFDCancelMuteAwemeView");
    TagViewClass = NSClassFromString(@"AWELiveFeedLabelTagView");
}

- (void)setAlpha:(CGFloat)alpha {
    BOOL isApplyingGlobal = (dyyyGlobalTransparencyMutationDepth > 0);
    if (!isApplyingGlobal) {
        objc_setAssociatedObject(self, &kDYYYGlobalTransparencyBaseAlphaKey, @(alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!isApplyingGlobal && speedButton && isFloatSpeedButtonEnabled) {
        if (alpha == 0) {
            dyyyCommentViewVisible = YES;
        } else if (alpha == 1) {
            dyyyCommentViewVisible = NO;
        }
        updateSpeedButtonVisibility();
        updateClearButtonVisibility();
    }

    CGFloat finalAlpha = alpha;
    if (!isApplyingGlobal && self.tag != DYYY_IGNORE_GLOBAL_ALPHA_TAG && gGlobalTransparency != kInvalidAlpha) {
        CGFloat clampedAlpha = MIN(MAX(alpha, 0.0), 1.0);
        finalAlpha = clampedAlpha * gGlobalTransparency;
    }

    if (fabs(self.alpha - finalAlpha) >= 0.01) {
        %orig(finalAlpha);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self dyyy_applyGlobalTransparency];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dyyy_applyGlobalTransparency) name:kDYYYGlobalTransparencyDidChangeNotification object:nil];
    } else {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:kDYYYGlobalTransparencyDidChangeNotification object:nil];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    %orig;
}

- (void)layoutSubviews {
    %orig;

    UIViewController *viewController = [DYYYUtils firstAvailableViewControllerFromView:self];

    if ([viewController isKindOfClass:%c(AWELiveNewPreStreamViewController)]) {
        const BOOL shouldShiftUp = DYYYGetBool(@"DYYYEnableFullScreen");
        const CGFloat labelScaleValue = DYYYGetFloat(@"DYYYNicknameScale");
        const CGFloat targetLabelScale = (labelScaleValue != 0.0) ? MAX(0.01, labelScaleValue) : 1.0;
        const CGFloat elementScaleValue = DYYYGetFloat(@"DYYYElementScale");
        const CGFloat targetElementScale = (elementScaleValue != 0.0) ? MAX(0.01, elementScaleValue) : 1.0;

        CGAffineTransform targetTransform = CGAffineTransformIdentity;
        CGFloat boundsWidth = self.bounds.size.width;
        CGFloat currentScale = 1.0;
        CGFloat targetHeight, tx, ty = 0;
        UIWindow *keyWindow = [DYYYUtils getActiveWindow];
        if (keyWindow && keyWindow.safeAreaInsets.bottom == 0) {
            targetHeight = gCurrentTabBarHeight - originalTabBarHeight;
        } else {
            targetHeight = gCurrentTabBarHeight;
        }

        if ([DYYYUtils containsSubviewOfClass:GuideViewClass inContainer:self]) {
            currentScale = targetLabelScale;
            tx = 0; // 中对齐
        } else if ([DYYYUtils containsSubviewOfClass:MuteViewClass inContainer:self]) {
            currentScale = targetElementScale;
            tx = (boundsWidth - boundsWidth * currentScale) / 2; // 右对齐
        } else if ([DYYYUtils containsSubviewOfClass:TagViewClass inContainer:self]) {
            currentScale = targetLabelScale;
            tx = (boundsWidth - boundsWidth * currentScale) / -2; // 左对齐
        }

        NSArray *subviews = [self.subviews copy];
        for (UIView *view in subviews) {
            CGFloat viewHeight = view.bounds.size.height;
            ty += (viewHeight - viewHeight * currentScale) / 2;
        }

        if (shouldShiftUp) {
            ty -= targetHeight;
        }
        targetTransform = CGAffineTransformMakeTranslation(0, -20);

        if (!CGAffineTransformEqualToTransform(self.transform, targetTransform)) {
            self.transform = targetTransform;
        }
    }
}

%end

%hook AWEStoryContainerCollectionView
- (void)layoutSubviews {
    %orig;
    if ([self.subviews count] == 2)
        return;

    // 获取 enableEnterProfile 属性来判断是否是主页
    id enableEnterProfile = [self valueForKey:@"enableEnterProfile"];
    BOOL isHome = (enableEnterProfile != nil && [enableEnterProfile boolValue]);

    // 检查是否在作者主页
    BOOL isAuthorProfile = NO;
    UIResponder *responder = self;
    while ((responder = [responder nextResponder])) {
        if ([NSStringFromClass([responder class]) containsString:@"UserHomeViewController"] || [NSStringFromClass([responder class]) containsString:@"ProfileViewController"]) {
            isAuthorProfile = YES;
            break;
        }
    }

    // 如果不是主页也不是作者主页，直接返回
    if (!isHome && !isAuthorProfile)
        return;

    for (UIView *subview in self.subviews) {
        if ([subview isKindOfClass:[UIView class]]) {
            UIView *nextResponder = (UIView *)subview.nextResponder;

            // 处理主页的情况
            if (isHome && [nextResponder isKindOfClass:%c(AWEPlayInteractionViewController)]) {
                UIViewController *awemeBaseViewController = [nextResponder valueForKey:@"awemeBaseViewController"];
                if (![awemeBaseViewController isKindOfClass:%c(AWEFeedCellViewController)]) {
                    continue;
                }

                CGRect frame = subview.frame;
                if (DYYYGetBool(@"DYYYEnableFullScreen")) {
                    frame.size.height = subview.superview.frame.size.height - gCurrentTabBarHeight;
                    subview.frame = frame;
                }
            }
            // 处理作者主页的情况
            else if (isAuthorProfile) {
                // 检查是否是作品图片
                BOOL isWorkImage = NO;

                // 可以通过检查子视图、标签或其他特性来确定是否是作品图片
                for (UIView *childView in subview.subviews) {
                    if ([NSStringFromClass([childView class]) containsString:@"ImageView"] || [NSStringFromClass([childView class]) containsString:@"ThumbnailView"]) {
                        isWorkImage = YES;
                        break;
                    }
                }

                if (isWorkImage) {
                    // 修复作者主页作品图片上移问题
                    CGRect frame = subview.frame;
                    frame.origin.y += gCurrentTabBarHeight;
                    subview.frame = frame;
                }
            }
        }
    }
}
%end

%hook AFDFastSpeedView
- (void)layoutSubviews {
    %orig;

    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYEnableFullScreen"]) {
        return;
    }

    static char kDYFastSpeedBgKey;
    NSArray *bgViews = objc_getAssociatedObject(self, &kDYFastSpeedBgKey);
    if (!bgViews) {
        NSMutableArray *tmp = [NSMutableArray array];
        for (UIView *subview in self.subviews) {
            if ([subview class] == [UIView class]) {
                [tmp addObject:subview];
            }
        }
        bgViews = [tmp copy];
        objc_setAssociatedObject(self, &kDYFastSpeedBgKey, bgViews, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIView *view in bgViews) {
        view.backgroundColor = [UIColor clearColor];
    }
}
%end

%hook TTPlayerView

- (void)layoutSubviews {
    %orig;
    UIView *parent = self.superview;
    if (parent) {
        parent.backgroundColor = self.backgroundColor;
    }
}

%end

%hook TTMetalView
- (void)setCenter:(CGPoint)center {
    BOOL shouldAdjust = NO;
    UIView *view = (UIView *)self;
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        CGFloat viewWidth = CGRectGetWidth(view.bounds);
        CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
        if (viewWidth + 0.5f >= screenWidth) {
            UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:view];
            Class playClass = %c(AWEPlayVideoViewController);
            if (playClass && [vc isKindOfClass:playClass]) {
                AWEPlayVideoViewController *playVC = (AWEPlayVideoViewController *)vc;
                AWEAwemeModel *model = playVC.model;
                if ([model respondsToSelector:@selector(isShowLandscapeEntryView)] && model.isShowLandscapeEntryView) {
                    shouldAdjust = YES;
                }
            }
        }
    }

    if (shouldAdjust) {
        CGFloat offset = gCurrentTabBarHeight > 0 ? gCurrentTabBarHeight : originalTabBarHeight;
        if (offset > 0) {
            center.y -= offset * 0.5;
        }
    }

    %orig(center);
}
%end

%hook TTMetalViewNew
- (void)setCenter:(CGPoint)center {
    BOOL shouldAdjust = NO;
    UIView *view = (UIView *)self;
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        CGFloat viewWidth = CGRectGetWidth(view.bounds);
        CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
        if (viewWidth + 0.5f >= screenWidth) {
            UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:view];
            Class playClass = %c(AWEPlayVideoViewController);
            if (playClass && [vc isKindOfClass:playClass]) {
                AWEPlayVideoViewController *playVC = (AWEPlayVideoViewController *)vc;
                AWEAwemeModel *model = playVC.model;
                if ([model respondsToSelector:@selector(isShowLandscapeEntryView)] && model.isShowLandscapeEntryView) {
                    shouldAdjust = YES;
                }
            }
        }
    }

    if (shouldAdjust) {
        CGFloat offset = gCurrentTabBarHeight > 0 ? gCurrentTabBarHeight : originalTabBarHeight;
        if (offset > 0) {
            center.y -= offset * 0.5;
        }
    }

    %orig(center);
}
%end

%hook TTMetalViewVP
- (void)setCenter:(CGPoint)center {
    BOOL shouldAdjust = NO;
    UIView *view = (UIView *)self;
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        CGFloat viewWidth = CGRectGetWidth(view.bounds);
        CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
        if (viewWidth + 0.5f >= screenWidth) {
            UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:view];
            Class playClass = %c(AWEPlayVideoViewController);
            if (playClass && [vc isKindOfClass:playClass]) {
                AWEPlayVideoViewController *playVC = (AWEPlayVideoViewController *)vc;
                AWEAwemeModel *model = playVC.model;
                if ([model respondsToSelector:@selector(isShowLandscapeEntryView)] && model.isShowLandscapeEntryView) {
                    shouldAdjust = YES;
                }
            }
        }
    }

    if (shouldAdjust) {
        CGFloat offset = gCurrentTabBarHeight > 0 ? gCurrentTabBarHeight : originalTabBarHeight;
        if (offset > 0) {
            center.y -= offset * 0.5;
        }
    }

    %orig(center);
}
%end

// 隐藏图片滑条
%hook AWEStoryProgressContainerView
- (void)setCenter:(CGPoint)center {
    UIViewController *vc = [DYYYUtils firstAvailableViewControllerFromView:self];
    if ([vc isKindOfClass:NSClassFromString(@"AWEFeedPlayControlImpl.PureModePageCellViewController")] && DYYYGetBool(@"DYYYEnableFullScreen")) {
        center.y -= gCurrentTabBarHeight;
    }
    %orig(center);
}

- (BOOL)isHidden {
    BOOL originalValue = %orig;
    BOOL customHide = DYYYGetBool(@"DYYYHideDotsIndicator");
    return originalValue || customHide;
}

- (void)setHidden:(BOOL)hidden {
    BOOL forceHide = DYYYGetBool(@"DYYYHideDotsIndicator");
    %orig(forceHide ? YES : hidden);
}
%end

%hook AWELandscapeFeedEntryView

- (void)setAlpha:(CGFloat)alpha {
    if (DYYYGetBool(@"DYYYRemoveEntry")) {
        %orig(0);
        return;
    }
    BOOL isApplyingGlobal = (dyyyGlobalTransparencyMutationDepth > 0);
    if (!isApplyingGlobal) {
        objc_setAssociatedObject(self, &kDYYYGlobalTransparencyBaseAlphaKey, @(alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat finalAlpha = alpha;
    if (!isApplyingGlobal && self.tag != DYYY_IGNORE_GLOBAL_ALPHA_TAG && gGlobalTransparency != kInvalidAlpha) {
        CGFloat clampedAlpha = MIN(MAX(alpha, 0.0), 1.0);
        finalAlpha = clampedAlpha * gGlobalTransparency;
    }

    if (fabs(self.alpha - finalAlpha) >= 0.01) {
        %orig(finalAlpha);
    }
}

- (CGSize)sizeThatFits:(CGSize)size {
    if (DYYYGetBool(@"DYYYRemoveEntry")) {
        return CGSizeZero;
    }
    return %orig;
}

- (void)didMoveToWindow {
    %orig;
    if (DYYYGetBool(@"DYYYRemoveEntry")) {
        self.alpha = 0;
    }
    if (self.window) {
        [self dyyy_applyGlobalTransparency];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dyyy_applyGlobalTransparency) name:kDYYYGlobalTransparencyDidChangeNotification object:nil];
    } else {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:kDYYYGlobalTransparencyDidChangeNotification object:nil];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    %orig;
}

- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYRemoveEntry")) {
        self.alpha = 0;
        return;
    }
    if (DYYYGetBool(@"DYYYHideEntry")) {
        for (UIView *subview in self.subviews) {
            subview.hidden = YES;
        }
        return;
    }

    if (self.superview) {
        [self.superview bringSubviewToFront:self];
    }

    NSString *scaleValue = [[NSUserDefaults standardUserDefaults] objectForKey:@"DYYYNicknameScale"];
    CGFloat scale = scaleValue.length > 0 ? [scaleValue floatValue] : 1.0;
    if (scale > 0 && scale != 1.0) {
        self.transform = CGAffineTransformMakeScale(scale, scale);
    } else {
        self.transform = CGAffineTransformIdentity;
    }
}

%end

%hook AWEAwemeDetailTableView

- (void)setFrame:(CGRect)frame {
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        CGFloat screenHeight = [UIScreen mainScreen].bounds.size.height;

        CGFloat remainder = fmod(frame.size.height, screenHeight);
        if (remainder != 0) {
            frame.size.height += (screenHeight - remainder);
        }
    }
    %orig(frame);
}

%end

%hook AWEMixVideoPanelMoreView

- (void)setFrame:(CGRect)frame {
    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        CGFloat targetY = frame.origin.y - gCurrentTabBarHeight;
        CGFloat screenHeightMinusGDiff = [UIScreen mainScreen].bounds.size.height - gCurrentTabBarHeight;

        CGFloat tolerance = 10.0;

        if (fabs(targetY - screenHeightMinusGDiff) <= tolerance) {
            frame.origin.y = targetY;
        }
    }
    %orig(frame);
}

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        self.backgroundColor = [UIColor clearColor];
    }
}

%end

%hook CommentInputContainerView

- (void)layoutSubviews {
    %orig;
    UIViewController *parentVC = nil;
    if ([self respondsToSelector:@selector(viewController)]) {
        id viewController = [self performSelector:@selector(viewController)];
        if ([viewController respondsToSelector:@selector(parentViewController)]) {
            parentVC = [viewController parentViewController];
        }
    }

    if (parentVC && ([parentVC isKindOfClass:%c(AWEAwemeDetailTableViewController)] || [parentVC isKindOfClass:%c(AWEAwemeDetailCellViewController)])) {
        static char kDYCommentHideCacheKey;
        UIView *target = objc_getAssociatedObject(self, &kDYCommentHideCacheKey);
        if (!target) {
            for (UIView *subview in [self subviews]) {
                if ([subview class] == [UIView class]) {
                    target = subview;
                    objc_setAssociatedObject(self, &kDYCommentHideCacheKey, target, OBJC_ASSOCIATION_ASSIGN);
                    break;
                }
            }
        }
        if (target) {
            target.hidden = ([(UIView *)self frame].size.height == gCurrentTabBarHeight);
        }
    }
}

%end

// 聊天视频底部评论框背景透明
%hook AWEIMFeedBottomQuickEmojiInputBar

- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYEnableFullScreen")) {
        UIView *parentView = self.superview;
        while (parentView) {
            if ([NSStringFromClass([parentView class]) isEqualToString:@"UIView"]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                  parentView.backgroundColor = [UIColor clearColor];
                  parentView.layer.backgroundColor = [UIColor clearColor].CGColor;
                  parentView.opaque = NO;
                });
                break;
            }
            parentView = parentView.superview;
        }
    }
}

%end

// 隐藏上次看到
%hook DUXPopover
- (void)layoutSubviews {
    %orig;

    if (!DYYYGetBool(@"DYYYHidePopover")) {
        return;
    }

    id rawContent = nil;
    @try {
        rawContent = [self valueForKey:@"content"];
    } @catch (__unused NSException *e) {
        return;
    }

    NSString *text = [rawContent isKindOfClass:NSString.class] ? (NSString *)rawContent : [rawContent description];

    if ([text containsString:@"上次看到"]) {
        self.hidden = YES;
        return;
    }
}
%end

%hook _TtC21AWEIncentiveSwiftImpl29IncentivePendantContainerView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHidePendantGroup")) {
        [self removeFromSuperview];
    }
}
%end

%hook UIImageView
- (void)setImage:(UIImage *)image {
    DYYYApplySDRDynamicRangeToImageView(self);
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self);
}

- (void)setHighlightedImage:(UIImage *)highlightedImage {
    DYYYApplySDRDynamicRangeToImageView(self);
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self);
}

- (void)setAnimationImages:(NSArray<UIImage *> *)animationImages {
    DYYYApplySDRDynamicRangeToImageView(self);
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self);
}

- (void)setHighlightedAnimationImages:(NSArray<UIImage *> *)highlightedAnimationImages {
    DYYYApplySDRDynamicRangeToImageView(self);
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self);
}

- (void)layoutSubviews {
    %orig;
    DYYYApplySDRDynamicRangeToImageView(self);
    if (DYYYGetBool(@"DYYYHideCommentDiscover")) {
        if (!self.accessibilityLabel) {
            UIView *parentView = self.superview;

            if (parentView && [parentView class] == [UIView class] && [parentView.accessibilityLabel isEqualToString:@"搜索"]) {
                self.hidden = YES;
            }

            else if (parentView && [NSStringFromClass([parentView class]) isEqualToString:@"AWESearchEntryHalfScreenElement"] && [parentView.accessibilityLabel isEqualToString:@"搜索"]) {
                self.hidden = YES;
            }
        }
    }
    return;
}
%end

// 移除极速版我的片面红包横幅
%hook AWELuckyCatBannerView
- (id)initWithFrame:(CGRect)frame {
    return nil;
}

- (id)init {
    return nil;
}
%end

static NSString *const kHideRecentAppsKey = @"DYYYHideSidebarRecentApps";
static NSString *const kHideRecentUsersKey = @"DYYYHideSidebarRecentUsers";

%hook AWELeftSideBarModel

- (NSArray *)moduleModels {
    NSArray *originalModels = %orig;

    BOOL shouldHideRecentApps = DYYYGetBool(kHideRecentAppsKey);
    BOOL shouldHideRecentUsers = DYYYGetBool(kHideRecentUsersKey);

    if (!shouldHideRecentApps && !shouldHideRecentUsers) {
        return originalModels;
    }

    NSMutableArray *filteredModels = [NSMutableArray arrayWithCapacity:originalModels.count];

    for (id moduleModel in originalModels) {
        if ([moduleModel respondsToSelector:@selector(moduleID)]) {
            NSString *moduleID = [moduleModel moduleID];

            if (shouldHideRecentApps && [moduleID isEqualToString:@"recently_apps_module"]) {
                continue;
            }

            if (shouldHideRecentUsers && [moduleID isEqualToString:@"recently_users_module"]) {
                continue;
            }
        }

        id filteredModule = [self filterModuleItems:moduleModel];
        if (filteredModule) {
            [filteredModels addObject:filteredModule];
        }
    }

    return [filteredModels copy];
}

%new
- (id)filterModuleItems:(id)moduleModel {
    if (![moduleModel respondsToSelector:@selector(items)] || ![moduleModel respondsToSelector:@selector(moduleID)]) {
        return moduleModel;
    }

    NSString *moduleID = [moduleModel moduleID];
    NSArray *originalItems = [moduleModel items];

    if ([moduleID isEqualToString:@"top_area"]) {
        // 只保留天气、设置、扫一扫
        NSMutableArray *filteredItems = [NSMutableArray array];

        for (id item in originalItems) {
            if ([item respondsToSelector:@selector(businessType)]) {
                NSString *businessType = [item businessType];

                // 保留需要的组件
                if ([businessType isEqualToString:@"weather_time_tip_component"] || [businessType isEqualToString:@"setting_page_component"] ||
                    [businessType isEqualToString:@"top_area_vertical_cell"]) {
                    [filteredItems addObject:item];
                }
            }
        }

        // 创建新的模块对象，保持原有属性但更新items
        if ([moduleModel respondsToSelector:@selector(copy)]) {
            id newModule = [moduleModel copy];
            if ([newModule respondsToSelector:@selector(setItems:)]) {
                [newModule setItems:[filteredItems copy]];
            }
            return newModule;
        }
    }

    return moduleModel;
}

%end

@interface UIDropShadowView : UIView
@end

// 修复 ios26 模态透明效果
// %hook UIDropShadowView

// - (void)didMoveToSuperview {
//     %orig;

//     if (@available(iOS 26.0, *)) {
//         self.backgroundColor = UIColor.clearColor;
//         self.opaque = NO;
//     }
// }

// - (void)layoutSubviews {
//     %orig;

//     if (@available(iOS 26.0, *)) {
//         self.backgroundColor = UIColor.clearColor;
//         self.opaque = NO;
//     }
// }

// - (void)setBackgroundColor:(UIColor *)color {
//     if (@available(iOS 26.0, *)) {
//         %orig(UIColor.clearColor);
//         return;
//     }
//     %orig;
// }

// %end

%hook AFDViewedBottomView
- (void)layoutSubviews {
    %orig;

    if (DYYYGetBool(@"DYYYEnableFullScreen")) {

        self.backgroundColor = [UIColor clearColor];

        self.effectView.hidden = YES;
    }
}
%end

// 极速版红包激励挂件容器视图类组（移除逻辑）
%group IncentivePendantGroup
%hook AWEIncentiveSwiftImplDOUYINLite_IncentivePendantContainerView
- (void)layoutSubviews {
    %orig;
    if (DYYYGetBool(@"DYYYHidePendantGroup")) {
        [self removeFromSuperview];
    }
}
%end
%end

// View scaling fix when comment blur is enabled
%group BDMultiContentImageViewGroup
%hook BDMultiContentContainer_ImageContentView

- (void)setTransform:(CGAffineTransform)transform {
    if (DYYYGetBool(@"DYYYEnableCommentBlur")) {
        return;
    }
    %orig(transform);
}

%end
%end

%hook AWEStoryContainerCollectionView

- (void)setFrame:(CGRect)frame {
    if (DYYYGetBool(@"DYYYEnableCommentBlur")) {
        if (frame.origin.y != 0) {
            return;
        }
    }
    %orig(frame);
}

%end

%hook AWEDPlayerProgressContainerView

- (void)layoutSubviews {
    %orig;
    DYYYApplyFloatClearProgressStateToView(self);

    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"DYYYEnableFullScreen"]) {
        return;
    }

    for (UIView *subview in self.subviews) {
        if ([subview isMemberOfClass:[UIView class]]) {
            UIColor *bgColor = subview.backgroundColor;
            if (bgColor) {
                CGFloat h, s, v, a;
                if ([bgColor getHue:&h saturation:&s brightness:&v alpha:&a]) {
                    if (v < 0.2) {
                        subview.backgroundColor = [UIColor clearColor];
                    }
                }
            }
        }
    }
}

%end


// 隐藏键盘 AI
static __weak UIView *cachedHideView = nil;
static void hideParentViewsSubviews(UIView *view) {
    if (!view)
        return;
    UIView *parentView = [view superview];
    if (!parentView)
        return;
    UIView *grandParentView = [parentView superview];
    if (!grandParentView)
        return;
    UIView *greatGrandParentView = [grandParentView superview];
    if (!greatGrandParentView)
        return;
    cachedHideView = greatGrandParentView;
    for (UIView *subview in greatGrandParentView.subviews) {
        subview.hidden = YES;
    }
}

// 递归查找目标视图
static void findTargetViewInView(UIView *view) {
    if (cachedHideView)
        return;
    if ([view isKindOfClass:NSClassFromString(@"AWESearchKeyboardVoiceSearchEntranceView")]) {
        hideParentViewsSubviews(view);
        return;
    }
    for (UIView *subview in view.subviews) {
        findTargetViewInView(subview);
        if (cachedHideView)
            break;
    }
}

// ===== ❌ 已废弃 & 已移除：MediaRemote 私有 C 层 inline hook（会闪退，勿恢复）=====
// v5(3cf1722) 曾用 MSHookFunction 挂 MRMediaRemoteSetCanBeNowPlayingApplication /
// MRMediaRemoteSetNowPlayingApplicationOverrideEnabled，结果【点开抖音即闪退】。
// 崩溃日志铁证（Aweme-2026-09-20-175451.ips，bug_type 309）：
//   #0 MRMediaRemoteSetCanBeNowPlayingApplication  @ MediaRemote
//      fault addr 0x1acd8da38 = MediaRemote base 0x1acd13000 + 0x7aa38  ← 崩在系统框架自己的代码页
//   #1 __MRMediaRemoteSetCanBeNowPlayingApplication @ MediaRemote
//   #2 -[UIApplication beginReceivingRemoteControlEvents] @ UIKitCore
//   EXC_BAD_ACCESS / SIGBUS / KERN_PROTECTION_FAILURE
// 根因：arm64e(A16) 上，MSHookFunction 去 inline patch **dyld 共享缓存里的系统函数**是死路——
//   改写的是系统框架的 __TEXT 页，执行即触发保护错误；且该函数会被 UIKit 在启动期调用。
// 结论：**永远不要用 MSHookFunction 去打 dyld 共享缓存中的系统私有 C 函数**（fishhook 也不行，
//   它只对 lazy-bind GOT 生效，UIKit 内部是直接跳转）。此路已封死，勿再尝试。
// 另注：崩溃栈恰好说明 beginReceivingRemoteControlEvents 内部会调它 —— 那是系统【启用】
//   远程控制（传 1），并不是撤身份，本来就不是我们要拦的目标。

// ================= 【v81】图片内存缓存上限 =================
// 实测抖音自己设的 BDImageCacheConfig（v80 运行时读到的真实值）：
//   memorySizeLimit            = 328MB
//   memoryCountLimit           = UINT_MAX   （对象数完全不限）
//   singleImageMemorySizeLimit = ULONG_MAX  （单图不限，原图直接进内存）
// 这里统一压到保守值：总上限 96MB、单图上限 8MB、对象数 3000。
//
// 【v83】v81/v82 的兜底路径其实压在空处，v82 日志给了铁证：
//   [imgcache] 限制已应用 ... totalCost=0.0MB totalCostLimit=0.0MB mcCls=BDImageCompositedMemoryCache
//   [imgcache] memoryCache 属性表 enableLRUFlag=0 defaultCache=<BDImageNSCache> largeImageCache=nil ...
//   => memoryCache 的真实类是 BDImageCompositedMemoryCache，它只是"组合壳"，本身没有
//      totalCostLimit 这个属性（读回来恒为 0），设了也不管用。
//      真正的缓存在壳里的三个子缓存：defaultCache / largeImageCache / animatedImageCache，
//      都是 BDImageNSCache（NSCache 子类），淘汰只认它们自己的 totalCostLimit / countLimit。
//   另外 config 里 enableLRU=0 —— 抖音根本没启用 LRU 那套，所以 memorySizeLimit 也未必参与淘汰。
//   => v83 三层一起压：config（配置源）+ 壳（有就设）+ 三个子缓存（真正生效的那层）。
#define DYYY_IMG_MEM_LIMIT_BYTES ((NSUInteger)96 * 1024ULL * 1024ULL)
#define DYYY_IMG_SINGLE_LIMIT_BYTES ((NSUInteger)8 * 1024ULL * 1024ULL)
#define DYYY_IMG_COUNT_LIMIT ((NSUInteger)3000)

static BOOL DYYYImgCacheLimitOn(void) {
    return DYYYGetBool(@"DYYYLimitImageCache");
}

// 把上限写到「某一个」缓存对象上。
// NSCache 子类（BDImageNSCache）一定有 totalCostLimit / countLimit 两个属性，
// 先走 respondsToSelector，不行再走 KVC，两条都不成就返回 NO（绝不强设，避免崩）。
static BOOL DYYYImgCacheClampOne(id cache) {
    if (!cache || !DYYYImgCacheLimitOn()) {
        return NO;
    }
    BOOL ok = NO;
    SEL costSel = NSSelectorFromString(@"setTotalCostLimit:");
    if ([cache respondsToSelector:costSel]) {
        ((void(*)(id, SEL, NSUInteger))objc_msgSend)(cache, costSel, DYYY_IMG_MEM_LIMIT_BYTES);
        ok = YES;
    }
    SEL cntSel = NSSelectorFromString(@"setCountLimit:");
    if ([cache respondsToSelector:cntSel]) {
        ((void(*)(id, SEL, NSUInteger))objc_msgSend)(cache, cntSel, DYYY_IMG_COUNT_LIMIT);
        ok = YES;
    }
    if (!ok) {
        @try {
            [cache setValue:@(DYYY_IMG_MEM_LIMIT_BYTES) forKey:@"totalCostLimit"];
            [cache setValue:@(DYYY_IMG_COUNT_LIMIT) forKey:@"countLimit"];
            ok = YES;
        } @catch (__unused NSException *e) {
            ok = NO;
        }
    }
    return ok;
}

// 读回校验：类名 + 当前上限（NSCache 的 totalCostLimit / countLimit 是标准属性，KVC 直读）
static NSString *DYYYImgCacheDescribe(id cache) {
    if (!cache) {
        return @"nil";
    }
    id limit = nil, cntLimit = nil;
    @try {
        limit = [cache valueForKey:@"totalCostLimit"];
    } @catch (__unused NSException *e) {
        limit = nil;
    }
    @try {
        cntLimit = [cache valueForKey:@"countLimit"];
    } @catch (__unused NSException *e) {
        cntLimit = nil;
    }
    return [NSString stringWithFormat:@"<%@ limit=%@ cnt=%@>",
                                      NSStringFromClass([cache class]),
                                      limit ?: @"?",
                                      cntLimit ?: @"?"];
}

// 兜底路径（v83 起是真正生效的那条）：把上限写到 memoryCache 壳里的三个子缓存上
static void DYYYImgCacheApplyLimit(void) {
    if (!DYYYImgCacheLimitOn()) {
        return;
    }
    Class cls = NSClassFromString(@"BDImageCache");
    if (!cls) {
        return;
    }
    SEL sharedSel = NSSelectorFromString(@"sharedImageCache");
    if (![cls respondsToSelector:sharedSel]) {
        return;
    }
    id cache = ((id(*)(id, SEL))objc_msgSend)(cls, sharedSel);
    if (!cache) {
        return;
    }
    id mc = nil;
    @try {
        mc = [cache valueForKey:@"memoryCache"];
    } @catch (__unused NSException *e) {
        mc = nil;
    }
    if (!mc) {
        return;
    }

    // ① 壳本身：BDImageCompositedMemoryCache 通常没有这两个属性，设不上也无所谓（返回 NO）
    DYYYImgCacheClampOne(mc);

    // ② 真正管淘汰的三个子缓存。大图/动图缓存是懒建的，现在是 nil 也照常记录；
    //    之后建出来的实例由 BDImageNSCache 的 init hook 直接压上（事件驱动，不靠复查）。
    NSArray<NSString *> *subKeys = @[ @"defaultCache", @"largeImageCache", @"animatedImageCache" ];
    NSMutableArray<id> *subs = [NSMutableArray arrayWithCapacity:subKeys.count];
    for (NSString *key in subKeys) {
        id sub = nil;
        @try {
            sub = [mc valueForKey:key];
        } @catch (__unused NSException *e) {
            sub = nil;
        }
        if (sub) {
            DYYYImgCacheClampOne(sub);
        }
        [subs addObject:sub ?: [NSNull null]];
    }

    // 只在首次应用、以及子缓存个数发生变化时（懒建出来了）打一行，避免刷屏
    static NSUInteger lastCount = (NSUInteger)-1;
    NSUInteger nowCount = 0;
    for (id s in subs) {
        if (s != [NSNull null]) {
            nowCount++;
        }
    }
    if (nowCount == lastCount) {
        return;
    }
    lastCount = nowCount;
    if (!DYYYDiagOn()) {
        return;
    }
    NSMutableString *line = [NSMutableString stringWithFormat:
                             @"[imgcache] 限制已应用 总上限=%luMB 单图上限=%luMB 对象数=%lu 生效子缓存=%lu",
                             (unsigned long)(DYYY_IMG_MEM_LIMIT_BYTES / 1048576ULL),
                             (unsigned long)(DYYY_IMG_SINGLE_LIMIT_BYTES / 1048576ULL),
                             (unsigned long)DYYY_IMG_COUNT_LIMIT, (unsigned long)nowCount];
    [line appendFormat:@" | memoryCache=%@", DYYYImgCacheDescribe(mc)];
    for (NSUInteger i = 0; i < subKeys.count; i++) {
        id s = subs[i];
        [line appendFormat:@" | %@=%@", subKeys[i],
                          (s == [NSNull null]) ? @"nil" : DYYYImgCacheDescribe(s)];
    }
    DYYYSpeedDiag(line);
}

// 主路径：抖音每次给 config 赋值都在这里被压住。之后谁重建 config 都跑不掉。
@interface BDImageCacheConfig : NSObject
- (void)setMemorySizeLimit:(NSUInteger)v;
- (void)setMemoryCountLimit:(NSUInteger)v;
- (void)setSingleImageMemorySizeLimit:(NSUInteger)v;
@end

%group DYYYImgCacheLimitGroup
%hook BDImageCacheConfig

- (void)setMemorySizeLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_MEM_LIMIT_BYTES) {
        v = DYYY_IMG_MEM_LIMIT_BYTES;
    }
    %orig(v);
}

- (void)setMemoryCountLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_COUNT_LIMIT) {
        v = DYYY_IMG_COUNT_LIMIT;
    }
    %orig(v);
}

- (void)setSingleImageMemorySizeLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_SINGLE_LIMIT_BYTES) {
        v = DYYY_IMG_SINGLE_LIMIT_BYTES;
    }
    %orig(v);
}

%end
%end

// 【v83】真正生效的那层：抖音直接给子缓存（NSCache 子类）设上限时也压住。
// BDImageNSCache 是 defaultCache 的真实类；BDMemoryCache 是 BDWebImage 里同源的另一个名字。
// 两个类各一个判断，存在才挂，避免某一版没有某个类把 import 连累崩掉。
@interface BDImageNSCache : NSObject
- (void)setTotalCostLimit:(NSUInteger)v;
- (void)setCountLimit:(NSUInteger)v;
@end

@interface BDMemoryCache : NSObject
- (void)setTotalCostLimit:(NSUInteger)v;
- (void)setCountLimit:(NSUInteger)v;
@end

%group DYYYImgCacheNSCacheLimitGroup
%hook BDImageNSCache

// 事件驱动：这个缓存实例一被创建就把上限压上（大图/动图缓存是懒建的，
// 靠定时复查有可能错过，建的时候直接压最稳，也不增加任何轮询开销）
- (instancetype)init {
    self = %orig;
    if (self) {
        DYYYImgCacheClampOne(self);
    }
    return self;
}

- (instancetype)initWithName:(NSString *)name {
    self = %orig;
    if (self) {
        DYYYImgCacheClampOne(self);
    }
    return self;
}

- (void)setTotalCostLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_MEM_LIMIT_BYTES) {
        v = DYYY_IMG_MEM_LIMIT_BYTES;
    }
    %orig(v);
}

- (void)setCountLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_COUNT_LIMIT) {
        v = DYYY_IMG_COUNT_LIMIT;
    }
    %orig(v);
}

%end
%end

%group DYYYImgCacheBDMemoryLimitGroup
%hook BDMemoryCache

- (void)setTotalCostLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_MEM_LIMIT_BYTES) {
        v = DYYY_IMG_MEM_LIMIT_BYTES;
    }
    %orig(v);
}

- (void)setCountLimit:(NSUInteger)v {
    if (DYYYImgCacheLimitOn() && v > DYYY_IMG_COUNT_LIMIT) {
        v = DYYY_IMG_COUNT_LIMIT;
    }
    %orig(v);
}

%end
%end



// ================= 【v85】彻底禁用 WebView =================
// 实测依据（AwemeCore 二进制 + CocoaTop）：
//   `WKProcessPool` 命中 4 次 ⇒ 抖音显式分了 4 个渲染进程池，于是常驻 4 个
//   com.apple.WebKit.WebContent 进程（69.4 + 19.8 + 19.5 + 19.7 MB ≈ 130MB）。
// 谁在建：AWEWebViewPool / AWEWebViewPreloadManager / AWEWebViewPrefetchManager /
//   AWEAdWebViewPreloadAdapter（_feedAdWebViewPreloadDict、_searchAdWebViewPreloadDict、
//   _liveAdWebViewPreloadDict 三套广告落地页预加载）/ CSJWebViewPoolManager（穿山甲）/
//   BDWebViewPreloadManager / IESLiveWebViewPool / BDPWKGameWebviewPreloadManager。
//   ⇒ 不是用户点网页，是**提前把广告落地页渲染进程起好**，防白屏掉转化。
//
// 本机用途只是看视频、付款走极速版 ⇒ 这些 WebView 一律没用，直接掐死。
//
// ⚠️ v85 实测结论（2026-10-30，血的教训）：**init 返回 nil 的方案对抖音必崩**。
//   日志证据：启动 3 秒内 addSubview:nil 刷了 12 条，而 [webview] 拦截#N 一条都没有
//   —— 说明命中的是 DYYYNoWebViewSwizzleOwnInits（它静默 return nil，没打日志），
//   抖音拿到 nil 后不但没判空，还把 nil 继续塞进视图层级/布局链路，随后 EXC 闪退。
//   抖音的 AWE/BDWebView 容器代码假设 webView 一定非 nil，这条路走不通。
//
// v86 定的正解（iOS 社区/工程上的唯一稳法）：**不去拦 WKWebView 本身，改拦「谁在建它」**。
//   ① WKWebView 的 init 一律放行（给它真对象，不崩），但所有 load*/evaluateJavaScript 置空
//      ⇒ 进程即使起来也永远不渲染任何页面，没有内容内存。
//   ② 把所有「预加载 / 预取」管理器的方法整体废掉（按 sel 名关键字 + 返回类型自动生成空实现）
//      ⇒ 广告落地页、webview 池预热这些进程根本就不再被创建 —— 这才是真正省内存的源头。
//   ③ 绝不再碰 UIView 的 addSubview（全局 hook 影响整个 App，风险与收益完全不成比例）。

@interface WKWebView : UIView
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)configuration;
- (instancetype)initWithCoder:(NSCoder *)coder;
- (id)loadRequest:(id)request;
- (id)loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL;
- (id)loadFileURL:(NSURL *)URL allowingReadAccessToURL:(NSURL *)readAccessURL;
- (id)loadData:(NSData *)data MIMEType:(NSString *)MIMEType
    characterEncodingName:(NSString *)characterEncodingName baseURL:(NSURL *)baseURL;
@end

// 【v87】进程池：iOS 里 WebContent 进程是**按 WKProcessPool 分的**，
//   而 WKWebViewConfiguration 的 processPool 默认值是「一个新的池」——
//   于是 AWE 启动时 new 5 个 config 就必然拉起 5 个 WebContent（实测每个 ~20MB 空壳）。
//   把池收敛成全局唯一一个，5 个空壳立刻合并成 1 个（官方支持的合法用法，不做任何 hack）。
@interface WKProcessPool : NSObject
@end

@interface WKWebViewConfiguration : NSObject
- (id)processPool;
- (void)setProcessPool:(id)pool;
@end

static BOOL DYYYNoWebViewOn(void) {
    return DYYYGetBool(@"DYYYDisableWebView");
}

static volatile int32_t dyyyWebViewBlocked = 0;

// 只记前 12 次（callStackSymbols 不便宜），带调用方类名，方便核对是哪个 manager 在建
static void DYYYNoWebViewLog(NSString *what) {
    if (!DYYYDiagOn()) {
        return;
    }
    int32_t n = __sync_add_and_fetch(&dyyyWebViewBlocked, 1);
    if (n > 12) {
        return;
    }
    NSString *caller = @"?";
    for (NSString *line in [NSThread callStackSymbols]) {
        if ([line containsString:@"DYYY"]) {
            continue;
        }
        if ([line containsString:@"WKWebView"] || [line containsString:@"WebKit"]) {
            continue;
        }
        BOOL hit = NO;
        for (NSString *kw in @[ @"AWE", @"CSJ", @"BDP", @"IES", @"Puzzle", @"Aweme", @"BDWebView" ]) {
            if ([line containsString:kw]) {
                hit = YES;
                break;
            }
        }
        if (hit) {
            caller = line;
            break;
        }
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 拦截#%d %@ 调用方=%@", (int)n, what, caller]);
}

// 【v87】完整调用栈：只对前 3 次 WKWebView 创建打印 16 帧。
//   v86 只打了「第一个含 AWE 的栈行」，结果得到一个伪符号（最近符号 + 巨大偏移），
//   根本看不出是谁建的。要定位就得多帧。
static volatile int32_t dyyyWebViewStackCount = 0;
static void DYYYNoWebViewLogStack(NSString *what) {
    if (!DYYYDiagOn()) {
        return;
    }
    int32_t n = __sync_add_and_fetch(&dyyyWebViewStackCount, 1);
    if (n > 3) {
        return;
    }
    NSArray *syms = [NSThread callStackSymbols];
    NSMutableString *buf = [NSMutableString string];
    NSUInteger limit = MIN(syms.count, (NSUInteger)16);
    for (NSUInteger i = 1; i < limit; i++) {
        [buf appendFormat:@"\n    #%lu %@", (unsigned long)i, syms[i]];
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 创建栈#%d %@%@", (int)n, what, buf]);
}

// ============ v87 的进程池合并方案：已废弃（实测必崩） ============
//
// v87 曾把 `-[WKProcessPool init]` 改成返回全局单例，想让 5 个池合并成 1 个。
// 实机崩溃栈（Aweme-2026-10-30-172119.ips）铁证如下，自下往上读：
//
//   -[WKWebView initWithFrame:]
//     -[WKWebView _initializeWithConfiguration:]
//       -[WKWebViewConfiguration copyWithZone:]
//         -[WKWebViewConfiguration processPool]
//           -[WKProcessPool dealloc]                    ← 开始析构一个半初始化的池
//             WebKit::WebProcessPool::~WebProcessPool()
//               WebKit::WebProcessCache::clear()        ← EXC_BAD_ACCESS at 0x8
//
// 原因：`[[WKProcessPool alloc] init]` 里 alloc 已经产出一个真实对象，init 返回单例后
//   ARC 会立刻释放那个「刚 alloc 出来的对象」。它是个**没走完 init 的空壳**，
//   内部 WebKit::WebProcessPool 指针还是 null，dealloc 一进去就解引用空指针 +8。
//   ⇒ 单例化 init 这条路的崩溃是 100% 必现的，与「什么时候用到池」无关。
//
// 结论：进程池对象**绝对不能碰身份**（不能改 init 返回值，也不能强改 setProcessPool:）。
//   v88 起彻底移除这两处 hook，改走下面「创建后回收进程」的方案。


// ============ v89 核心：掐掉「预热」和「进程缓存」，不再 kill ============
//
// v88 实机数据（2026-10-30 17:30，p35770）把机制彻底暴露了：
//   · 09:30:45~48 建 #1~#5，09:30:48~53 杀了 #1~#5  → 老板看到「建 5 个，杀到剩 1 个」
//   · 09:31:21 起变成**每 15 秒稳定回收一次**（#6→#15，全部同一节奏），
//     而这段时间里 initWithFrame: 只打到 #12 就不再新增
//     ⇒ 不是抖音在重建，是**同一个 webview 的 WebContent 进程被 WebKit 反复回填**。
//
// 情报来自同一次日志里 dump 出来的 WKProcessPool 私有 SEL：
//   _warmInitialProcess / _hasPrewarmedWebProcess / _prewarmedProcessIdentifier
//   _processCacheSize / _processCacheCapacity / _clearWebProcessCache
//   _webProcessCount / _webPageContentProcessCount / _terminateAllWebContentProcesses
//
// 结论：
//   ① 每个 WKProcessPool 初始化时会 _warmInitialProcess —— 预热一个 WebContent 进程。
//      抖音建了 5 个池（5 个 config），于是白拿 5 个空壳进程。**这才是「没 load 也有进程」的真凶**，
//      跟拦不拦 load 一点关系都没有。
//   ② 我们 kill 掉之后，WebKit 的 WebProcessCache（容量默认 3~6）会立刻再回填一个，
//      这就是「每 15 秒新建-杀掉」循环的成因 —— **kill 是错的，它只是在跟缓存搏斗**。
//
// v89 对策：
//   ① 不再 kill（把 v88 的回收整段删掉）
//   ② _warmInitialProcess 直接空转 ⇒ 池初始化不再预热进程
//   ③ _processCacheCapacity 压成 0 ⇒ 空闲进程不缓存，用完即退
//   ④ 定时打 _webProcessCount / _prewarmedProcessIdentifier，直接在日志里看进程数，
//      不用再靠 CocoaTop 数
//   全程不改任何对象身份（不碰 init 返回值、不碰 setProcessPool:），所以不会出现 v87 那种崩。

// 把某个类**自己方法表里**指定名字的方法换成空实现（按 typeEncoding 生成返回值，
// 不硬编码签名）。只翻自身方法表，绝不碰父类 —— 和 v86 预加载器那套同一原则。
static IMP DYYYEmptyIMPForReturnType(const char *encoding);   // 定义在 v86 段，前置声明

static BOOL DYYYNeuterOwnMethod(Class cls, const char *selName, const char **hitEncoding) {
    if (!cls || !selName) {
        return NO;
    }
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);
    if (!list) {
        return NO;
    }
    BOOL ok = NO;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *n = sel_getName(method_getName(list[i]));
        if (!n || strcmp(n, selName) != 0) {
            continue;
        }
        const char *enc = method_getTypeEncoding(list[i]);
        IMP imp = DYYYEmptyIMPForReturnType(enc);
        if (imp) {
            method_setImplementation(list[i], imp);
            if (hitEncoding) {
                *hitEncoding = enc;
            }
            ok = YES;
        }
        break;
    }
    free(list);
    return ok;
}

static __weak id dyyyAnyPool = nil;
static volatile int32_t dyyyPoolSeen = 0;

// 【v98】删掉 v89 起的「进程数(启动后 Ns)：本池 WebProcess=0 页面=0 缓存=0」诊断。
//   为什么删：_webProcessCount 只数「我们抓到的那个池」，抖音实际有 4~5 个独立池 ⇒
//   日志写 0/1 而 CocoaTop 摆 5 个，老板已经被这个假读数骗过一次。
//   现在验收只看 `launchctl list | grep -i webkit`（WebContent / Networking 是否为 0），
//   比池自报数靠谱得多；毒丸生效后这个读数恒为 0，留着纯噪音。

// ============ v90 核心：把 5~6 个 WKProcessPool 合成 1 个（安全做法） ============
//
// v89 实机数据（2026-10-30 17:41，p35841）证明了两件事：
//   ① 禁预热**真的生效**：`预热pid=0`、`缓存=0`、之前那个 15 秒 kill-回填循环彻底消失
//   ② 但 WebProcess 数**严格等于 WKWebView 数**（建 1 个→1，建 2 个→2，建 3 个→3）
//      ⇒ 进程不是预热来的，是**每个 WKWebView 各自那份 configuration.processPool
//        持有的 WebProcessProxy 实体化的**。抖音建 5~6 个 config（每个自带一个新池），
//        所以必然 5~6 个进程，跟 load 拦不拦依旧无关。
//
// 因此唯一能把 5~6 压成 1 的办法：**让所有 configuration 共用同一个池**。
//   WebKit 的规则就是「同一个 WebProcessPool 下的多个 WKWebView 共享同一个 WebContent
//   进程」（Apple 文档里明确建议多 webview 共享 pool 以复用进程）。
//
// 为什么这次不会像 v87 那样崩：
//   v87 改的是 `-[WKProcessPool init]` 的**返回值**，导致 alloc 出来的半初始化对象被 ARC
//   释放、dealloc 解空指针（IPS 已证）。这次**完全不碰池对象的生命周期**，
//   只在 WKWebView 拿到 configuration、尚未初始化之前，把它的 `_processPool` ivar
//   直接指向已经存在的那个池。Shared pool 是 WebKit 设计内支持的用法，对象全部
//   正常存活，没有半初始化对象被释放的问题。
//
// 用 ivar 而不是 setProcessPool:：后者是私有 setter，可能带内部一致性检查/断言；
//   直接改已存在的 ivar 最接近「当初就设成这样」，且不需要知道方法名。

static Ivar dyyyCfgPoolIvar = NULL;
static volatile BOOL dyyyCfgIvarLooked = NO;
static id dyyySharedPoolRef = nil;            // strong：共享池必须一直活着
static volatile int32_t dyyyPoolAdoptCount = 0;

static Ivar DYYYConfigPoolIvar(void) {
    if (dyyyCfgIvarLooked) {
        return dyyyCfgPoolIvar;
    }
    dyyyCfgIvarLooked = YES;
    Class cls = objc_getClass("WKWebViewConfiguration");
    if (!cls) {
        return NULL;
    }
    unsigned int n = 0;
    Ivar *ivars = class_copyIvarList(cls, &n);
    if (!ivars) {
        return NULL;
    }
    NSMutableString *dump = [NSMutableString string];
    for (unsigned int i = 0; i < n; i++) {
        const char *nm = ivar_getName(ivars[i]);
        if (!nm) {
            continue;
        }
        if (dump.length < 400) {
            [dump appendFormat:@"%s ", nm];
        }
        if (!dyyyCfgPoolIvar && strstr(nm, "rocessPool")) {
            dyyyCfgPoolIvar = ivars[i];
            DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 找到池 ivar：%s", nm]);
        }
    }
    free(ivars);
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] WKWebViewConfiguration ivars：%@", dump]);
    if (!dyyyCfgPoolIvar) {
        DYYYSpeedDiag(@"[webview] 没找到池 ivar，池归并跳过（进程数不会降）");
    }
    return dyyyCfgPoolIvar;
}

// 在 WKWebView 初始化之前调用：把这份 configuration 的池换成全局共享池。
static void DYYYAdoptSharedPool(id configuration) {
    if (!configuration) {
        return;
    }
    Ivar iv = DYYYConfigPoolIvar();
    if (!iv) {
        return;
    }
    // 先用 getter 把池逼出来（第一次访问时 WebKit 是 lazy 创建的），再读 ivar
    id cur = nil;
    SEL sPool = sel_registerName("processPool");
    if ([configuration respondsToSelector:sPool]) {
        cur = ((id(*)(id, SEL))objc_msgSend)(configuration, sPool);
    }
    if (!cur) {
        cur = object_getIvar(configuration, iv);
    }
    if (!dyyySharedPoolRef) {
        if (!cur) {
            return;   // 还没有池，等下一个
        }
        dyyySharedPoolRef = cur;
        DYYYSpeedDiag(@"[webview] 已锁定共享池（后续 config 全部指向它）");
        return;
    }
    if (cur == dyyySharedPoolRef) {
        return;
    }
    // 【v95 ⚠️ 这里绝对不能写 object_setIvar —— v94 就是死在这一行】
    //
    // v94 崩溃（Aweme-2026-10-30-182326.ips，EXC_BAD_ACCESS / KERN_INVALID_ADDRESS at 0x0，
    //   崩在 objc_msgSend → lookUpImpOrForward，即「往一个 isa 已经被清掉的对象发消息」）：
    //   `_processPool` 在 WKWebViewConfiguration 里是 **ARC/CF 托管的强引用 ivar**。
    //   object_setIvar 只写指针、**不做 retain**，于是：
    //     ① 被换下来的旧池永远拿不到那个 release（泄漏，无害）；
    //     ② 新写进去的共享池**凭空多背了一次 release**（config dealloc 时会减引用）。
    //   归并第 2 次之后共享池的引用计数就被减穿了 → 池被提前 dealloc
    //   → 我们的 static 强引用变成野指针 → 下一次 WebKit 访问它就是 KERN_INVALID_ADDRESS。
    //   ⇒ 只要往别人的托管 ivar 里写指针，就必须自己补一次 retain；但即便补上去，
    //     v92 实机也早已证明**改 `_processPool` 对进程数毫无影响**（WebKit 建 page 用的是
    //     私有 `_pageConfiguration`），所以这条路「有害且无用」，直接废弃。
    //
    // 现在这里只做只读观察，真正的「不创建」交给大家庭池容量钳制（DYYYClampPoolCapacities）。
    int32_t n = __sync_add_and_fetch(&dyyyPoolAdoptCount, 1);
    if (n <= 4) {
        DYYYSpeedDiag([NSString stringWithFormat:
            @"[webview] 观察到第 %d 个独立池（只记录，不再改写 config）", (int)n]);
    }
}

// ============ v97：从「建了再杀」改成「让进程根本起不来」 ============
//
// v96 实机（p36268）两条硬结论：
//   ① `_close` + kill 这一刀是对的：回收#1~#5 在 4s / 18s / 38s 复查全是 `(已退出)`，
//      v95 那个「4s 就 relaunch 回来」的 36219 再也没出现。回收侧到此收工。
//   ② 但窗口外的 #7 / #9 还是老老实实起了 36280 / 36281 —— 说明**回收根本不解决创建**，
//      老板这句话是对的：「不建立空壳的方法就是拦截它建立空壳」。
//
// 那 WebContent 是谁拉起来的？把 v96 日志里 9 次拦截的调用方摊开看：
//   全部是同一个地址 `AwemeCore+270650372`，每次后面紧跟一条
//   `loadRequest:`（调用方 `kIronManSchemaHost+23025152`）。
//   而我们 loadRequest 早就返回 nil 了、`_warmInitialProcess` 也空转了，
//   进程照样在 init 之后 2 秒内起来 ⇒ **进程是 initWithFrame:configuration: 自己拉起来的**
//   （WebPageProxy 构造 → WebProcessPool::processForRegistrableDomain → fork WebContent）。
//
// 真能拦这一层的只有一个私有 SEL（v95 日志里已经把它列出来了）：
//   `-[WKProcessPool _makeNextWebProcessLaunchFailForTesting]`
//   它把池上的 `shouldMakeNextWebProcessLaunchFailForTesting` 置 true，
//   WebKit 在下一次真正 fork 进程时**直接返回失败**，不 fork、不建进程。
//   ⇒ 每次建 webview 前先设一次，进程就压根不会出现，不是「起来再杀」。
//
// 安全边界：它只影响「下一次启动」这一个 bool，不碰任何对象引用、不碰 page、不碰池生命周期；
//   万一某个系统版本没有这个 SEL，就自动退回 v96 的 close+kill 兜底（这条永远保留）。
static volatile int32_t dyyyLaunchFailCount = 0;
static volatile BOOL dyyyNoLaunchFailSel = NO;

// cfg 为 nil 时用已经拿到的池（loadRequest 等没有 config 的场合走这里）。
static void DYYYFailNextProcessLaunch(id configuration) {
    if (!DYYYNoWebViewOn()) {
        return;
    }
    id pool = nil;
    if (configuration) {
        SEL sPool = sel_registerName("processPool");
        if ([configuration respondsToSelector:sPool]) {
            pool = ((id(*)(id, SEL))objc_msgSend)(configuration, sPool);
        }
    }
    if (!pool) {
        pool = dyyyAnyPool ?: dyyySharedPoolRef;
    }
    if (!pool) {
        return;
    }
    SEL s = sel_registerName("_makeNextWebProcessLaunchFailForTesting");
    if (![pool respondsToSelector:s]) {
        if (!dyyyNoLaunchFailSel) {
            dyyyNoLaunchFailSel = YES;
            DYYYSpeedDiag(@"[webview] 本系统没有 _makeNextWebProcessLaunchFailForTesting，只能靠 close+kill 兜底");
        }
        return;
    }
    ((void (*)(id, SEL))objc_msgSend)(pool, s);
    int32_t n = __sync_add_and_fetch(&dyyyLaunchFailCount, 1);
    if (n <= 10) {
        DYYYSpeedDiag([NSString stringWithFormat:
            @"[webview] 第 %d 次设「下一次进程启动失败」（拦创建）", (int)n]);
    }
}

// ============ v91：把池归并提前到「configuration 创建那一刻」 ============
//
// v90 实机（2026-10-30 17:49，p35898）结论：
//   · 归并确实生效：`池归并#1` / `池归并#2` 都打出来了
//   · 稳态已经是 1 个进程：启动后 30s / 90s 都是 `WebProcess=1 页面=1 缓存=0 预热pid=0`
//   · 但启动头 10 秒还有 3 个：`进程数(创建后3s)：WebProcess=3`
//
// 为什么头几秒还有：v90 的归并发生在 `WKWebView initWithFrame:configuration:` 里，
//   那时**前几个 webview 已经绑在各自的旧池上并把进程实体化了**；归并只影响「之后」
//   新建的 webview，已经实体化的旧池进程要等那些 webview 自己释放才退。
//
// v91：把同一个动作提前到 `-[WKWebViewConfiguration init]` 之后 —— config 一创建就
//   指向共享池，于是从**第一个** webview 起就只有一份池，启动峰值也是 1 个进程。
//
// ⚠️ 两个必须守住的点：
//   ① 不能改 init 的返回值（v87 的死因：ARC 会释放 alloc 出来的半初始化对象，dealloc 崩）。
//      这里 %orig 之后原样返回，只在对象已完整初始化后改它内部的池引用。
//   ② 不能用 %hook -init 裸挂：若该类没自己实现 init，Logos 会把钩子挂到 NSObject 上，
//      全 App 所有对象的 init 都受影响。所以先翻自身方法表确认有 init 才装。

static IMP dyyyOrigCfgInit = NULL;
static volatile BOOL dyyyCfgHookTried = NO;

static id DYYYCfgInitHook(id self, SEL _cmd) {
    id r = ((id(*)(id, SEL))dyyyOrigCfgInit)(self, _cmd);
    if (r && DYYYNoWebViewOn()) {
        DYYYAdoptSharedPool(r);
    }
    return r;
}

static void DYYYInstallConfigInitHook(void) {
    if (dyyyCfgHookTried) {
        return;
    }
    dyyyCfgHookTried = YES;
    Class cls = objc_getClass("WKWebViewConfiguration");
    if (!cls) {
        DYYYSpeedDiag(@"[webview] WKWebViewConfiguration 类不存在，config 归并跳过");
        return;
    }
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);
    if (!list) {
        return;
    }
    Method target = NULL;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *n = sel_getName(method_getName(list[i]));
        if (n && strcmp(n, "init") == 0) {
            target = list[i];
            break;
        }
    }
    free(list);
    if (!target) {
        // 没自己实现 init ⇒ 绝不挂，否则等于 hook 了 NSObject 的 init
        DYYYSpeedDiag(@"[webview] WKWebViewConfiguration 未自己实现 init，config 归并跳过");
        return;
    }
    dyyyOrigCfgInit = method_setImplementation(target, (IMP)DYYYCfgInitHook);
    DYYYSpeedDiag(@"[webview] 已在 WKWebViewConfiguration init 处归并池（启动峰值也应为 1）");
}

// 【v93】`-[WKProcessPool _webProcessCount]` 只说「这个池自己」管几个进程，
//   v90/v91 归并后它自报 1、CocoaTop 里却摆着 5 个 —— 所以验收口径改成
//   **逐个 WKWebView 读它自己的 WebContent pid**（DYYYWebViewPID）。
//   pid 是硬证据：同一个 pid 出现在两个 webview 上 = 真的共用了一个进程；
//   建完就杀、几秒后再读 pid 变了 = 进程被重建（循环）；读回 0 = 进程已退。
static int DYYYWebViewPID(id wv);

// 【v92】copy 才是真正的拦截点。
//
// 老板实测：v90 之后跑 3 分钟，CocoaTop 里 5 个 WebContent 一直在，而池自报 WebProcess=1。
// 两个事实放一起只有一个解释：**归并被覆盖了**。
// v87 的崩溃栈已经给过线索 —— `-[WKWebView _initializeWithConfiguration:]` 里会
// `-[WKWebViewConfiguration copyWithZone:]`，而这一步会**重新处理 processPool**。
// 也就是说：我们在 init 时改好的池，进入 WKWebView 时又被 copy 出来的新池换掉了。
// ⇒ 必须在 copyWithZone: 之后再归并一次，才能保证 webview 真正拿到共享池。

static IMP dyyyOrigCfgCopy = NULL;
static volatile BOOL dyyyCfgCopyTried = NO;

static id DYYYCfgCopyHook(id self, SEL _cmd, NSZone *zone) {
    id r = ((id(*)(id, SEL, NSZone *))dyyyOrigCfgCopy)(self, _cmd, zone);
    if (r && DYYYNoWebViewOn()) {
        DYYYAdoptSharedPool(r);
    }
    return r;
}

static void DYYYInstallConfigCopyHook(void) {
    if (dyyyCfgCopyTried) {
        return;
    }
    dyyyCfgCopyTried = YES;
    Class cls = objc_getClass("WKWebViewConfiguration");
    if (!cls) {
        return;
    }
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);
    if (!list) {
        return;
    }
    Method target = NULL;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *n = sel_getName(method_getName(list[i]));
        if (n && strcmp(n, "copyWithZone:") == 0) {
            target = list[i];
            break;
        }
    }
    free(list);
    if (!target) {
        DYYYSpeedDiag(@"[webview] WKWebViewConfiguration 未自己实现 copyWithZone:，copy 归并跳过");
        return;
    }
    dyyyOrigCfgCopy = method_setImplementation(target, (IMP)DYYYCfgCopyHook);
    DYYYSpeedDiag(@"[webview] 已在 WKWebViewConfiguration copyWithZone: 处归并池");
}

// 装 v89 的两把刀：禁预热 + 缓存容量 0。用一个标志保证只装一次，
// 之后每次新建 pool 只顺手清一次缓存（method_setImplementation 反复设会不断生成 block）。
static volatile BOOL dyyyPoolTuned = NO;
static volatile BOOL dyyyPoolCacheCleared = NO;

static void DYYYWebViewPoolTune(void) {
    Class poolCls = objc_getClass("WKProcessPool");
    if (!poolCls) {
        return;
    }
    if (!dyyyPoolTuned) {
        // ① 禁掉「池初始化时预热一个 WebContent」—— 这是 5 个空壳进程的直接来源
        BOOL noWarm = DYYYNeuterOwnMethod(poolCls, "_warmInitialProcess", NULL);
        // ② 进程缓存容量压 0 —— 空闲进程不再被缓存回填，消除「kill 完又冒出来」的循环
        BOOL noCache = DYYYNeuterOwnMethod(poolCls, "_processCacheCapacity", NULL);
        if (noWarm || noCache) {
            dyyyPoolTuned = YES;
            DYYYSpeedDiag([NSString stringWithFormat:
                @"[webview] 池压制已生效：禁预热=%@ 缓存容量0=%@",
                noWarm ? @"是" : @"否(无此SEL)", noCache ? @"是" : @"否(无此SEL)"]);
        }
    }
    // ③ 拿到 pool 实例后清一次已存在的缓存（%ctor 阶段还没有实例，所以单独门控）
    if (!dyyyPoolCacheCleared && dyyyAnyPool) {
        SEL sClear = sel_registerName("_clearWebProcessCache");
        if ([dyyyAnyPool respondsToSelector:sClear]) {
            dyyyPoolCacheCleared = YES;
            ((void (*)(id, SEL))objc_msgSend)(dyyyAnyPool, sClear);
            DYYYSpeedDiag(@"[webview] 已清一次 WebProcessCache");
        }
    }
}


// 诊断：把 WKProcessPool 自身方法表里带 Cache/Process 的私有 SEL 打出来。
//   WebKit 的 WebProcessCache 会缓存空闲 WebContent 进程（默认 3~6 个），这是
//   「空壳进程一直挂着不走」的另一半原因；拿到真实 SEL 名后下一版可以精确关掉它，
//   而不是像 v87 那样去改池对象身份（那条路必崩）。
static void DYYYDumpProcessPoolSELs(void) {
    Class cls = objc_getClass("WKProcessPool");
    if (!cls) {
        return;
    }
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);
    if (!list) {
        return;
    }
    NSMutableString *hits = [NSMutableString string];
    for (unsigned int i = 0; i < cnt; i++) {
        const char *nm = sel_getName(method_getName(list[i]));
        if (!nm) {
            continue;
        }
        if (strstr(nm, "Cache") || strstr(nm, "Process")) {
            if (hits.length < 700) {
                [hits appendFormat:@"%s ", nm];
            }
        }
    }
    free(list);
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] WKProcessPool 私有 SEL：%@", hits]);
}


// ============ v86：把「预加载器」整体废掉（省内存的第二层） ============
//
// 为什么这样做而不是拦 init：
//   WKWebView 的 init 一旦返回 nil，调用方（AWE 的容器、穿山甲的广告落地页 Loader）
//   就会拿到 nil 继续往下跑，实测必崩。而「预加载器」这一层的语义本来就是
//   **可失败的最佳努力**：拿不到预热好的 webview，业务会自动走「现场创建」兜底，
//   不会崩。所以在这一层返回空，是既安全又真正省内存的位置。
//
// 实现：不硬编码每个方法签名（抖音版本一升就白干），改成
//   按 sel 名关键字匹配 + 按 method_getTypeEncoding 的返回类型自动生成空实现。
//   只碰名字里含 preload / prefetch 的方法，语义边界清楚，误伤面极小。

// 大小写无关的子串查找（不用 strcasestr —— 该符号在 iOS SDK 上不保证可见）
static BOOL DYYYNameHasKeyword(const char *name, const char *kw) {
    if (!name || !kw || !*kw) {
        return NO;
    }
    size_t nl = strlen(name);
    size_t kl = strlen(kw);
    if (kl > nl) {
        return NO;
    }
    for (size_t i = 0; i + kl <= nl; i++) {
        size_t j = 0;
        while (j < kl) {
            char a = name[i + j];
            char b = kw[j];
            if (a >= 'A' && a <= 'Z') {
                a = (char)(a - 'A' + 'a');
            }
            if (b >= 'A' && b <= 'Z') {
                b = (char)(b - 'A' + 'a');
            }
            if (a != b) {
                break;
            }
            j++;
        }
        if (j == kl) {
            return YES;
        }
    }
    return NO;
}

// 按返回类型生成空实现。
// 注意：block 不能写成可变参数（^id(id self, ...) 是非法语法），
//   统一只声明 (id self) —— arm64 上多出来的实参只落在没人读的寄存器里，安全。
//   结构体返回（'{' 开头）走 stret 约定，宁可不碰直接跳过。
static IMP DYYYEmptyIMPForReturnType(const char *encoding) {
    if (!encoding || !encoding[0]) {
        return NULL;
    }
    switch (encoding[0]) {
        case '@':   // 对象
        case '#':   // Class
        case ':':   // SEL
            return imp_implementationWithBlock(^id(id self) {
              return nil;
            });
        case 'v':   // void
            return imp_implementationWithBlock(^void(id self) {
            });
        case 'B':
        case 'c':
        case 'C':
            return imp_implementationWithBlock(^BOOL(id self) {
              return NO;
            });
        case 'q':
        case 'Q':
        case 'l':
        case 'L':
        case 'i':
        case 'I':
        case 's':
        case 'S':
            return imp_implementationWithBlock(^long(id self) {
              return 0;
            });
        case 'd':
            return imp_implementationWithBlock(^double(id self) {
              return 0.0;
            });
        case 'f':
            return imp_implementationWithBlock(^float(id self) {
              return 0.0f;
            });
        default:
            return NULL;
    }
}

// 返回被废掉的方法个数
static int DYYYNeuterPreloadMethodsInClass(Class cls) {
    if (!cls) {
        return 0;
    }
    int hit = 0;
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);   // 只取自己的方法表，绝不碰父类
    if (!list) {
        return 0;
    }
    for (unsigned int i = 0; i < cnt; i++) {
        const char *name = sel_getName(method_getName(list[i]));
        if (!name) {
            continue;
        }
        // 关键字：preload(ing) / prefetch
        if (!DYYYNameHasKeyword(name, "preload") && !DYYYNameHasKeyword(name, "prefetch")) {
            continue;
        }
        IMP imp = DYYYEmptyIMPForReturnType(method_getTypeEncoding(list[i]));
        if (imp) {
            method_setImplementation(list[i], imp);
            hit++;
        }
    }
    free(list);
    return hit;
}

// 已知在建 WebView / 预热 WebView 的类（v85 溯源所得，逐个真实类名，不做前缀扫描防误伤）
static const char *kDYYYWebViewPreloadClasses[] = {
    // AWE 主容器侧
    "AWEWebViewPreloadManager",
    "AWEWebViewPreloadContainer",
    "AWEWebViewPrefetchManager",
    "AWEWebViewGurdPreloadManager",
    "AWEWebViewPool",
    // 广告落地页预加载（4 个 WebContent 的主要来源）
    "AWEAdWebViewPreloadAdapter",
    "CSJWebViewPoolManager",
    // 通用 BDWebView
    "BDWebViewPreloadManager",
    "BDWebViewPreloadOperation",
    "BDWebViewPreloadTask",
    // 直播 / 小程序
    "IESLiveWebViewPool",
    "BDPWKGameWebviewPreloadManager",
    "BDPStarkWebviewPreloadManager",
};

static volatile BOOL dyyyPreloadersDone = NO;

static int DYYYNoWebViewKillPreloaders(void) {
    int total = 0;
    int clsHit = 0;
    NSMutableString *missing = [NSMutableString string];
    for (size_t i = 0; i < sizeof(kDYYYWebViewPreloadClasses) / sizeof(char *); i++) {
        Class cls = objc_getClass(kDYYYWebViewPreloadClasses[i]);
        if (!cls) {
            if (missing.length < 300) {
                [missing appendFormat:@"%s,", kDYYYWebViewPreloadClasses[i]];
            }
            continue;
        }
        int n = DYYYNeuterPreloadMethodsInClass(cls);
        if (n > 0) {
            clsHit++;
            total += n;
            DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 废掉预加载 %s 的 %d 个方法",
                                                     kDYYYWebViewPreloadClasses[i], n]);
        }
    }
    if (missing.length > 0) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 未找到的类：%@", missing]);
    }
    if (total > 0) {
        DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 预加载治理完成：%d 个类 / %d 个方法",
                                                 clsHit, total]);
    }
    return total;
}

// ⚠️ 时序：%ctor 跑的时候 AwemeCore 的类不一定已经注册好（objc_getClass 会返回 nil），
//   而预加载又发生在启动后几秒，所以分几档重试；一旦命中就停（幂等，重复设同一个 IMP 也无害）。
static void DYYYNoWebViewKillPreloadersRetry(void) {
    if (dyyyPreloadersDone) {
        return;
    }
    if (DYYYNoWebViewKillPreloaders() > 0) {
        dyyyPreloadersDone = YES;
    }
}

// 【v89】⚠️ 绝对不要 %hook -[WKProcessPool init]：万一它没自己实现 init，
//   Logos 会把钩子挂到 NSObject 的 init 上，全 App 所有对象的 init 都受影响（v85 同款雷）。
//   改成从 configuration 的只读 processPool 属性取实例 —— 零风险，也不需要 hook 池的任何方法。

// ============ v93：吞掉「进程已死」通知 + 建完回收一次 + 反查真凶 ============
//
// 老板的问题（4 个空壳：3 WebContent + 1 Networking）：
//   ① 再 kill 会不会又回到 15 秒循环？
//   ② 为什么拦不住创建？到底系统建的还是抖音建的？
//
// ② 的答案（已核实）：抖音不在前台时 launchctl 里一个 WebContent/Networking 都没有
//   ⇒ 不是系统常驻，是**抖音进程里的 WebKit 发起 XPC、launchd 执行 fork**。
//   抖音建 5 个 config（各带一个新池），而我们改的 `_processPool` 只是 ObjC 缓存字段，
//   WebKit 真正建 page 用的是 `_pageConfiguration` 那一层，所以"归并 8 次"只部分生效
//   （5 个进程 → 3 个）。要彻底不建，只能掐抖音那个**调用点**。
//
// ① 的答案：上次 15 秒循环的根因是 WebProcessCache 回填（v89 已压 0 + 禁预热，实测循环消失）。
//   剩下的唯一回填路径是「WebKit 把进程退出通知转给 delegate → 抖音收到后主动重建」。
//   ⇒ 本版把这层通知**全部吞掉**，让抖音根本不知道进程已经不在了，它就不会重建。
//
// 安全边界：只碰 WKWebView **自身方法表**，只置空「通知转发器」（返回 void），
//   不改任何对象状态、不碰池生命周期、不改 init 返回值。

static int DYYYWebViewPID(id wv) {
    if (!wv) {
        return 0;
    }
    // 不同系统版本命名不同，按可信度从高到低试
    const char *names[] = { "_processIdentifier", "_webProcessIdentifier", "_processIdentifierForTesting" };
    for (int i = 0; i < 3; i++) {
        SEL s = sel_registerName(names[i]);
        if ([wv respondsToSelector:s]) {
            int pid = ((int (*)(id, SEL))objc_msgSend)(wv, s);
            if (pid > 0) {
                return pid;
            }
        }
    }
    return 0;
}

// 吞掉所有「WebContent 进程已死 / 已退出 / 要重启」的通知转发方法。
// 为什么这样做是安全的：这些方法只有一个作用 —— 通知 delegate（抖音）。
//   把它们置空只是让抖音收不到"你的 webview 进程挂了"这条消息，
//   不会让 WebKit 内部状态错乱（我们自己已经在回收，本来就不需要它上报）。
static volatile BOOL dyyyDeathSwallowed = NO;

static void DYYYSwallowProcessDeathNotifications(void) {
    if (dyyyDeathSwallowed) {
        return;
    }
    Class cls = objc_getClass("WKWebView");
    if (!cls) {
        return;
    }
    dyyyDeathSwallowed = YES;
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);
    if (!list) {
        return;
    }
    NSMutableString *hits = [NSMutableString string];
    int n = 0;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *nm = sel_getName(method_getName(list[i]));
        if (!nm) {
            continue;
        }
        BOOL match = NO;
        if (DYYYNameHasKeyword(nm, "ProcessDidTerminate")) {
            match = YES;
        } else if (DYYYNameHasKeyword(nm, "ProcessDidExit")) {
            match = YES;
        } else if (DYYYNameHasKeyword(nm, "ContentProcessDidTerminate")) {
            match = YES;
        } else if (DYYYNameHasKeyword(nm, "ProcessRelaunch")) {
            match = YES;
        }
        if (!match) {
            continue;
        }
        IMP imp = DYYYEmptyIMPForReturnType(method_getTypeEncoding(list[i]));
        if (imp) {
            method_setImplementation(list[i], imp);
            n++;
            if (hits.length < 420) {
                [hits appendFormat:@"%s ", nm];
            }
        }
    }
    free(list);
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 已吞掉 %d 个进程死亡通知：%@", n, hits]);
    if (n == 0) {
        DYYYSpeedDiag(@"[webview] 没找到进程死亡通知方法（名字对不上，抖音可能仍会被通知）");
    }
}

// 把「会触发 WebKit 为 webview 实体化 page」的配置入口空转。
// 依据：v85 崩溃栈证明 -[WKWebView setCustomUserAgent:] 会直接摸 WebPageProxy（+0x170 野指针），
//   说明这条 setter 就会把 page 建起来。抖音建完 webview 必设 UA / inspectable，
//   这是「没 load 也会起进程」的常见触发器。空转它不返回 nil、不改对象，安全。
static void DYYYNeuterPageTouchingSetters(void) {
    Class cls = objc_getClass("WKWebView");
    if (!cls) {
        return;
    }
    const char *setters[] = { "setCustomUserAgent:", "setInspectable:", "_setPageLoadStateObserver:" };
    NSMutableString *hit = [NSMutableString string];
    for (size_t i = 0; i < sizeof(setters) / sizeof(char *); i++) {
        if (DYYYNeuterOwnMethod(cls, setters[i], NULL)) {
            if (hit.length < 200) {
                [hit appendFormat:@"%s ", setters[i]];
            }
        }
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 已空转 page 触发器：%@", hit.length ? hit : @"(无)"]);
}

static char kDYYYKilledKey;
static volatile int32_t dyyyKillCount = 0;
static volatile BOOL dyyyKillNoSel = NO;

// 【v94】只回收「启动批」，绝不再跟着抖音的补货定时器跑。
//
// v93 实机（p36069）时间线：
//   10:13:09  拦截#1~#5（启动批 5 个）
//   10:13:11~16  回收#1~#5         ⇒ 老板看到的「开头建四五个，后面只剩一个」
//   10:13:26 / 40 / 54 / 14:08  拦截#8~#11，每次间隔正好 14 秒
//   每次建成 2s 就回收            ⇒ 老板看到的「15 秒循环，杀一个建一个」
// 结论：**kill 就是循环的诱因** —— 抖音的 WebView 池在维持固定容量，
//   我们杀掉一个它就补一个，这不是「它在重建」，是「它在补货」。
//   ⇒ 只有启动那批（12 秒窗口内）值得杀，之后建的一律放行：
//     池自然填满后补货定时器自己就停了，稳态就是 1 个空壳（~20MB）。
static volatile NSTimeInterval dyyyFirstWebViewTime = 0;
static volatile int32_t dyyyKillSkipped = 0;

// 【v96】v95 实机（p36200 / p36212）留下的最后两个壳，来路已经查清：
//   ① `回收#1 后 4s：pid 36215 → 36219 (已重建!)` —— 这个是 **WebKit 自己拉回来的**。
//      `_killWebContentProcess` 只杀了进程，`WebPageProxy` 还挂着这个 page，
//      WebKit 发现进程没了就按 page 列表把它重新拉起来 ⇒ 杀进程根本断不了根。
//      ⇒ 必须先用 `-_close`（WebPageProxy::close，把 page 从进程里摘掉），再杀进程，
//        杀完就没有「为谁重启」的理由了。
//   ② ②是 v94 那个「12 秒窗口外一律保留」留下的 #8 空壳（pid 36225）。
//      当时保留它是怕跟池补货打成 15 秒循环；现在既然有了 `_close`，
//      杀掉就不再引发补货，这条保守策略可以撤掉 —— 改成「只放行抖音真在用的页面」。
static volatile int32_t dyyyClosedCount = 0;
static volatile int32_t dyyyRelaunchFixes = 0;

// 空壳判定：不在任何窗口层级 = 池里备用、没人看。
// 抖音真在展示的 webview（window / superview 非空）绝不碰，避免它拿着死 page 崩。
static BOOL DYYYIsBlankShell(id wv) {
    if (!wv) {
        return NO;
    }
    if ([wv isKindOfClass:[UIView class]]) {
        UIView *v = (UIView *)wv;
        if (v.window != nil || v.superview != nil) {
            return NO;
        }
    }
    return YES;
}

// 真正断链：`-_close` 让 WebPageProxy 关闭 page，之后杀进程**不会**被自动 relaunch。
// 返回类型是 id，但我们不取返回值（v85 就是改 init 返回值改崩的，这里一个字节都不改）。
static BOOL DYYYCloseWebPage(id wv) {
    SEL sClose = sel_registerName("_close");
    if (!wv || ![wv respondsToSelector:sClose]) {
        return NO;
    }
    ((void (*)(id, SEL))objc_msgSend)(wv, sClose);
    int32_t n = __sync_add_and_fetch(&dyyyClosedCount, 1);
    if (n <= 3) {
        DYYYSpeedDiag([NSString stringWithFormat:
            @"[webview] 已 _close 第 %d 个实例的 page（%@，断开 kill→自动 relaunch）",
            (int)n, DYYYIsBlankShell(wv) ? @"空壳" : @"在用"]);
    }
    return YES;
}

static void DYYYKillWebContentOnce(id wv) {
    if (!DYYYNoWebViewOn() || !wv) {
        return;
    }
    // 启动批窗口：以「第一个 WKWebView 创建时刻」为基准取 12 秒。
    // 【v96】窗口外**仍然不主动杀**（v93/v94 的教训：主动杀 → 抖音池补货 → 15 秒循环）。
    //   v95 剩下的第 2 个壳（pid 36219）不是我们杀的，是 WebKit 为「已 kill 但 page 还挂着」
    //   的实例自动 relaunch 出来的 —— 那个由 `_close` + 4s 自愈补刀收拾，不靠窗口外乱杀。
    NSTimeInterval t0 = dyyyFirstWebViewTime;
    if (t0 > 0 && CFAbsoluteTimeGetCurrent() - t0 > 12.0) {
        static volatile int32_t skipLog = 0;
        if (__sync_add_and_fetch(&skipLog, 1) <= 3) {
            DYYYSpeedDiag(@"[webview] 已过启动批窗口，不主动回收（避免触发池补货循环）");
        }
        if (__sync_add_and_fetch(&dyyyKillSkipped, 1) == 1) {
            DYYYSpeedDiag(@"[webview] 窗口外只剩 WebKit relaunch 一条路，交给 4s 自愈补刀");
        }
        return;
    }
    if (objc_getAssociatedObject(wv, &kDYYYKilledKey)) {
        return;
    }
    int pidBefore = DYYYWebViewPID(wv);
    if (pidBefore <= 0) {
        // 这个 webview 压根没把 WebContent 拉起来 —— v97 毒丸生效的正面读数。
        // 不打「已回收」标记，万一它后面真起了进程还能补一刀。
        static volatile int32_t noPidLog = 0;
        if (__sync_add_and_fetch(&noPidLog, 1) <= 8) {
            DYYYSpeedDiag(@"[webview] 本实例没有 WebContent 进程（毒丸生效，压根没 fork）");
        }
        return;
    }
    objc_setAssociatedObject(wv, &kDYYYKilledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    int32_t n = __sync_add_and_fetch(&dyyyKillCount, 1);
    if (n > 20) {
        if (n == 21) {
            DYYYSpeedDiag(@"[webview] 回收已达上限 20 次，停手（防建-杀死循环）");
        }
        return;
    }

    // 【v96】顺序很重要：先 _close 摘掉 page，再杀进程。
    //   反过来的话（v95 的做法）进程一死，WebKit 就按还挂着的 page 把它重新拉起来。
    DYYYCloseWebPage(wv);

    const char *names[2] = { "_killWebContentProcess", "_killWebContentProcessAndResetState" };
    for (int i = 0; i < 2; i++) {
        SEL sel = sel_registerName(names[i]);
        if (![wv respondsToSelector:sel]) {
            continue;
        }
        ((void (*)(id, SEL))objc_msgSend)(wv, sel);
        // 顺手清一次进程缓存，确保被杀的位置不会被缓存立刻回填
        if (dyyyAnyPool) {
            SEL sClear = sel_registerName("_clearWebProcessCache");
            if ([dyyyAnyPool respondsToSelector:sClear]) {
                ((void (*)(id, SEL))objc_msgSend)(dyyyAnyPool, sClear);
            }
        }
        DYYYSpeedDiag([NSString stringWithFormat:
            @"[webview] 回收#%d pid=%d → 已 kill（%s），缓存已清", (int)n, pidBefore, names[i]]);

        // pid 时间线：杀掉之后 4s / 18s / 38s 各读一次。
        //   读完是 0 ⇒ 进程真退了、没回来；
        //   读到新 pid ⇒ 被重建（说明通知没吞干净或还有别的路径）；
        //   还是原 pid ⇒ kill 根本没生效。
        __weak id weakWV = wv;
        int32_t tag = n;
        int basePid = pidBefore;
        for (NSNumber *dtN in @[ @4.0, @18.0, @38.0 ]) {
            double dtv = dtN.doubleValue;   // 捕获 double 值，不捕获循环变量
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dtv * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                             int now = DYYYWebViewPID(weakWV);
                             DYYYSpeedDiag([NSString stringWithFormat:
                                 @"[webview] 回收#%d 后 %.0fs：pid %d → %d %@",
                                 (int)tag, dtv, basePid, now,
                                 now == 0 ? @"(已退出)" : (now == basePid ? @"(仍是原进程)" : @"(已重建!)")]);
                             // 【v96】自愈：万一 _close 没断干净、WebKit 又把进程拉起来了，
                             //   这里补一刀（_close + kill），总补刀次数封顶 6 次防失控。
                             if (now > 0 && now != basePid && dtv < 4.1) {
                                 if (__sync_add_and_fetch(&dyyyRelaunchFixes, 1) <= 6) {
                                     DYYYCloseWebPage(weakWV);
                                     SEL sk = sel_registerName("_killWebContentProcess");
                                     if ([weakWV respondsToSelector:sk]) {
                                         ((void (*)(id, SEL))objc_msgSend)(weakWV, sk);
                                     }
                                     DYYYSpeedDiag([NSString stringWithFormat:
                                         @"[webview] 检测到 relaunch（%d），已补一刀 _close+kill（第 %d 次）",
                                         now, (int)dyyyRelaunchFixes]);
                                 }
                             }
                           });
        }
        return;
    }
    if (!dyyyKillNoSel) {
        dyyyKillNoSel = YES;
        DYYYSpeedDiag(@"[webview] 本系统没有进程回收 SEL，回收层跳过");
    }
}

// 【v93/v94】地址反查真实方法名 —— 为「让抖音别调 WebKit」找出真正的调用点。
// 背景：AwemeCore 是 698MB 的大家伙且符号被剥，callStackSymbols 里给的是伪符号
//   （`AELogSystem::SetLogFileFuncCaller + 369208` 这种明显挂到了无关的导出符号上）。
//
// ⭐ v93 为什么反查失败（这是关键教训）：取栈动作是在 `dispatch_async` 的 block 里做的，
//   那时线程已经是 libdispatch 的队列线程，`callStackReturnAddresses` 拿到的
//   自然是 dispatch 自己的栈 —— 所以结果全是 `OS_object retain (+2828)` 这类。
//   ⇒ 取栈**必须在 init hook 的调用线程上同步做**，解析（遍历几万个类）才放后台。
static volatile BOOL dyyyResolvedCaller = NO;
static uintptr_t dyyyCreateFrames[16];
static int dyyyCreateFrameCount = 0;

// 同步捕获：只在创建线程上跑，开销微秒级。
static void DYYYCaptureCreateStack(void) {
    if (dyyyCreateFrameCount > 0) {
        return;
    }
    void *frames[48];
    int fn = backtrace(frames, 48);
    NSMutableString *imgLog = [NSMutableString string];
    for (int i = 0; i < fn && dyyyCreateFrameCount < 16; i++) {
        uintptr_t a = (uintptr_t)frames[i];
        Dl_info info;
        if (a == 0 || dladdr((void *)a, &info) == 0 || !info.dli_fname) {
            continue;
        }
        const char *base = strrchr(info.dli_fname, '/');
        base = base ? base + 1 : info.dli_fname;
        if (imgLog.length < 460) {
            [imgLog appendFormat:@"%d:%s+%ld ", i, base, (long)(a - (uintptr_t)info.dli_fbase)];
        }
        if (strstr(base, "Aweme")) {
            dyyyCreateFrames[dyyyCreateFrameCount++] = a;
        }
    }
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 创建栈全帧(backtrace)：%@", imgLog]);
    if (dyyyCreateFrameCount == 0) {
        DYYYSpeedDiag(@"[webview] 创建栈里没有 Aweme 自己的帧");
    }
}

// 异步解析：拿上面捕获到的地址去反查 ObjC 方法表（遍历几万个类，会慢，所以放后台）。
static void DYYYResolveCallerFromStack(void) {
    if (dyyyResolvedCaller) {
        return;
    }
    dyyyResolvedCaller = YES;

    int nc = dyyyCreateFrameCount;
    if (nc == 0) {
        return;
    }
    uintptr_t *cand = dyyyCreateFrames;

    int count = objc_getClassList(NULL, 0);
    if (count <= 0) {
        return;
    }
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)count);
    if (!classes) {
        return;
    }
    count = objc_getClassList(classes, count);

    NSMutableString *found = [NSMutableString string];
    for (int pass = 0; pass < 2 && found.length < 500; pass++) {
        for (int i = 0; i < count && found.length < 500; i++) {
            Class cls = (pass == 0) ? classes[i] : object_getClass(classes[i]);   // 第二遍查类方法
            if (!cls) {
                continue;
            }
            unsigned int mc = 0;
            Method *mlist = class_copyMethodList(cls, &mc);
            if (!mlist) {
                continue;
            }
            for (unsigned int j = 0; j < mc; j++) {
                uintptr_t imp = (uintptr_t)method_getImplementation(mlist[j]);
                if (imp == 0) {
                    continue;
                }
                for (int k = 0; k < nc; k++) {
                    // 窗口放大到 128KB：抖音的池管理器方法体可能很大，
                    // 窗口太小会漏（v93 用 8KB 结果一个 Aweme 方法都没命中）
                    if (cand[k] >= imp && cand[k] - imp < 0x20000) {
                        const char *sign = (pass == 0) ? "-" : "+";
                        [found appendFormat:@"\n    → %s%s[%s %s] (+%lu)",
                                            sign, sign, class_getName(classes[i]),
                                            sel_getName(method_getName(mlist[j])),
                                            (unsigned long)(cand[k] - imp)];
                        if (found.length >= 500) {
                            break;
                        }
                    }
                }
                if (found.length >= 500) {
                    break;
                }
            }
            free(mlist);
        }
    }
    free(classes);
    DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 创建点反查（%d 个候选地址）：%@",
                                             nc, found.length ? found : @"(落在 C/C++ 函数里，非 ObjC 方法)"]);
}


// ============ v94：把 `_pageConfiguration` 这层摊开（真身在这里） ============
//
// v93 已确认的事实：`_processPool` 只是 ObjC 层的缓存字段，我们归并了 8 次
//   （日志 `池归并#1~#8` 全部执行），进程数却一个都没降 —— 因为 **没人读它**。
//   WebKit 真正拿去建 page 的是 `WKWebViewConfiguration._pageConfiguration`
//   （私有封装对象，config init 那一刻就按当时的池生成好了）。
//
// 这一版先不动手改它（改错 = 可能崩，得先知道字段名和类型），只把它摊开打印：
//   类名 + 全部 ivar + 每个 ivar 的值类型。只要里面有池/进程池字段，
//   下一版直接改那个字段，5~6 个 WebContent 才算真正塌成 1 个。
static volatile BOOL dyyyPageCfgDumped = NO;

static void DYYYDumpPageConfiguration(id configuration) {
    if (dyyyPageCfgDumped || !DYYYNoWebViewOn() || !configuration) {
        return;
    }
    dyyyPageCfgDumped = YES;
    Class cfgCls = objc_getClass("WKWebViewConfiguration");
    if (!cfgCls) {
        return;
    }
    Ivar pcIvar = class_getInstanceVariable(cfgCls, "_pageConfiguration");
    if (!pcIvar) {
        DYYYSpeedDiag(@"[webview] 没有 _pageConfiguration 这个 ivar");
        return;
    }
    // 【v95 ⚠️ 必须先看类型编码】v94 崩溃（Aweme-2026-10-30-182326.ips）的真凶就是下面这行：
    //   `_pageConfiguration` 不是 ObjC 对象 ivar（类型是 `^{WKPageConfiguration=}` 之类的
    //   C++ 指针，不是 `@`）。object_getIvar 对**强引用 ivar** 会做 retain，也就是对那个
    //   C++ 指针当 ObjC 对象发消息 → objc_msgSend 打在野 isa 上 → lookUpImpOrForward 崩。
    //   ⇒ 只有编码确实是 '@' 才敢读。
    const char *pcEnc = ivar_getTypeEncoding(pcIvar);
    if (!pcEnc || pcEnc[0] != '@') {
        DYYYSpeedDiag([NSString stringWithFormat:
            @"[webview] _pageConfiguration 不是 ObjC 对象（编码 %s），跳过读取（v94 就是崩在这）",
            pcEnc ? pcEnc : "?"]);
        return;
    }
    id pc = object_getIvar(configuration, pcIvar);
    if (!pc) {
        DYYYSpeedDiag(@"[webview] _pageConfiguration 还是 nil（page 尚未建立）");
        return;
    }
    NSMutableString *s = [NSMutableString stringWithFormat:
        @"[webview] _pageConfiguration 类=%s", class_getName(object_getClass(pc))];
    unsigned int n = 0;
    Ivar *ivars = class_copyIvarList(object_getClass(pc), &n);
    int shown = 0;
    for (unsigned int i = 0; i < n && shown < 36; i++) {
        const char *nm = ivar_getName(ivars[i]);
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        if (!nm || !enc) {
            continue;
        }
        const char *val = "-";
        if (enc[0] == '@') {   // 只对对象类型读值，非对象 ivar 用 object_getIvar 会崩
            id v = object_getIvar(pc, ivars[i]);
            val = v ? class_getName(object_getClass(v)) : "nil";
        }
        [s appendFormat:@"\n    %s (%s) = %s", nm, enc, val];
        shown++;
    }
    if (ivars) {
        free(ivars);
    }
    DYYYSpeedDiag(s);
}

// 【v94】池本体的方法表 —— v86 的预加载治理只按 sel 名含 preload/prefetch 匹配，
//   而池本体的「取货 / 创建」方法名里根本没这两个词，所以一个都没废
//   （v86 日志：14 个类只有 7 个命中）。这里把真名全打出来，
//   下一版直接冻结「取货入口」= 从源头不建，而不是靠杀。
static void DYYYDumpPoolClassMethods(void) {
    static volatile BOOL done = NO;
    if (done) {
        return;
    }
    done = YES;
    const char *names[] = { "AWEWebViewPool", "AWEWebViewPreloadContainer",
                            "IESLiveWebViewPool", "CSJWebViewPoolManager" };
    for (size_t i = 0; i < sizeof(names) / sizeof(char *); i++) {
        Class cls = objc_getClass(names[i]);
        if (!cls) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 池类 %s 不存在", names[i]]);
            continue;
        }
        unsigned int mc = 0;
        Method *mlist = class_copyMethodList(cls, &mc);
        NSMutableString *s = [NSMutableString stringWithFormat:
            @"[webview] 池类 %s 方法(%u)：", names[i], mc];
        int shown = 0;
        for (unsigned int j = 0; mlist && j < mc && shown < 30; j++) {
            const char *sn = sel_getName(method_getName(mlist[j]));
            if (!sn) {
                continue;
            }
            [s appendFormat:@"%s ", sn];
            shown++;
        }
        if (mlist) {
            free(mlist);
        }
        DYYYSpeedDiag(s);
    }
}


// ============ v95：把抖音自己那几个 WebView 池的「容量」钳成 1 ============
//
// 为什么换到这一层（前面 v86~v94 全部打偏的原因）：
//   · 拦 load / 废预加载 / 禁预热 / 禁缓存 —— 都拦不住「init 就要拉起 WebContent 进程」；
//   · 合并进程池（改 config 的 _processPool）—— v92 实机证明无效（WebKit 建 page 用的是
//     私有 _pageConfiguration），v94 证明还有害（写托管 ivar 不 retain → 池被减穿 → 闪退）。
//   ⇒ 唯一既有效又不碰 WebKit 内部结构的办法：**别让它建那么多个**。
//
// v94 日志 dump 出来的池本体方法表给了现成的旋钮（这些是抖音自己的属性，改它们
//   不会触犯任何 WebKit 不变量，也不会给业务返回 nil —— 池照样能建，只是最多 1 个）：
//     AWEWebViewPool         : maxNumberOfInstances / setMaxNumberOfInstances: / needAddInstance
//     IESLiveWebViewPool     : poolSize / setPoolSize:
//     CSJWebViewPoolManager  : maxCount
//   把 getter 钉成 1、setter 一律改成设 1 ⇒ 池最多持有 1 个 webview ⇒ 最多 1 个空壳进程。
//
// 刻意**不动** needAddInstance（把它置 NO 会让池永远不建新的，取货时可能拿到 nil，
//   那就退回 v85 那种「拿到 nil 继续用」的崩溃路径）。池留 1 个是最安全的折中。

static long DYYYImpReturnOne(id self, SEL _cmd) {
    return 1;
}

typedef struct {
    const char *sel;
    IMP orig;
} DYYYCapSetEntry;

static DYYYCapSetEntry dyyyCapSetOrig[8];
static volatile int dyyyCapSetCount = 0;

// 所有被接管的 setter 共用一个实现：不管调用方传几，统统按 1 转给原实现。
static void DYYYImpClampSet(id self, SEL _cmd, long ignored) {
    const char *n = sel_getName(_cmd);
    int cnt = dyyyCapSetCount;
    for (int i = 0; i < cnt; i++) {
        if (dyyyCapSetOrig[i].sel && strcmp(dyyyCapSetOrig[i].sel, n) == 0) {
            if (dyyyCapSetOrig[i].orig) {
                ((void (*)(id, SEL, long))dyyyCapSetOrig[i].orig)(self, _cmd, 1);
            }
            return;
        }
    }
}

// 在 cls 自身方法表里找 name（只找自己的，避免挂到父类 —— v85/v87 同款陷阱）
static Method DYYYOwnMethod(Class cls, const char *name) {
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(cls, &cnt);
    if (!list) {
        return NULL;
    }
    Method hit = NULL;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *n = sel_getName(method_getName(list[i]));
        if (n && strcmp(n, name) == 0) {
            hit = list[i];
            break;
        }
    }
    free(list);
    return hit;
}

static volatile int32_t dyyyClampLogged = 0;

static void DYYYClampOneCapacity(Class cls, const char *getter, const char *setter) {
    int done = 0;
    Method g = DYYYOwnMethod(cls, getter);
    if (g) {
        const char *enc = method_getTypeEncoding(g);
        if (enc && enc[0] != '@' && enc[0] != '{' && enc[0] != 'v') {
            method_setImplementation(g, (IMP)DYYYImpReturnOne);
            done = 1;
        }
    }
    if (setter) {
        Method s = DYYYOwnMethod(cls, setter);
        if (s) {
            const char *enc = method_getTypeEncoding(s);
            // 形如 v24@0:8q16 —— 确认返回值 void 且只有一个整型参数
            if (enc && enc[0] == 'v') {
                IMP prev = method_getImplementation(s);
                if (dyyyCapSetCount < 8) {
                    dyyyCapSetOrig[dyyyCapSetCount].sel = setter;
                    dyyyCapSetOrig[dyyyCapSetCount].orig = prev;
                    dyyyCapSetCount++;
                }
                method_setImplementation(s, (IMP)DYYYImpClampSet);
                done = 1;
            }
        }
    }
    if (done) {
        // 【v98】每个池类只报一次。这函数会被 ctor + 5 档重试共调 ~24 次，
        //   原来每次都打 3 行「已钳 …」= 72 行纯噪音（占整份日志 4.5%）。
        //   毒丸（_makeNextWebProcessLaunchFailForTesting）接管后，钳容量本来就只是兜底，
        //   一条汇总足够，重复装同一实现是幂等的，没有每次都记的必要。
        int32_t n = __sync_add_and_fetch(&dyyyClampLogged, 1);
        if (n <= 3) {
            DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 已钳 %s 的 %s = 1",
                                                     class_getName(cls), getter]);
        }
    }
}

static volatile BOOL dyyyCapClamped = NO;

// 幂等：池类可能晚于 %ctor 注册，多个时间点重复调是安全的（只装一次的靠 dyyyCapClamped 不是必须的，
//   因为 method_setImplementation 重复装同一实现是幂等的）。
static void DYYYClampPoolCapacities(void) {
    struct { const char *cls; const char *getter; const char *setter; } items[] = {
        { "AWEWebViewPool",        "maxNumberOfInstances", "setMaxNumberOfInstances:" },
        { "IESLiveWebViewPool",    "poolSize",             "setPoolSize:" },
        { "CSJWebViewPoolManager", "maxCount",             "setMaxCount:" },
    };
    int hit = 0;
    for (size_t i = 0; i < sizeof(items) / sizeof(items[0]); i++) {
        Class cls = objc_getClass(items[i].cls);
        if (!cls) {
            continue;
        }
        DYYYClampOneCapacity(cls, items[i].getter, items[i].setter);
        hit++;
    }
    if (!dyyyCapClamped) {
        dyyyCapClamped = YES;
        DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 池容量钳制完成：见到 %d 个池类（容量一律 1）", hit]);
    }
}


%group DYYYNoWebViewGroup
%hook WKWebView

// ⚠️ 这里绝对不能 return nil（v85 实测崩在 -[WKWebView setCustomUserAgent:]：
//   nil/半初始化对象进去后 WebPageProxy 指针是野的，+0x170 直接 EXC_BAD_ACCESS）。
//   只记录「谁在建」，然后老老实实给真对象。
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)configuration {
    // 【v90】关键：在 %orig 之前把这份 config 的池换成共享池
    //   ⇒ 抖音建 5~6 个 webview 也只会共享同一个 WebContent 进程。
    //   （v87 是改池 init 返回值 → ARC 释放半初始化对象 → 必崩；这次只改 config 的引用，不碰池生命周期）
    if (DYYYNoWebViewOn() && configuration) {
        DYYYAdoptSharedPool(configuration);
        // 【v97】%orig 之前先放这个「毒丸」：init 内部要 fork WebContent 时直接失败。
        //   放在 %orig 之后没用 —— 进程是 init 期间就起来的。
        DYYYFailNextProcessLaunch(configuration);
        DYYYDumpPageConfiguration(configuration);   // 【v94】摊开真身那一层
        if (!dyyyAnyPool && dyyySharedPoolRef) {
            dyyyAnyPool = dyyySharedPoolRef;
            int32_t n = __sync_add_and_fetch(&dyyyPoolSeen, 1);
            if (n <= 6) {
                DYYYSpeedDiag([NSString stringWithFormat:@"[webview] 共享池就绪（第 %d 个池见到的）", (int)n]);
            }
            DYYYWebViewPoolTune();
        }
    }
    id ret = %orig;
    if (DYYYNoWebViewOn() && ret) {
        // 【v94】记下「第一个 webview 诞生的时刻」—— 回收策略只看启动批 12 秒窗口
        if (dyyyFirstWebViewTime == 0) {
            dyyyFirstWebViewTime = CFAbsoluteTimeGetCurrent();
        }
        DYYYNoWebViewLog(@"initWithFrame:configuration:");
        DYYYNoWebViewLogStack(@"initWithFrame:configuration:");
        // 【v93】反查真正的创建点：callStackReturnAddresses 里拿返回地址，
        //   再反查是哪个 ObjC 方法（不能用 callStackSymbols —— AwemeCore 698MB 且符号被剥，
        //   那些 `AELogSystem...+369208` 全是假符号，偏移落到了完全无关的导出符号上）。
        // 【v94】取栈必须在这条线程上同步做（v93 在 dispatch_async 里取，拿到的是
        //   libdispatch 自己的栈，所以反查全落到 OS_object 上）；解析再放后台。
        if (!dyyyResolvedCaller && dyyyCreateFrameCount == 0) {
            DYYYCaptureCreateStack();
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
              DYYYResolveCallerFromStack();
            });
        }
        // 【v93】2 秒后报本实例的 WebContent pid，然后回收它。
        //   2 秒足够抖音做完它那套配置（load 已全拦、UA setter 也已空转），
        //   这时它还没被真正用起来，回收安全；回收前先记 pid，作为「有没有被重建」的基准。
        __weak id weakWV = ret;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         id wv = weakWV;
                         if (!wv) {
                             return;
                         }
                         int pid = DYYYWebViewPID(wv);
                         DYYYSpeedDiag([NSString stringWithFormat:
                             @"[webview] 建成 2s：本实例 WebContent pid=%d", pid]);
                         DYYYKillWebContentOnce(wv);
                       });
    }
    return ret;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    id ret = %orig;
    if (DYYYNoWebViewOn() && ret) {
        DYYYNoWebViewLog(@"initWithCoder:");
    }
    return ret;
}

// 放行创建，但一律不允许加载/执行任何内容：进程即使起来也永远是一张白纸，无页面内存。
- (id)loadRequest:(id)request {
    if (DYYYNoWebViewOn()) {
        DYYYNoWebViewLog(@"loadRequest:");
        // 【v97】再放一次毒丸：init 时那颗可能已被别的池消耗掉，
        //   真正把进程拉起来的动作恰好是这次 load → 在它之前补一颗。
        DYYYFailNextProcessLaunch(nil);
        return nil;
    }
    return %orig;
}

- (id)loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL {
    if (DYYYNoWebViewOn()) {
        DYYYNoWebViewLog(@"loadHTMLString:baseURL:");
        return nil;
    }
    return %orig;
}

- (id)loadFileURL:(NSURL *)URL allowingReadAccessToURL:(NSURL *)readAccessURL {
    if (DYYYNoWebViewOn()) {
        DYYYNoWebViewLog(@"loadFileURL:");
        return nil;
    }
    return %orig;
}

- (id)loadData:(NSData *)data
        MIMEType:(NSString *)MIMEType
    characterEncodingName:(NSString *)characterEncodingName
           baseURL:(NSURL *)baseURL {
    if (DYYYNoWebViewOn()) {
        DYYYNoWebViewLog(@"loadData:");
        return nil;
    }
    return %orig;
}

- (id)evaluateJavaScript:(NSString *)javaScriptString completionHandler:(void (^)(id, NSError *))completionHandler {
    if (DYYYNoWebViewOn()) {
        return nil;
    }
    return %orig;
}

- (void)loadAlternateHTMLString:(NSString *)string
                        baseURL:(NSURL *)baseURL
               forUnreachableURL:(NSURL *)unreachableURL {
    if (DYYYNoWebViewOn()) {
        return;
    }
    %orig;
}

%end
%end


%ctor {
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        @"DYYYKeepNowPlayingInBackground" : @YES,
        @"DYYYDiagLog" : @YES,
        @"DYYYLimitImageCache" : @YES,
        @"DYYYDisableWebView" : @YES,
        @"DYYYAutoCloseMinutes" : @120           // 后台播放定时关闭默认 120 分钟
    }];
    DYYYInstallAutoCloseObservers();
    // 老版本遗留开关值清掉（该功能已移除，留着只会在设置页/调试时造成困惑）
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"DYYYDisableFeedNowPlayingInfo"];
    // 【v101】四级属地整段已删除。原因：抖音下发的作品数据里没有区县字段
    //   （AwemeCore 实测 districtCode/districtName/addressInfo/locationInfo/poiAddress 全 0 命中），
    //   原实现是从「该市所有区县」里随机挑一个，纯编造。老板明确不要伪造，故移除。
    for (NSString *k in @[ @"DYYYAreaFourLevel", @"DYYYAreaShowProvince", @"DYYYAreaShowCity",
                           @"DYYYAreaShowDistrict", @"DYYYAreaShowStreet",
                           @"DYYYAreaCustomCityCode", @"DYYYisEnableArea" ]) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:k];
    }


    // 源头：按精确类名清单拦截抖音"更新"相关类（25 次 NSClassFromString，微秒级）
    if (DYYYGetBool(@"DYYYNoUpdates")) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            DYYYBlockUpdateClassesOnce();
        });
    }

    DYYYMigrateCombinedHDRModeIfNeeded();

    // 【v108】反向全屏播完兜底：2s 后全类扫描挂进度浮点（只写状态，反向横屏才生效）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        DYYYAPInstallReverseNextProgressHooks();
    });

    // 【v81/v83】图片内存缓存上限：类与 setter 都在才挂，然后立刻补一次（抖音可能在我们之前就设过了）
    Class imgCfgCls = objc_getClass("BDImageCacheConfig");
    if (imgCfgCls && class_getInstanceMethod(imgCfgCls, @selector(setMemorySizeLimit:))) {
        %init(DYYYImgCacheLimitGroup);
    }
    // 真正生效的那一层：子缓存自己的 setter + 初始化
    Class imgNSCacheCls = objc_getClass("BDImageNSCache");
    if (imgNSCacheCls && class_getInstanceMethod(imgNSCacheCls, @selector(setTotalCostLimit:))) {
        %init(DYYYImgCacheNSCacheLimitGroup);
    }
    Class imgMemCacheCls = objc_getClass("BDMemoryCache");
    if (imgMemCacheCls && class_getInstanceMethod(imgMemCacheCls, @selector(setTotalCostLimit:))) {
        %init(DYYYImgCacheBDMemoryLimitGroup);
    }
    if (DYYYImgCacheLimitOn()) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         DYYYImgCacheApplyLimit();
                       });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         DYYYImgCacheApplyLimit();
                       });
    }

    // 【v85/v86】WebView 治理：
    //   v85 的「init 返回 nil」方案实测会让抖音闪退（容器不判空），v86 改为
    //   **放行创建 + 禁掉一切加载 + 废掉全部预加载器**。这才是既安全又真正省内存的路子。
    if (DYYYNoWebViewOn()) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW | RTLD_GLOBAL);
        Class wkCls = objc_getClass("WKWebView");
        if (wkCls) {
            %init(DYYYNoWebViewGroup);
            // 【v89】不 hook 池的任何方法（避免 %hook init 误挂到 NSObject），
            //   只在 ctor 阶段先把「禁预热 + 禁缓存」两把刀装好。
            if (objc_getClass("WKProcessPool")) {
                DYYYWebViewPoolTune();
            }
            // 【v91】把归并提前到 config 创建时：从第一个 webview 起就只有一份池，
            //   启动峰值也应该是 1 个进程（v90 只能做到稳态 1 个）
            DYYYInstallConfigInitHook();
            // 【v92】copy 是真正的拦截点：WKWebView 内部会用 copy 出来的 config，
            //   copy 过程中池会被重新处理，不在这里补一刀，前面的归并等于白做
            DYYYInstallConfigCopyHook();
            // 【v93】两件必须做的事：
            //   ① 吞掉「WebContent 进程已死」的全部通知转发 —— 抖音收不到就不会重建，
            //      这是「kill 之后会不会又 15 秒循环」的根治点；
            //   ② 空转会实体化 page 的配置入口（setCustomUserAgent: 等）——
            //      v85 崩溃栈证明 setCustomUserAgent: 会直接摸 WebPageProxy，
            //      它是「没 load 也起进程」的常见触发器。
            DYYYSwallowProcessDeathNotifications();
            DYYYNeuterPageTouchingSetters();
            DYYYNoWebViewKillPreloadersRetry();
            DYYYDumpProcessPoolSELs();
            DYYYDumpPoolClassMethods();   // 【v94】池本体真实方法名（下版点杀取货入口）
            // 【v95】真正的「不创建」：把抖音自己的 WebView 池容量钳成 1。
            //   池类注册晚于 %ctor，所以和预加载一样分档重试（幂等，重复装无害）。
            DYYYClampPoolCapacities();
            // 【v98】删掉 v89 的「启动后 3s/10s/30s/90s 打进程数」——
            //   那是单池读数（恒为 0），不是全局数，留着只会误判。验收改用 launchctl。
            // 预加载类多在 AwemeCore 里、注册时间晚于 %ctor ⇒ 分档重试（命中即停）
            for (NSNumber *delay in @[ @0.5, @2.0, @5.0, @10.0, @20.0 ]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                                 DYYYNoWebViewKillPreloadersRetry();
                                 DYYYClampPoolCapacities();   // 【v95】池类可能是之后才注册的
                               });
            }
            DYYYSpeedDiag(@"[webview] 已挂 v101 WebView 治理钩子（毒丸拦创建+禁加载+废预加载+禁预热+禁缓存+吞死通知+_close断relaunch+池容量1）");
        } else {
            DYYYSpeedDiag(@"[webview] WKWebView 类不存在，跳过");
        }
    }

    Class interactionBaseLabelClass = objc_getClass("AWECommentSwiftBizUI.CommentInteractionBaseLabel");
    if (interactionBaseLabelClass) {
        %init(DYYYCommentExactTimeGroup, AWECommentSwiftBizUI_CommentInteractionBaseLabel = interactionBaseLabelClass);
    }
    
    Class imMenuComponentClass = objc_getClass("AWEIMCustomMenuComponent");
    if (imMenuComponentClass) {
        SEL legacySelector = NSSelectorFromString(@"msg_showMenuForBubbleFrameInScreen:tapLocationInScreen:menuItemList:moreEmoticon:onCell:extra:");
        SEL tapLocationSelector = NSSelectorFromString(@"msg_showMenuForBubbleFrameInScreen:tapLocationInScreen:menuItemList:menuPanelOptions:moreEmoticon:onCell:extra:");
        SEL highLowSelector = NSSelectorFromString(@"msg_showMenuForBubbleFrameInScreen:highLocationInScreen:lowLocationInScreen:tryHighLocationFirst:menuItemList:menuPanelOptions:onCell:extra:");
        if (legacySelector && class_getInstanceMethod(imMenuComponentClass, legacySelector)) {
            %init(DYYYIMMenuLegacyGroup);
        }
        if (tapLocationSelector && class_getInstanceMethod(imMenuComponentClass, tapLocationSelector)) {
            %init(DYYYIMMenuTapLocationGroup);
        }
        if (highLowSelector && class_getInstanceMethod(imMenuComponentClass, highLowSelector)) {
            %init(DYYYIMMenuHighLowGroup);
        }
    }

    if (!DYYYGetBool(@"DYYYDisableSettingsGesture")) {
        %init(DYYYSettingsGesture);
    }
    if (DYYYGetBool(@"DYYYUserAgreementAccepted")) {
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
          Class wSwiftImpl = objc_getClass("AWECommentInputViewSwiftImpl.CommentInputContainerView");
          %init(CommentInputContainerView = wSwiftImpl);
        });
        BOOL isAutoPlayEnabled = DYYYGetBool(@"DYYYEnableAutoPlay");
        if (isAutoPlayEnabled) {
            %init(AutoPlay);
        }
        if (DYYYGetBool(@"DYYYForceDownloadEmotion") ||
            DYYYGetBool(@"DYYYForceDownloadCommentAudio") ||
            DYYYGetBool(@"DYYYForceDownloadCommentImage")) {
            %init(EnableStickerSaveMenu);
        }
        [FloatingSpeedButton reloadConfiguration];

        // 初始化红包激励挂件容器视图类组
        Class incentivePendantClass = objc_getClass("AWEIncentiveSwiftImplDOUYINLite.IncentivePendantContainerView");
        if (incentivePendantClass) {
            %init(IncentivePendantGroup, AWEIncentiveSwiftImplDOUYINLite_IncentivePendantContainerView = incentivePendantClass);
        }
        Class imageContentClass = objc_getClass("BDMultiContentContainer.ImageContentView");
        if (imageContentClass) {
            %init(BDMultiContentImageViewGroup, BDMultiContentContainer_ImageContentView = imageContentClass);
        }

        // 动态获取 Swift 类并初始化对应的组
        Class commentHeaderGeneralClass = objc_getClass("AWECommentPanelHeaderSwiftImpl.CommentHeaderGeneralView");
        if (commentHeaderGeneralClass) {
            %init(CommentHeaderGeneralGroup, AWECommentPanelHeaderSwiftImpl_CommentHeaderGeneralView = commentHeaderGeneralClass);
        }

        Class commentHeaderGoodsClass = objc_getClass("AWECommentPanelHeaderSwiftImpl.CommentHeaderGoodsView");
        if (commentHeaderGoodsClass) {
            %init(CommentHeaderGoodsGroup, AWECommentPanelHeaderSwiftImpl_CommentHeaderGoodsView = commentHeaderGoodsClass);
        }
        Class commentHeaderTemplateClass = objc_getClass("AWECommentPanelHeaderSwiftImpl.CommentHeaderTemplateAnchorView");
        if (commentHeaderTemplateClass) {
            %init(CommentHeaderTemplateGroup, AWECommentPanelHeaderSwiftImpl_CommentHeaderTemplateAnchorView = commentHeaderTemplateClass);
        }

        Class tipsVCClass = objc_getClass("AWECommentPanelListSwiftImpl.CommentBottomTipsContainerViewController");
        if (tipsVCClass) {
            %init(CommentBottomTipsVCGroup, AWECommentPanelListSwiftImpl_CommentBottomTipsContainerViewController = tipsVCClass);
        }

        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        DYYYRemoveKeyboardObserver();
        dyyyKeyboardWillShowToken = [center addObserverForName:UIKeyboardWillShowNotification
                                                        object:nil
                                                         queue:[NSOperationQueue mainQueue]
                                                    usingBlock:^(NSNotification *notification) {
                                                      if (DYYYGetBool(@"DYYYHideKeyboardAI")) {
                                                          if (cachedHideView) {
                                                              for (UIView *subview in cachedHideView.subviews) {
                                                                  subview.hidden = YES;
                                                              }
                                                          } else {
                                                              for (UIWindow *window in [UIApplication sharedApplication].windows) {
                                                                  findTargetViewInView(window);
                                                                  if (cachedHideView)
                                                                      break;
                                                              }
                                                          }
                                                      }
                                                    }];
    }
}
