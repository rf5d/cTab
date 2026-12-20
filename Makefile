# SPDX-License-Identifier: GPL-3.0-or-later
# make app       — universal (arm64 + x86_64) cTab.app in dist/, ad-hoc signed
# make run       — build and launch
# make release   — Developer ID signed, notarized, stapled zip in dist/
#
# Release variables:
#   SIGN_ID      "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_ARGS  notarytool credentials, default: a keychain profile named "ctab-notary"
#                (create once: xcrun notarytool store-credentials ctab-notary)

# Personal settings (e.g. SIGN_ID for a stable local signature) go in local.mk, which git ignores.
-include local.mk

APP         := cTab
BUNDLE_ID   ?= io.github.rf5d.cTab
VERSION     ?= $(shell git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || echo 0.0.0)
BUILD       ?= $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
SIGN_ID     ?= -
NOTARY_ARGS ?= --keychain-profile ctab-notary

DIST   := dist
BUNDLE := $(DIST)/$(APP).app
ZIP    := $(DIST)/$(APP)-$(VERSION).zip

ifeq ($(SIGN_ID),-)
SIGN_FLAGS :=
else
SIGN_FLAGS := --options runtime
endif

ifeq ($(VERSION),)
VERSION := 0.0.0
endif

# One build folder per architecture, so the two builds never overwrite each other.
SWIFT_ARM = swift build -c release --triple arm64-apple-macosx13.0 --scratch-path .build/arm64
SWIFT_X86 = swift build -c release --triple x86_64-apple-macosx13.0 --scratch-path .build/x86_64

.PHONY: app run release clean

app:
	$(SWIFT_ARM)
	$(SWIFT_X86)
	rm -rf $(BUNDLE)
	mkdir -p $(BUNDLE)/Contents/MacOS
	lipo -create \
		"$$($(SWIFT_ARM) --show-bin-path)/$(APP)" \
		"$$($(SWIFT_X86) --show-bin-path)/$(APP)" \
		-output $(BUNDLE)/Contents/MacOS/$(APP)
	strip -x $(BUNDLE)/Contents/MacOS/$(APP)
	sed -e 's/__BUNDLE_ID__/$(BUNDLE_ID)/' -e 's/__VERSION__/$(VERSION)/' -e 's/__BUILD__/$(BUILD)/' \
		Resources/Info.plist > $(BUNDLE)/Contents/Info.plist
	codesign --force $(SIGN_FLAGS) --sign "$(SIGN_ID)" $(BUNDLE)
	@ls -l $(BUNDLE)/Contents/MacOS/$(APP)

run: app
	-pkill -x $(APP)
	@while pgrep -x $(APP) >/dev/null; do sleep 0.1; done
	open $(BUNDLE)

release: app
	@test "$(SIGN_ID)" != "-" || (echo "Set SIGN_ID to your Developer ID Application identity"; exit 1)
	codesign --force --options runtime --timestamp --sign "$(SIGN_ID)" $(BUNDLE)
	ditto -c -k --keepParent $(BUNDLE) $(ZIP)
	xcrun notarytool submit $(ZIP) $(NOTARY_ARGS) --wait
	xcrun stapler staple $(BUNDLE)
	rm $(ZIP)
	ditto -c -k --keepParent $(BUNDLE) $(ZIP)
	@echo "Ready: $(ZIP)"

clean:
	rm -rf .build $(DIST)
