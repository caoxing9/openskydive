PREFIX ?= $(HOME)/.local

APP ?= $(HOME)/Applications/OpenSkydive.app
# A stable signing identity keeps macOS permissions across rebuilds; an
# ad-hoc signature (-) changes with every build and loses them.
SIGN ?= $(shell security find-identity -v -p codesigning 2>/dev/null | grep -m1 -oE '"(Developer ID Application|Apple Development)[^"]*"' | tr -d '"' || true)

.PHONY: build install app install-app uninstall clean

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

uninstall:
	rm -f $(PREFIX)/bin/openskydive

clean:
	rm -rf .build
