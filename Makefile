XCODE = xcodebuild -project Corpus.xcodeproj -scheme Corpus -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData
PRODUCTS = .build/DerivedData/Build/Products
INSTALL_DIR ?= /Applications

.PHONY: build setup run install test test-proton-pass
build: setup
	$(XCODE) -configuration Debug build

setup:
	Scripts/build-ghostty.sh
	xcodegen generate

run: build
	open "$(PRODUCTS)/Debug/Corpus.app"

# Keep personal signing choices out of shared project and test settings.
INSTALL_SIGNING = $(if $(wildcard Signing.local.xcconfig),-xcconfig Signing.local.xcconfig)

install: setup
	$(XCODE) -configuration Release $(INSTALL_SIGNING) build
	xcrun swift Scripts/install.swift "$(PRODUCTS)/Release/Corpus.app" "$(INSTALL_DIR)"

test: setup
	$(XCODE) -configuration Debug test

# Opt-in only: loads the signed Proton Pass for Safari installed on this Mac.
test-proton-pass: setup
	$(XCODE) -configuration Debug -only-testing:CorpusTests/ProtonPassSmokeTests 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$$(inherited) PROTON_PASS_SMOKE' test
