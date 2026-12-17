XCODE = xcodebuild -project Corpus.xcodeproj -scheme Corpus -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData

.PHONY: build setup run test test-proton-pass
build: setup
	$(XCODE) build

setup:
	Scripts/build-ghostty.sh
	xcodegen generate

run: build
	open .build/DerivedData/Build/Products/Debug/Corpus.app

test: setup
	$(XCODE) test

# Opt-in only: loads the signed Proton Pass for Safari installed on this Mac.
test-proton-pass: setup
	$(XCODE) -only-testing:CorpusTests/ProtonPassSmokeTests 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$$(inherited) PROTON_PASS_SMOKE' test
