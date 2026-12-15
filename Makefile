PREFIX ?= $(HOME)/.local

APP ?= $(HOME)/Applications/OpenSkydive.app

.PHONY: build install app install-app uninstall clean

build:
	swift build -c release

install: build
	mkdir -p $(PREFIX)/bin
	install -m 755 .build/release/openskydive $(PREFIX)/bin/openskydive
	@echo "Installed $(PREFIX)/bin/openskydive"

app: build
	rm -rf .build/OpenSkydive.app
	mkdir -p .build/OpenSkydive.app/Contents/MacOS
	cp App/Info.plist .build/OpenSkydive.app/Contents/Info.plist
	cp .build/release/openskydive .build/OpenSkydive.app/Contents/MacOS/openskydive
	codesign --force --sign - --identifier dev.openskydive.app .build/OpenSkydive.app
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
