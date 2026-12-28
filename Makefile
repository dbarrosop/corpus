PROTON_PASS ?= 1
XCODE = xcodebuild -project Corpus.xcodeproj -scheme CorpusLab -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData PROTON_PASS=$(PROTON_PASS)
PRODUCTS = .build/DerivedData/Build/Products
INSTALL_DIR ?= /Applications

.PHONY: build setup run install test test-proton-pass
build: setup
	$(XCODE) -configuration Debug build
	codesign --verify --deep --strict "$(PRODUCTS)/Debug/CorpusLab.app"

setup:
	Scripts/build-ghostty.sh
	Chromium/build.sh
	xcodegen generate

run: build
	open "$(PRODUCTS)/Debug/CorpusLab.app"

# Keep personal signing choices out of shared project and test settings.
INSTALL_SIGNING = $(if $(wildcard Signing.local.xcconfig),-xcconfig Signing.local.xcconfig)

install: setup
	$(XCODE) -configuration Release $(INSTALL_SIGNING) build
	codesign --verify --deep --strict "$(PRODUCTS)/Release/CorpusLab.app"
	@if codesign -dv "$(PRODUCTS)/Release/CorpusLab.app" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null; then \
		echo 'Warning: ad-hoc signing can reset macOS permissions on each update. See Signing.local.xcconfig in README.md.' >&2; \
	fi
	xcrun swift Scripts/install.swift "$(PRODUCTS)/Release/CorpusLab.app" "$(INSTALL_DIR)"

# XCTest terminates the host itself. Remove its scratch profiles from the
# parent after xcodebuild returns, including on test failures.
define run-tests
	@set -eu; parent=$$(mktemp -d "$$PWD/.build/test-profiles.XXXXXX"); \
	trap 'rm -rf "$$parent"' EXIT; \
	$(XCODE) -configuration Debug CORPUS_TEST_PARENT="$$parent" $(1) test
endef

test: setup
	$(call run-tests)
	CORPUS_TESTING=1 CORPUS_TEST_LIFECYCLE=1 python3 -c 'import subprocess, sys; subprocess.run([sys.argv[1]], check=True, timeout=30)' "$(PRODUCTS)/Debug/CorpusLab.app/Contents/MacOS/CorpusLab"

test-proton-pass: setup
	@test "$(PROTON_PASS)" != 0 || { echo 'test-proton-pass requires the bundled extension' >&2; exit 1; }
	$(call run-tests,-only-testing:CorpusTests/ProtonPassSmokeTests 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$$(inherited) PROTON_PASS_SMOKE')
