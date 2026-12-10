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
	./scripts/create_dmg.sh

clean:
	rm -rf .build build dist
