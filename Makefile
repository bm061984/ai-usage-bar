APP := build/AI Usage Bar.app
CONTENTS := $(APP)/Contents

.PHONY: build run test
build:
	mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	MACOSX_DEPLOYMENT_TARGET=13.0 xcrun swiftc AIUsageBar.swift Pace.swift -o "$(CONTENTS)/MacOS/AIUsageBar"
	cp Info.plist "$(CONTENTS)/"
	cp usage.py "$(CONTENTS)/Resources/"
	codesign --force --sign - "$(APP)"

run: build
	open -g "$(APP)"

test:
	PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 -m unittest discover -s tests
	mkdir -p build
	xcrun swiftc Pace.swift tests/PaceSmoke.swift -o build/pace-smoke
	build/pace-smoke
