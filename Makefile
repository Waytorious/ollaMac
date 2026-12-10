include Config/AppConfig.mk

.PHONY: build test app universal dmg clean

build:
	swift build

test:
	swift build --product OllamaWatchdog
	swift test

app:
	./scripts/bundle_app.sh --mode release
	./scripts/verify_binary.sh

universal:
	./scripts/bundle_app.sh --mode universal
	./scripts/verify_binary.sh --universal

dmg: universal
	rm -f "dist/$(APP_NAME).dmg"
	hdiutil create -volname "$(APP_NAME)" -srcfolder "dist/$(APP_NAME).app" -ov -format UDZO "dist/$(APP_NAME).dmg"

clean:
	rm -rf .build build dist
