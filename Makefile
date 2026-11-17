.PHONY: desktop

desktop:
	xcodebuild -project 'ios/Bjorn Desktop/Bjorn Desktop.xcodeproj' -scheme 'Bjorn Desktop' -configuration Debug -destination 'platform=macOS' -derivedDataPath /tmp/bjorn-dev CODE_SIGNING_ALLOWED=NO build
	'/tmp/bjorn-dev/Build/Products/Debug/Bjorn Desktop.app/Contents/MacOS/Bjorn Desktop'
