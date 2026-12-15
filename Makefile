PREFIX ?= $(HOME)/.local

.PHONY: build install uninstall clean

build:
	swift build -c release

install: build
	mkdir -p $(PREFIX)/bin
	install -m 755 .build/release/openskydive $(PREFIX)/bin/openskydive
	@echo "Installed $(PREFIX)/bin/openskydive"

uninstall:
	rm -f $(PREFIX)/bin/openskydive

clean:
	rm -rf .build
