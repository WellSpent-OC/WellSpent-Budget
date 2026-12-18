# swift-testing lives in different places depending on which developer directory
# is active.
#
# With Xcode selected (CI, and most machines) plain `swift test` finds it. With
# only CommandLineTools selected, as on the author's Mac, the framework ships but is
# not on the search path, so the flags below are needed. Detecting rather than
# hardcoding means the same commands work in both places.
#
# To stop needing the flags locally:
#   sudo xcodebuild -license accept && sudo xcode-select -s /Applications/Xcode.app
#
# Off a Mac there is no developer directory, and the flags would break the
# link, so Linux gets none.
DEVELOPER_DIR_PATH := $(shell xcode-select -p 2>/dev/null)
CLT := /Library/Developer/CommandLineTools

ifneq ($(shell uname -s),Darwin)
FLAGS :=
else ifeq ($(findstring Xcode.app,$(DEVELOPER_DIR_PATH)),Xcode.app)
FLAGS :=
else
FLAGS := -Xswiftc -F -Xswiftc $(CLT)/Library/Developer/Frameworks \
         -Xlinker -F -Xlinker $(CLT)/Library/Developer/Frameworks \
         -Xlinker -rpath -Xlinker $(CLT)/Library/Developer/Frameworks \
         -Xlinker -rpath -Xlinker $(CLT)/Library/Developer/usr/lib
endif

.PHONY: mac-pins script-test build run test clean server-build server-test integration-test serve all-test coverage gates icon app \
        ui-test-project ui-test-build ui-test iphone-project iphone-build iphone-ui-test-build \
        iphone-ui-test iphone-icon iphone-testflight iphone-testflight-upload testflight testflight-upload release-twin \
        linux-release

build:
	swift build

# Builds the Mac app, signs it with this Mac's Apple Development certificate, and
# runs it. `swift run` leaves the app unsigned, so every rebuild looks like a new
# app to the keychain and it asks for the login password again. A stable
# signature means one "Always Allow" per key, once, not once per build.
#
# This is WellSpent Staging: a bare executable has no Info.plist saying live, so
# it keeps its own data, keychain items and settings, and never connects to the
# live server. It is signed as staging too, so the keychain does not hand it
# items that trust the live signature without asking first. Real budgets belong
# in the live beta, or `WELLSPENT_ENV=live make app`.
run:
	swift build --product WellSpentApp
	@identity=$$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $$2; exit}'); \
	if [ -z "$$identity" ]; then \
		echo "No Apple Development certificate on this Mac. Xcode, Settings, Accounts, Manage Certificates, then +."; \
		exit 1; \
	fi; \
	codesign --force --sign "$$identity" --identifier app.wellspent.mac.staging .build/debug/WellSpentApp
	.build/debug/WellSpentApp

test:
	swift test $(FLAGS)

server-build:
	cd Server && swift build

server-test:
	cd Server && swift test $(FLAGS)


# Client against server over real HTTP. Boots the server in-process on a random
# port; needs no database server, because development and test both use SQLite.
integration-test:
	cd Server && swift test $(FLAGS) --filter IntegrationTests

# Runs on SQLite with no setup. Set DATABASE_URL to point at postgres instead.
serve:
	cd Server && swift run WellSpentServer serve --hostname 127.0.0.1 --port 8080

all-test: test server-test

# Line coverage over the library targets, with a floor. See scripts/coverage.sh
# for what is measured and what is not.
coverage:
	@FLAGS="$(FLAGS)" ./scripts/coverage.sh

# Everything CI runs, in the same order, so a failure here is a failure there.
gates: build test server-test integration-test coverage

# The WarTable extension's connector tests, as CI runs them. They need Linux's
# bubblewrap sandbox: one of them fails without it instead of skipping, so a
# machine without bwrap says so and moves on.
wartable-test:
	@if command -v bwrap >/dev/null 2>&1; then \
		cd Extensions/WarTable/adapter && python3 -m unittest discover -s tests; \
	else \
		echo "wartable-test: no bwrap here (Linux only), skipped; CI runs it"; \
	fi

# The tests of the CI scripts. They need only git, a shell and Python, no network.
script-test:
	scripts/checkout-properties-test.sh
	scripts/scenario-check-test.sh
	scripts/linux-ui-names-test.sh
	scripts/no-deploy-key-test.sh
	scripts/ui-test-outcome-test.sh
	scripts/pre-push-test.sh
	scripts/fresh-test-accounts-test.sh
	scripts/test-names-check-test.sh
	scripts/linux-release-test.sh
	scripts/apt-install-test.sh

# The app's Package.resolved pins nothing from SwiftCrossUI, which is Linux
# only. With it pinned, Xcode 26.6 crashes reading the file with Properties linked.
mac-pins:
	python3 -I scripts/check-mac-pins.py Package.resolved

# Everything the push rule asks for, on the exact head, before any push: every
# check but the UI tests. `make hooks` makes git run it before each push. On a
# Mac with Xcode, the Mac UI test target is compiled too. The iPhone's builds
# are the iPhone seat's own targets, iphone-build and iphone-ui-test-build.
prepush: gates wartable-test script-test mac-pins
	@if [ -d /Applications/Xcode.app ]; then $(MAKE) ui-test-build; else echo "prepush: no Xcode here, the Mac UI test build is skipped"; fi
	@echo "prepush: every check passed on $$(git rev-parse --short HEAD)"

# Points git at scripts/hooks, so `make prepush` runs before every push.
hooks:
	git config core.hooksPath scripts/hooks
	@echo "hooks: git now runs scripts/hooks/pre-push before each push (SKIP_PREPUSH=1 skips it once)"

clean:
	swift package clean
	cd Server && swift package clean
	rm -rf .build/*/debug/codecov

# Rebuilds the app icon from its two SVG drawings: AppIcon_Small.svg for the
# 16 pixel slot and AppIcon.svg for the rest. Commit the .icns it writes. Run it
# after every change to either drawing in Design/AppIcon/. Nothing checks that
# they still match: no CI step runs this, and it needs a Mac (AppKit, iconutil).
icon:
	@iconset=$$(swift scripts/make-app-icon.swift) && \
	iconutil -c icns "$$iconset" -o Sources/WellSpentApp/Resources/AppIcon.icns && \
	echo "Wrote Sources/WellSpentApp/Resources/AppIcon.icns"

# The iPhone's icon, from the same master drawing, full bleed and opaque.
iphone-icon:
	@swift scripts/make-app-icon.swift iphone iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png && \
	echo "Wrote iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"

# Builds ".build/app/WellSpent Staging.app", signed ad hoc. WELLSPENT_ENV=live
# builds .build/app/WellSpent.app instead. The beta workflow runs this as live,
# with VERSION, BUILD and ARCHS set; locally it builds for this Mac only.
app:
	scripts/make-app.sh

# The Mac UI test: the real window, driven by XCUITest against the staging
# server with three test accounts (Tests/WellSpentUITests). It needs Xcode and
# xcodegen (brew install xcodegen), and these six variables in the shell,
# exported from a file kept outside the repo and sourced by hand first
# (scripts/fresh-test-accounts.py writes one):
#   WELLSPENT_UI_TEST_EMAIL    WELLSPENT_UI_TEST_PASSWORD
#   WELLSPENT_UI_TEST_EMAIL_2  WELLSPENT_UI_TEST_PASSWORD_2
#   WELLSPENT_UI_TEST_EMAIL_3  WELLSPENT_UI_TEST_PASSWORD_3
# WELLSPENT_UI_TEST_SERVER is optional and defaults to https://staging.wellspent.space.
# All three accounts must exist on staging with their addresses confirmed.
# WELLSPENT_UI_TEST_MAILBOX_TOKEN is optional too. With it, the tests that make
# an account read the code staging emails it (Tests/UITestShared/StagingMailbox.swift).
# Without it, they skip. The values reach the test runner as TEST_RUNNER_
# variables, never on a command line.
#
# The app's window opens on screen for the whole run, so run it when nobody is
# using this Mac for anything else. The first run asks once to let Xcode's test
# manager control the app.
#
# UI_TEST_ONLY runs the test classes or tests it lists, with spaces between, such as
# WellSpentUITests/MoneyWheelTests, as IPHONE_UI_TEST_ONLY does for the iPhone.
# UI_TEST_SHARD=2/3 runs the second of three parts of the test classes, as CI
# does to run the parts at once. scripts/ui-test-shard.sh picks each part's
# classes from the test files, so every class is in exactly one part.
#
# Xcode/project.yml is the source; the .xcodeproj it generates is ignored.
# Everything xcodebuild writes stays under .build/, including the result bundle
# with the screenshots XCUITest takes when a step fails.
UI_TEST_PROJECT := Xcode/WellSpentMac.xcodeproj
UI_TEST_VARS := WELLSPENT_UI_TEST_EMAIL WELLSPENT_UI_TEST_PASSWORD WELLSPENT_UI_TEST_EMAIL_2 WELLSPENT_UI_TEST_PASSWORD_2 \
	WELLSPENT_UI_TEST_EMAIL_3 WELLSPENT_UI_TEST_PASSWORD_3
ifeq ($(findstring Xcode.app,$(DEVELOPER_DIR_PATH)),Xcode.app)
UI_TEST_DEVELOPER_DIR := $(DEVELOPER_DIR_PATH)
else
UI_TEST_DEVELOPER_DIR := /Applications/Xcode.app/Contents/Developer
endif
UI_TEST_XCODEBUILD := DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" xcodebuild \
	-project $(UI_TEST_PROJECT) -scheme WellSpentUITests -destination 'platform=macOS' \
	-derivedDataPath .build/xcode -clonedSourcePackagesDirPath .build/xcode-packages

# Generates the Xcode project from Xcode/project.yml.
ui-test-project:
	@command -v xcodegen >/dev/null || { echo "xcodegen is not installed. brew install xcodegen"; exit 1; }
	xcodegen generate --spec Xcode/project.yml --quiet

# Compiles the app and the test without running anything. No window opens.
ui-test-build: ui-test-project
	$(UI_TEST_XCODEBUILD) build-for-testing

# Stops when a test account variable is missing. The UI tests and the release twin
# both sign in to staging with them.
UI_TEST_VARS_SET = for name in $(UI_TEST_VARS); do \
		eval "value=\$$$$name"; \
		if [ -z "$$value" ]; then \
			echo "$$name is not set. Source the file that exports the six test account variables first."; \
			exit 1; \
		fi; \
	done
# Hands the test account variables to the test runner.
UI_TEST_ACCOUNTS = TEST_RUNNER_WELLSPENT_UI_TEST_EMAIL="$$WELLSPENT_UI_TEST_EMAIL" \
	TEST_RUNNER_WELLSPENT_UI_TEST_PASSWORD="$$WELLSPENT_UI_TEST_PASSWORD" \
	TEST_RUNNER_WELLSPENT_UI_TEST_EMAIL_2="$$WELLSPENT_UI_TEST_EMAIL_2" \
	TEST_RUNNER_WELLSPENT_UI_TEST_PASSWORD_2="$$WELLSPENT_UI_TEST_PASSWORD_2" \
	TEST_RUNNER_WELLSPENT_UI_TEST_EMAIL_3="$$WELLSPENT_UI_TEST_EMAIL_3" \
	TEST_RUNNER_WELLSPENT_UI_TEST_PASSWORD_3="$$WELLSPENT_UI_TEST_PASSWORD_3" \
	TEST_RUNNER_WELLSPENT_UI_TEST_SERVER="$$WELLSPENT_UI_TEST_SERVER" \
	TEST_RUNNER_WELLSPENT_UI_TEST_MAILBOX_TOKEN="$$WELLSPENT_UI_TEST_MAILBOX_TOKEN"

# ReleaseTwinTests is left out: it can only run against a built twin, which
# is make release-twin's job. Left out, it is not a skip.
ui-test: ui-test-project
	@$(UI_TEST_VARS_SET)
	rm -rf .build/xcode/ui-test.xcresult
	only="$(foreach test,$(UI_TEST_ONLY),-only-testing:$(test))"; \
	if [ -n "$(UI_TEST_SHARD)" ]; then \
		only=$$(scripts/ui-test-shard.sh Tests/WellSpentUITests WellSpentUITests "$(UI_TEST_SHARD)") || exit 1; \
		echo "This part's classes:" $$only; \
	fi; \
	$(UI_TEST_ACCOUNTS) \
	$(UI_TEST_XCODEBUILD) test -retry-tests-on-failure -test-iterations 2 -test-timeouts-enabled YES -default-test-execution-time-allowance 900 -maximum-test-execution-time-allowance 1200 \
		-resultBundlePath .build/xcode/ui-test.xcresult $$only \
		-skip-testing:WellSpentUITests/ReleaseTwinTests || true; \
	DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" scripts/ui-test-outcome.sh .build/xcode/ui-test.xcresult

# The iPhone app (iOS/), as a staging build for the iOS Simulator. It needs
# Xcode and xcodegen. iOS/project.yml is the source, and the .xcodeproj it
# generates is ignored. Everything xcodebuild writes stays under .build/, and
# the app lands in .build/xcode-iphone/Build/Products/Debug-iphonesimulator.
IPHONE_PROJECT := iOS/WellSpentPhone.xcodeproj
IPHONE_XCODEBUILD := DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" xcodebuild \
	-project $(IPHONE_PROJECT) -scheme WellSpentPhone -destination 'generic/platform=iOS Simulator' \
	-derivedDataPath .build/xcode-iphone -clonedSourcePackagesDirPath .build/xcode-packages

# Generates the Xcode project from iOS/project.yml.
iphone-project:
	@command -v xcodegen >/dev/null || { echo "xcodegen is not installed. brew install xcodegen"; exit 1; }
	xcodegen generate --spec iOS/project.yml --quiet

# Builds the iPhone app for the simulator. Nothing runs and no window opens.
iphone-build: iphone-project
	$(IPHONE_XCODEBUILD) build

# Builds the iPhone app and its UI tests, without running them. Built for
# coverage, since the run (iphone-ui-test) measures it: a run on a build made
# without it records an empty report (scripts/phone-coverage.sh).
iphone-ui-test-build: iphone-project
	$(IPHONE_XCODEBUILD) build-for-testing -enableCodeCoverage YES

# The iPhone UI tests (iOS/UITests), once in light and once in dark, each on a
# simulator made for the run and deleted after, so nothing of an earlier run
# is left in the app. It runs headless: no Simulator window opens, and the
# Mac's screen is never taken. The tests that sign in read the same four
# WELLSPENT_UI_TEST_ variables as the Mac's (see ui-test above), and the tests
# that make an account its mailbox token. Each skips without them, and runs in
# light only: the local tests already draw every screen in dark, and every
# sign-in counts against staging's limits. The rest need no account and no
# server. If anything stops the run, Control-C included, the simulator is still
# deleted. Each simulator is told it has shown its keyboard's first-run tip:
# CI's on-screen keyboard otherwise opens with it over the keys, and the tests
# stall reading the screen. The simulator is the newest numbered iPhone the
# machine has, unless IPHONE_UI_TEST_DEVICE names one, such as "iPhone 17".
# IPHONE_UI_TEST_ONLY runs the test classes or tests it lists, with spaces between, such as
# WellSpentPhoneUITests/PhoneSignInSyncTests.
# IPHONE_UI_TEST_LOOKS=dark runs one look only, so CI can give each look a
# Mac of its own.
# IPHONE_UI_TEST_SHARD=1/2 runs the first of two parts of the test classes, as
# UI_TEST_SHARD does for the Mac. Each look's result bundle,
# .build/xcode-iphone/ui-test-<look>.xcresult, holds the code coverage of the
# run, the iPhone's own screens included, which no Mac test can reach.
IPHONE_SIMCTL := DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" xcrun simctl
IPHONE_UI_TEST_LOOKS ?= light dark
# Stops when a test account variable is missing, as the Mac's ui-test does,
# so the signed-in tests never skip quietly. IPHONE_UI_TEST_WITHOUT_ACCOUNTS=1
# runs it with none, which CI does only when it has no test mailbox, as for a
# fork, and says so: the tests that need no account still run.
iphone-ui-test: iphone-ui-test-build
	@if [ "$(IPHONE_UI_TEST_WITHOUT_ACCOUNTS)" != "1" ]; then $(UI_TEST_VARS_SET); fi
	@set -e; \
	export DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)"; \
	only="$(foreach test,$(IPHONE_UI_TEST_ONLY),-only-testing:$(test))"; \
	if [ -n "$(IPHONE_UI_TEST_SHARD)" ]; then \
		only=$$(scripts/ui-test-shard.sh iOS/UITests WellSpentPhoneUITests "$(IPHONE_UI_TEST_SHARD)") || exit 1; \
		echo "This part's classes:" $$only; \
	fi; \
	runtime=$$($(IPHONE_SIMCTL) list runtimes available | grep '^iOS ' | tail -1 | awk '{print $$NF}'); \
	device="$(IPHONE_UI_TEST_DEVICE)"; \
	if [ -z "$$device" ]; then \
		device=$$($(IPHONE_SIMCTL) list devicetypes | grep -E '^iPhone [0-9]+ \(' | sort -k2,2n | tail -1 | sed -E 's/.*\((.*)\)$$/\1/'); \
	fi; \
	for look in $(IPHONE_UI_TEST_LOOKS); do \
		udid=$$($(IPHONE_SIMCTL) create "wellspent-ui-test-$$look" "$$device" "$$runtime"); \
		trap '$(IPHONE_SIMCTL) shutdown "$$udid" >/dev/null 2>&1 || true; $(IPHONE_SIMCTL) delete "$$udid" >/dev/null 2>&1 || true' EXIT; \
		trap 'exit 130' INT TERM; \
		$(IPHONE_SIMCTL) boot "$$udid"; \
		$(IPHONE_SIMCTL) bootstatus "$$udid" -b >/dev/null; \
		$(IPHONE_SIMCTL) spawn "$$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true; \
		$(IPHONE_SIMCTL) spawn "$$udid" defaults write com.apple.Preferences DidShowContinuousPathIntroduction -bool true; \
		$(IPHONE_SIMCTL) ui "$$udid" appearance $$look; \
		result=.build/xcode-iphone/ui-test-$$look; \
		rm -rf $$result.xcresult $$result-retry.xcresult $$result-lost.txt; \
		phone_tests() { \
			bundle=$$1; shift; \
			TEST_RUNNER_WELLSPENT_UI_TEST_EMAIL="$$WELLSPENT_UI_TEST_EMAIL" \
			TEST_RUNNER_WELLSPENT_UI_TEST_PASSWORD="$$WELLSPENT_UI_TEST_PASSWORD" \
			TEST_RUNNER_WELLSPENT_UI_TEST_EMAIL_2="$$WELLSPENT_UI_TEST_EMAIL_2" \
			TEST_RUNNER_WELLSPENT_UI_TEST_PASSWORD_2="$$WELLSPENT_UI_TEST_PASSWORD_2" \
			TEST_RUNNER_WELLSPENT_UI_TEST_EMAIL_3="$$WELLSPENT_UI_TEST_EMAIL_3" \
			TEST_RUNNER_WELLSPENT_UI_TEST_PASSWORD_3="$$WELLSPENT_UI_TEST_PASSWORD_3" \
			TEST_RUNNER_WELLSPENT_UI_TEST_SERVER="$$WELLSPENT_UI_TEST_SERVER" \
			TEST_RUNNER_WELLSPENT_UI_TEST_MAILBOX_TOKEN="$$WELLSPENT_UI_TEST_MAILBOX_TOKEN" \
			DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" xcodebuild test-without-building \
				-test-timeouts-enabled YES -default-test-execution-time-allowance 900 -maximum-test-execution-time-allowance 1200 \
				-project $(IPHONE_PROJECT) -scheme WellSpentPhone -destination "id=$$udid" \
				-derivedDataPath .build/xcode-iphone -clonedSourcePackagesDirPath .build/xcode-packages \
				-resultBundlePath "$$bundle" "$$@"; \
		}; \
		status=0; \
		phone_tests $$result.xcresult -retry-tests-on-failure -test-iterations 2 -enableCodeCoverage YES \
			$$only \
			$$(if [ $$look = dark ]; then echo -skip-testing:WellSpentPhoneUITests/PhoneSignInSyncTests \
				-skip-testing:WellSpentPhoneUITests/PhoneSharingTests \
				-skip-testing:WellSpentPhoneUITests/PhoneSharedEntriesTests \
				-skip-testing:WellSpentPhoneUITests/PhoneLevelsAndLinksTests \
				-skip-testing:WellSpentPhoneUITests/PhoneAccountTests \
				-skip-testing:WellSpentPhoneUITests/PhoneNewAccountTests; fi) \
			|| status=$$?; \
		outcome=0; \
		DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" scripts/ui-test-outcome.sh $$result.xcresult $$result-lost.txt || outcome=$$?; \
		if [ $$outcome = 2 ]; then \
			echo "These failed, and lost their retry when the test runner restarted. Each now has its retry, on its own:"; \
			cat $$result-lost.txt; \
			outcome=0; \
			phone_tests $$result-retry.xcresult $$(sed 's/^/-only-testing:/' $$result-lost.txt) || true; \
			DEVELOPER_DIR="$(UI_TEST_DEVELOPER_DIR)" scripts/ui-test-outcome.sh $$result-retry.xcresult --retry-of $$result-lost.txt || outcome=1; \
		fi; \
		$(IPHONE_SIMCTL) shutdown "$$udid" || true; \
		$(IPHONE_SIMCTL) delete "$$udid" || true; \
		trap - EXIT INT TERM; \
		if [ $$outcome != 0 ]; then \
			echo "iPhone UI tests failed in $$look mode (xcodebuild status $$status)"; exit 1; \
		fi; \
	done

# The TestFlight build: WellSpent.app sandboxed and signed for the Mac App Store,
# inside a signed installer package, checked by App Store Connect. It never
# uploads. The profile, the certificate names and the API key info live outside
# the repo in a folder each machine sets up. scripts/make-app.sh and
# scripts/testflight.sh list the variables. It needs Xcode, not just the command
# line tools, so DEVELOPER_DIR is set for every step. The build number is the UTC
# minute, which only ever goes up, as App Store Connect requires.
XCODE ?= /Applications/Xcode.app/Contents/Developer
APPLE_DIR ?= $(HOME)/.config/wellspent/apple
PROFILE ?= $(APPLE_DIR)/WellSpent_Mac_App_Store.provisionprofile
KEYINFO ?= $(APPLE_DIR)/keyinfo.txt
# The version is the release's, from the vX.Y.Z tag on the commit being built,
# since a TestFlight build comes only from a release tag. Without one, make
# testflight stops, unless TESTFLIGHT_VERSION is given for a trial build.
TESTFLIGHT_VERSION ?= $(patsubst v%,%,$(shell git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null))
# Worked out once, so every step of one run uses the same build number.
ifeq ($(origin TESTFLIGHT_BUILD),undefined)
TESTFLIGHT_BUILD := $(shell date -u +%Y%m%d%H%M)
endif
# The flags a TestFlight build carries on, so testers reach extensions with no
# switch (decided 2026-10-29). The App Store build is made without them. The
# private Properties package is linked from its checkout beside this one. Outside
# the block above: `testflight` hands the twin its build number, and the twin needs
# these too.
TESTFLIGHT_FEATURES ?= extensions,properties,pricelabs
TESTFLIGHT_PROPERTIES_PATH ?= $(HOME)/rvn/wellspent-properties
TESTFLIGHT_OUT := .build/testflight
TESTFLIGHT_APP := $(TESTFLIGHT_OUT)/WellSpent.app
TESTFLIGHT_PKG := $(TESTFLIGHT_OUT)/WellSpent.pkg

testflight:
	@[ -n "$(TESTFLIGHT_VERSION)" ] || { echo "make testflight builds a release: check out its vX.Y.Z tag, or give TESTFLIGHT_VERSION for a trial build." >&2; exit 1; }
	DEVELOPER_DIR=$(XCODE) WELLSPENT_ENV=live SIGN=appstore VERSION=$(TESTFLIGHT_VERSION) BUILD=$(TESTFLIGHT_BUILD) \
		WELLSPENT_FEATURES="$(TESTFLIGHT_FEATURES)" WELLSPENT_PROPERTIES_PATH="$(TESTFLIGHT_PROPERTIES_PATH)" \
		OUT=$(TESTFLIGHT_OUT) SCRATCH=.build/appstore PROFILE="$(PROFILE)" KEYINFO="$(KEYINFO)" scripts/make-app.sh
	scripts/release-check.sh "$(TESTFLIGHT_APP)" "$(TESTFLIGHT_VERSION)" "$(TESTFLIGHT_BUILD)" "$(TESTFLIGHT_FEATURES)"
	$(MAKE) release-twin TESTFLIGHT_VERSION=$(TESTFLIGHT_VERSION) TESTFLIGHT_BUILD=$(TESTFLIGHT_BUILD)
	DEVELOPER_DIR=$(XCODE) KEYINFO="$(KEYINFO)" scripts/testflight.sh package "$(TESTFLIGHT_APP)" "$(TESTFLIGHT_PKG)"
	DEVELOPER_DIR=$(XCODE) KEYINFO="$(KEYINFO)" scripts/testflight.sh validate "$(TESTFLIGHT_PKG)"

# Uploads the package make testflight validated, and nothing else. App Store
# Connect takes a few minutes to process it, then it shows under TestFlight.
testflight-upload:
	DEVELOPER_DIR=$(XCODE) KEYINFO="$(KEYINFO)" scripts/testflight.sh upload "$(TESTFLIGHT_PKG)"

# The Linux release: the live app, packaged for install, from the same vX.Y.Z
# tag and with the same flags as the TestFlight builds, so the two can't
# differ. It stops without a release tag, as make testflight does. It needs
# Swift with the GTK 4 and libsecret headers, which the Linux UI test image has,
# and the Properties checkout at the commit .github/properties-ref names.
LINUX_RELEASE_PROPERTIES_PATH ?= $(TESTFLIGHT_PROPERTIES_PATH)

linux-release:
	@[ -n "$(TESTFLIGHT_VERSION)" ] || { echo "make linux-release builds a release: check out its vX.Y.Z tag, or give TESTFLIGHT_VERSION for a trial build." >&2; exit 1; }
	WELLSPENT_ENV=live VERSION=$(TESTFLIGHT_VERSION) WELLSPENT_FEATURES="$(TESTFLIGHT_FEATURES)" \
		WELLSPENT_PROPERTIES_PATH="$(LINUX_RELEASE_PROPERTIES_PATH)" Linux/scripts/package.sh

# The iPhone's TestFlight build: the live iPhone app, archived and exported by
# Xcode, signed for the App Store, as one .ipa, release-checked and checked by
# App Store Connect. It never uploads. The version comes from the release tag,
# as for the Mac, and the build number is the same UTC minute. The iPhone App
# Store profile lives in the same folder outside the repo.
IPHONE_PROFILE ?= $(APPLE_DIR)/WellSpent_iPhone_App_Store.mobileprovision
IPHONE_TESTFLIGHT_OUT := .build/iphone-testflight
IPHONE_TESTFLIGHT_IPA := $(IPHONE_TESTFLIGHT_OUT)/WellSpentPhone.ipa

iphone-testflight: iphone-project
	@[ -n "$(TESTFLIGHT_VERSION)" ] || { echo "make iphone-testflight builds a release: check out its vX.Y.Z tag, or give TESTFLIGHT_VERSION for a trial build." >&2; exit 1; }
	DEVELOPER_DIR=$(XCODE) WELLSPENT_FEATURES="$(TESTFLIGHT_FEATURES)" WELLSPENT_PROPERTIES_PATH="$(TESTFLIGHT_PROPERTIES_PATH)" \
		scripts/make-iphone-ipa.sh "$(IPHONE_PROFILE)" "$(TESTFLIGHT_VERSION)" "$(TESTFLIGHT_BUILD)" "$(IPHONE_TESTFLIGHT_OUT)"
	@# The release check reads the app inside the .ipa, the one that uploads, as
	@# the export signed it, not the archive's.
	rm -rf "$(IPHONE_TESTFLIGHT_OUT)/check" && unzip -q "$(IPHONE_TESTFLIGHT_IPA)" -d "$(IPHONE_TESTFLIGHT_OUT)/check"
	scripts/release-check.sh "$(IPHONE_TESTFLIGHT_OUT)/check/Payload/WellSpentPhone.app" "$(TESTFLIGHT_VERSION)" "$(TESTFLIGHT_BUILD)" "$(TESTFLIGHT_FEATURES)"
	DEVELOPER_DIR=$(XCODE) KEYINFO="$(KEYINFO)" PLATFORM=ios scripts/testflight.sh validate "$(IPHONE_TESTFLIGHT_IPA)"

# Uploads the .ipa make iphone-testflight validated, and nothing else.
iphone-testflight-upload:
	DEVELOPER_DIR=$(XCODE) KEYINFO="$(KEYINFO)" PLATFORM=ios scripts/testflight.sh upload "$(IPHONE_TESTFLIGHT_IPA)"

# The release twin: the same commit on staging, signed for development under its
# own app ID with a profile for this Mac only, so it runs here the way the App
# Store build runs on a tester's Mac. scripts/make-app.sh says how it is signed.
# A UI test signs in, adds a group, quits, opens it again, and checks it is still
# signed in with the group there. It takes the screen for about a minute and needs
# the four test account variables, as make ui-test does. make testflight runs it
# before packaging, so a release that fails it never uploads.
TWIN_PROFILE ?= $(APPLE_DIR)/WellSpent_Twin_Development.provisionprofile
TWIN_OUT := .build/twin
TWIN_APP := $(CURDIR)/$(TWIN_OUT)/WellSpent Twin.app
release-twin: ui-test-project
	@$(UI_TEST_VARS_SET)
	DEVELOPER_DIR=$(XCODE) WELLSPENT_ENV=staging SIGN=development VERSION=$(or $(TESTFLIGHT_VERSION),0.0.0-twin) \
		BUILD=$(TESTFLIGHT_BUILD) OUT=$(TWIN_OUT) SCRATCH=.build/twin-scratch TWIN_PROFILE="$(TWIN_PROFILE)" \
		WELLSPENT_FEATURES="$(TESTFLIGHT_FEATURES)" WELLSPENT_PROPERTIES_PATH="$(TESTFLIGHT_PROPERTIES_PATH)" \
		KEYINFO="$(KEYINFO)" scripts/make-app.sh
	$(UI_TEST_XCODEBUILD) build-for-testing
	rm -rf .build/xcode/release-twin.xcresult
	TEST_RUNNER_WELLSPENT_TWIN_APP="$(TWIN_APP)" TEST_RUNNER_WELLSPENT_TWIN_FEATURES="$(TESTFLIGHT_FEATURES)" \
		$(UI_TEST_ACCOUNTS) $(UI_TEST_XCODEBUILD) test-without-building \
		-only-testing:WellSpentUITests/ReleaseTwinTests -resultBundlePath .build/xcode/release-twin.xcresult
