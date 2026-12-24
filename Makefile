.PHONY: build test app install clean zip

APP_NAME := GeminiFolders
VERSION ?= 0.1.0
DIST_DIR := dist
APP_BUNDLE := $(DIST_DIR)/$(APP_NAME).app
ZIP_ARCHIVE := $(DIST_DIR)/$(APP_NAME)-v$(VERSION)-macos-arm64.zip
INSTALL_DIR := /Applications

build:
	swift build

test:
	swift test

app:
	./scripts/build-app.sh

zip: app
	rm -f "$(ZIP_ARCHIVE)"
	ditto -c -k --sequesterRsrc --keepParent "$(APP_BUNDLE)" "$(ZIP_ARCHIVE)"
	@echo "Packaged: $(ZIP_ARCHIVE)"

install: app
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	cp -R "$(APP_BUNDLE)" "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed to $(INSTALL_DIR)/$(APP_NAME).app"

clean:
	swift package clean
	rm -rf "$(DIST_DIR)"
