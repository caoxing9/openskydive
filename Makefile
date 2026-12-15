PREFIX ?= $(HOME)/.local

APP ?= $(HOME)/Applications/OpenSkydive.app
# A stable signing identity keeps macOS permissions across rebuilds; an
# ad-hoc signature (-) changes with every build and loses them.
SIGN ?= $(shell security find-identity -v -p codesigning 2>/dev/null | grep -m1 -oE '"(Developer ID Application|Apple Development)[^"]*"' | tr -d '"' || true)

.PHONY: build install app install-app release uninstall clean site

VERSION := $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" App/Info.plist)
# Notarization credentials, stored once with:
#   xcrun notarytool store-credentials openskydive --apple-id <id> --team-id <team>
NOTARY_PROFILE ?= openskydive
RELEASE_SIGN ?= $(shell security find-identity -v -p codesigning 2>/dev/null | grep -m1 -oE '"Developer ID Application[^"]*"' | tr -d '"' || true)

build:
	swift build -c release

install: build
	mkdir -p $(PREFIX)/bin
	install -m 755 .build/release/openskydive $(PREFIX)/bin/openskydive
	@echo "Installed $(PREFIX)/bin/openskydive"

app: build
	rm -rf .build/OpenSkydive.app
	mkdir -p .build/OpenSkydive.app/Contents/MacOS .build/OpenSkydive.app/Contents/Resources
	cp App/Info.plist .build/OpenSkydive.app/Contents/Info.plist
	cp App/AppIcon.icns .build/OpenSkydive.app/Contents/Resources/AppIcon.icns
	cp .build/release/openskydive .build/OpenSkydive.app/Contents/MacOS/openskydive
	codesign --force --sign "$(if $(SIGN),$(SIGN),-)" --identifier dev.openskydive.app .build/OpenSkydive.app
	@echo "Built .build/OpenSkydive.app"

install-app: app
	mkdir -p $(dir $(APP))
	rm -rf $(APP)
	cp -R .build/OpenSkydive.app $(APP)
	@echo "Installed $(APP)"

# A download that opens without Gatekeeper's warning: Developer ID signature
# with the hardened runtime, notarized by Apple, the ticket stapled on.
release: build
	@test -n "$(RELEASE_SIGN)" || (echo "release needs a Developer ID Application certificate" && exit 1)
	rm -rf .build/OpenSkydive.app
	mkdir -p .build/OpenSkydive.app/Contents/MacOS .build/OpenSkydive.app/Contents/Resources
	cp App/Info.plist .build/OpenSkydive.app/Contents/Info.plist
	cp App/AppIcon.icns .build/OpenSkydive.app/Contents/Resources/AppIcon.icns
	cp .build/release/openskydive .build/OpenSkydive.app/Contents/MacOS/openskydive
	codesign --force --options runtime --timestamp --entitlements App/OpenSkydive.entitlements \
		--sign "$(RELEASE_SIGN)" --identifier dev.openskydive.app .build/OpenSkydive.app
	codesign --verify --strict --verbose=2 .build/OpenSkydive.app
	rm -f .build/OpenSkydive-$(VERSION).zip
	ditto -c -k --keepParent .build/OpenSkydive.app .build/OpenSkydive-$(VERSION).zip
	xcrun notarytool submit .build/OpenSkydive-$(VERSION).zip --keychain-profile "$(NOTARY_PROFILE)" --wait
	xcrun stapler staple .build/OpenSkydive.app
	rm -f .build/OpenSkydive-$(VERSION).zip
	ditto -c -k --keepParent .build/OpenSkydive.app .build/OpenSkydive-$(VERSION).zip
	spctl --assess --type execute --verbose .build/OpenSkydive.app
	@echo "Ready: .build/OpenSkydive-$(VERSION).zip"

uninstall:
	rm -f $(PREFIX)/bin/openskydive

clean:
	rm -rf .build

# The site's Chinese page, from the English one (docs/zh/head.html has its metadata).
site:
	python3 scripts/site-zh.py
