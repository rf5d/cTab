# SPDX-License-Identifier: GPL-3.0-or-later
# make app       — universal (arm64 + x86_64) cTab.app in dist/, ad-hoc signed
# make run       — build for this Mac only (faster) and launch
# make release   — Developer ID signed, notarized, stapled zip in dist/
#
# Release variables:
#   SIGN_ID      "Developer ID Application: Your Name (TEAMID)"
#   NOTARY_ARGS  notarytool credentials, default: a keychain profile named "ctab-notary"
#                (create once: xcrun notarytool store-credentials ctab-notary)

# Personal settings (e.g. SIGN_ID for a stable local signature) go in local.mk, which git ignores.
-include local.mk

.DEFAULT_GOAL := app

APP         := cTab
BUNDLE_ID   ?= io.github.rf5d.cTab
MIN_MACOS   := 13.0
ARCHS       ?= arm64 x86_64
VERSION     ?= $(or $(patsubst v%,%,$(shell git describe --tags --abbrev=0 2>/dev/null)),0.0.0)
BUILD       ?= $(or $(shell git rev-list --count HEAD 2>/dev/null),1)
SIGN_ID     ?= -
NOTARY_ARGS ?= --keychain-profile ctab-notary

DIST   := dist
BUNDLE := $(DIST)/$(APP).app
BINARY := $(BUNDLE)/Contents/MacOS/$(APP)
ZIP     = $(DIST)/$(APP)-$(VERSION).zip

# Optimized for size: the heavy lifting happens inside system frameworks anyway.
SWIFT_BUILD := swift build -c release -Xswiftc -Osize

.PHONY: app run release clean

app:
	rm -rf $(BUNDLE)
	mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources
	@# One build folder per architecture, so the builds never overwrite each other.
	set -e; for arch in $(ARCHS); do \
		build="$(SWIFT_BUILD) --triple $$arch-apple-macosx$(MIN_MACOS) --scratch-path .build/$$arch"; \
		$$build; \
		cp "$$($$build --show-bin-path)/$(APP)" "$(DIST)/$(APP).$$arch"; \
	done
	lipo -create $(ARCHS:%=$(DIST)/$(APP).%) -output $(BINARY)
	rm -f $(ARCHS:%=$(DIST)/$(APP).%)
	strip -STx $(BINARY)
	sed -e 's/__BUNDLE_ID__/$(BUNDLE_ID)/' -e 's/__VERSION__/$(VERSION)/' -e 's/__BUILD__/$(BUILD)/' \
		-e 's/__MIN_MACOS__/$(MIN_MACOS)/' Resources/Info.plist > $(BUNDLE)/Contents/Info.plist
	cp Resources/AppIcon.icns $(BUNDLE)/Contents/Resources/
	codesign --force --options runtime --sign "$(SIGN_ID)" $(BUNDLE)
	@ls -l $(BINARY)

run: ARCHS := $(shell uname -m)
run: app
	-pkill -x $(APP)
	@while pgrep -x $(APP) >/dev/null; do sleep 0.1; done
	open $(BUNDLE)

release: app
	@test "$(SIGN_ID)" != "-" || (echo "Set SIGN_ID to your Developer ID Application identity"; exit 1)
	codesign --force --options runtime --timestamp --sign "$(SIGN_ID)" $(BUNDLE)
	codesign --verify --strict $(BUNDLE)
	ditto -c -k --keepParent $(BUNDLE) $(ZIP)
	xcrun notarytool submit $(ZIP) $(NOTARY_ARGS) --wait
	xcrun stapler staple $(BUNDLE)
	rm $(ZIP)
	ditto -c -k --keepParent $(BUNDLE) $(ZIP)
	shasum -a 256 $(ZIP)

clean:
	rm -rf .build $(DIST)
