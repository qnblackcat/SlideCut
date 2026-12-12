TARGET := iphone:clang:16.5:14.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SlideCutPlus

SlideCutPlus_FILES = Tweak.x
SlideCutPlus_CFLAGS = -fobjc-arc
SlideCutPlus_FRAMEWORKS = UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
