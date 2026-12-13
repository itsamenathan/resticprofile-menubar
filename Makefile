APP := build/Restic Backup Toggle.app
SOURCES := ResticBackupToggle.swift AppDelegate.swift ResticMenuIcon.swift ResticBrand.swift BackupPanel.swift SetupCheckView.swift SetupCheck.swift ScheduledJob.swift JobStatus.swift BackupHistory.swift AppPreferences.swift
SWIFT_FLAGS := -swift-version 6 -target $(shell uname -m)-apple-macosx14.0 -parse-as-library -framework SwiftUI -framework AppKit

.PHONY: check-xcode build test test-native-ui test-integration install clean

check-xcode:
	@xcodebuild -version >/dev/null 2>&1 || { \
		echo "Build requires the full Xcode toolchain; Command Line Tools alone cannot load SwiftUI macros." >&2; \
		echo "Install Xcode, open it once, then select it with: sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer" >&2; \
		exit 1; \
	}

build: check-xcode
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	swiftc $(SWIFT_FLAGS) -O $(SOURCES) -o "$(APP)/Contents/MacOS/ResticBackupToggle"
	swiftc -swift-version 6 -parse-as-library ResticBrand.swift Scripts/GenerateIcon.swift -o build/GenerateIcon
	build/GenerateIcon build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o "$(APP)/Contents/Resources/AppIcon.icns"
	cp Info.plist "$(APP)/Contents/Info.plist"
	codesign --force --sign - "$(APP)"

test:
	mkdir -p build
	swiftc $(SWIFT_FLAGS) ScheduledJob.swift JobStatus.swift BackupHistory.swift AppPreferences.swift SetupCheck.swift ResticMenuIcon.swift ResticBrand.swift Tests/RegressionTests.swift -o build/RegressionTests
	build/RegressionTests

install: build
	mkdir -p "$(HOME)/Applications"
	ditto "$(APP)" "$(HOME)/Applications/Restic Backup Toggle.app"

test-integration:
	mkdir -p build
	swiftc $(SWIFT_FLAGS) ScheduledJob.swift JobStatus.swift BackupHistory.swift AppPreferences.swift Tests/ActivePauseTest.swift -o build/ActivePauseTest
	build/ActivePauseTest

test-native-ui:
	mkdir -p build
	swiftc $(SWIFT_FLAGS) $(filter-out ResticBackupToggle.swift,$(SOURCES)) Tests/NativeStatusItemTest.swift -o build/NativeStatusItemTest
	build/NativeStatusItemTest

clean:
	rm -rf build
