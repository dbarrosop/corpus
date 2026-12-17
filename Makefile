XCODE = xcodebuild -project Corpus.xcodeproj -scheme Corpus -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData

.PHONY: build setup run test
build: setup
	$(XCODE) build

setup:
	Scripts/build-ghostty.sh
	xcodegen generate

run: build
	open .build/DerivedData/Build/Products/Debug/Corpus.app

test: setup
	$(XCODE) test
