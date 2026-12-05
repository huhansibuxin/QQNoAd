# QQNoAd — QQ 9.x 广告/运营位拦截（单 dylib，TrollFools 注入）
# 照搬 chatswipe 已验证配置：rootless scheme + SDK 16.5 + 自带 CydiaSubstrate.framework
export TARGET = iphone:clang:latest:16.0
export ARCHS = arm64 arm64e
export THEOS_PACKAGE_SCHEME = rootless
export ERROR_ON_WARNINGS = 0
export LOGOS_DEFAULT_GENERATOR = internal

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = QQNoAd
QQNoAd_FILES = Tweak.xm
QQNoAd_FRAMEWORKS = UIKit
# TrollFools + ElleKit 只加载链接了 substrate 的 dylib；CI 里把依赖改写成
# @executable_path/Frameworks/CydiaSubstrate.framework/CydiaSubstrate
QQNoAd_LDFLAGS = -Wl,-no_warn_inits -F$(THEOS_PROJECT_DIR)/Frameworks -framework CydiaSubstrate
QQNoAd_CFLAGS = -fobjc-arc -fno-modules -w

include $(THEOS_MAKE_PATH)/tweak.mk
