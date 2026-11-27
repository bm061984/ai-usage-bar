APP := build/AI Usage Bar.app
CONTENTS := $(APP)/Contents
INSTALLED_APP := $(HOME)/Applications/AI Usage Bar.app
SOURCES := AIUsageBar.swift Pace.swift MenuPreferences.swift MenuUsageCard.swift Workday.swift

.PHONY: build install run test
build:
	mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	MACOSX_DEPLOYMENT_TARGET=13.0 xcrun swiftc $(SOURCES) -o "$(CONTENTS)/MacOS/AIUsageBar"
	cp Info.plist "$(CONTENTS)/"
	cp usage.py "$(CONTENTS)/Resources/"
	codesign --force --sign - "$(APP)"

install: build
	mkdir -p "$(HOME)/Applications"
	@if test -e "$(INSTALLED_APP)"; then \
		test ! -L "$(INSTALLED_APP)" && \
		test "$$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$(INSTALLED_APP)/Contents/Info.plist")" = app.aiusagebar.macos; \
	fi
	ditto "$(APP)" "$(INSTALLED_APP)"
	codesign --verify --strict "$(INSTALLED_APP)"

run: install
	open -g "$(INSTALLED_APP)"

test:
	PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 -m unittest discover -s tests
	mkdir -p build
	xcrun swiftc Pace.swift tests/PaceSmoke.swift -o build/pace-smoke
	build/pace-smoke
	xcrun swiftc Pace.swift Workday.swift MenuPreferences.swift tests/PreferencesSmoke.swift -o build/preferences-smoke
	build/preferences-smoke
	xcrun swiftc Pace.swift Workday.swift tests/WorkdaySmoke.swift -o build/workday-smoke
	build/workday-smoke
	xcrun swiftc -D MENU_SMOKE $(SOURCES) tests/MenuSmoke.swift -o build/menu-smoke
	build/menu-smoke
