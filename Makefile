# Apple Notes Exporter - Makefile
# For terminal-based development workflow

.PHONY: help build run clean logs test test-ui test-cli test-all test-formats rebuild install icon \
        release release-archive release-export release-notarize release-zip release-verify release-clean \
        sparkle-keys release-appcast check-licenses

# Configuration
PROJECT = Apple Notes Exporter/Apple Notes Exporter.xcodeproj
SCHEME = Apple Notes Exporter
CONFIG = Debug
BUILD_DIR = Apple Notes Exporter/build
APP_NAME = Apple Notes Exporter.app
BUNDLE_ID = com.konstantinzaremski.Apple-Notes-Exporter
ICON_SVG = icon/icon.svg
ICON_DIR = icon
ICONSET_DIR = Apple Notes Exporter/Apple Notes Exporter/Assets.xcassets/AppIcon.appiconset

# Code signing flags for local dev builds without a valid cert.
UNSIGNED = CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

# xcodebuild needs the full Xcode toolchain. If xcode-select is pointing at
# Command Line Tools, send every xcodebuild invocation to Xcode.app instead.
ifeq ($(shell xcode-select -p 2>/dev/null),/Library/Developer/CommandLineTools)
  export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
endif

# Release configuration. The notary profile must be set up once on this
# machine via:
#   xcrun notarytool store-credentials "$(NOTARY_PROFILE)" \
#     --apple-id <your-apple-id> --team-id Q7TB7B38LW --password <app-specific-password>
RELEASE_DIR     = release
RELEASE_TEAM_ID = Q7TB7B38LW
NOTARY_PROFILE  = ANE-NOTARYTOOL

# Read versions from the Release build settings so the zip name stays in sync
# with whatever the .xcconfig / project says. Slow (one xcodebuild call), so
# only invoke when the variables are actually used (=).
RELEASE_VERSION  = $(shell xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration Release -showBuildSettings 2>/dev/null | awk '/^ +MARKETING_VERSION = /{print $$3}' | head -1)
RELEASE_BUILD    = $(shell xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration Release -showBuildSettings 2>/dev/null | awk '/^ +CURRENT_PROJECT_VERSION = /{print $$3}' | head -1)
# Naming convention from past releases:
#   build 1  -> AppleNotesExporter_v<VERSION>.zip
#   build N  -> AppleNotesExporter_v<VERSION>-<N>.zip
RELEASE_SUFFIX   = $(if $(filter 1,$(RELEASE_BUILD)),,-$(RELEASE_BUILD))
RELEASE_ZIP_NAME = AppleNotesExporter_v$(RELEASE_VERSION)$(RELEASE_SUFFIX)

# Sparkle (automatic updates). Local secrets live in .env, which is gitignored;
# see .env.example. SPARKLE_PRIVATE_KEY signs the appcast. Without it,
# Sparkle's tools fall back to the key in the login Keychain.
-include .env
export SPARKLE_PRIVATE_KEY

INFO_PLIST       = Apple Notes Exporter/Apple-Notes-Exporter-Info.plist
APPCAST          = docs/appcast.xml
APPCAST_STAGING  = $(RELEASE_DIR)/sparkle
RELEASES_URL     = https://github.com/kzaremski/apple-notes-exporter/releases/download
RELEASE_PAGE_URL = https://github.com/kzaremski/apple-notes-exporter/releases
# Release notes shown in Sparkle's update dialog: an HTML fragment (no
# <html> or <body>) per version, embedded into the appcast.
RELEASE_NOTES    = release-notes/$(RELEASE_VERSION).html
# Sparkle's command-line tools ship inside its Swift package. Look in the
# Makefile's build folder and then in Xcode's DerivedData; set SPARKLE_BIN in
# .env to point somewhere else.
# (A shell loop rather than $(wildcard), which splits BUILD_DIR at its spaces.)
SPARKLE_BIN ?= $(shell for d in "$(BUILD_DIR)/SourcePackages/artifacts/sparkle/Sparkle/bin" \
                       "$(HOME)"/Library/Developer/Xcode/DerivedData/Apple_Notes_Exporter-*/SourcePackages/artifacts/sparkle/Sparkle/bin; \
                       do [ -x "$$d/generate_appcast" ] && { echo "$$d"; break; }; done)

# Default target
help:
	@echo "Apple Notes Exporter - Make targets:"
	@echo ""
	@echo "  make build        - Build the app (Debug; CLI + MCP embedded in SharedSupport)"
	@echo "  make run          - Build and run the app"
	@echo "  make clean        - Clean build artifacts"
	@echo "  make rebuild      - Clean and build"
	@echo "  make logs         - Stream app logs (run in separate terminal)"
	@echo "  make test         - Run unit tests (skips UI tests; unsigned Debug)"
	@echo "  make test-cli     - Offline CLI checks (help, sync-status history, missing db)"
	@echo "  make test-all     - unit tests + offline CLI (no Notes database / FDA needed)"
	@echo "  make test-ui      - Run UI tests (needs a signed runner)"
	@echo "  make test-formats - Export a sample note via the embedded CLI to every format"
	@echo "                      OUTPUT=/path FILTER=title FORMATS=\"pdf html\""
	@echo "                      Needs Full Disk Access on the terminal."
	@echo "  make install      - Build and install to /Applications"
	@echo "  make icon         - Generate app icon from icon/icon.svg"
	@echo "  make check-licenses - Check every package's license (and NOTICE) is bundled,"
	@echo "                      current and listed on the license screen."
	@echo ""
	@echo "Release flow:"
	@echo "  make release         - Archive, export, notarize, staple, and produce a"
	@echo "                          downloadable .zip in release/."
	@echo "  make release-archive - Just the .xcarchive step."
	@echo "  make release-export  - Export the .app from the archive (Developer ID)."
	@echo "  make release-notarize- Submit to Apple notary, wait, staple."
	@echo "  make release-zip     - Produce AppleNotesExporter_v<VERSION>[-<BUILD>].zip"
	@echo "  make release-verify  - Verify a built zip (ZIP=path) and print reference"
	@echo "                          CDHashes for the release notes."
	@echo "  make release-clean   - Remove the release/ output directory."
	@echo "  make release-appcast - Add the release zip to docs/appcast.xml, signed with"
	@echo "                          SPARKLE_PRIVATE_KEY from .env (or the Keychain)."
	@echo "  make sparkle-keys    - One-time: create the Sparkle key pair, save the"
	@echo "                          private key to .env and the public key to Info.plist."
	@echo ""
	@echo "The notes-export CLI and notes-export-mcp server are built as dependencies"
	@echo "of the main app target and embedded into Contents/SharedSupport/ of the .app."

# Build the project. UNSIGNED flags let local dev builds work without a dev cert.
build:
	@echo "🔨 Building $(SCHEME)..."
	@set -o pipefail && xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration $(CONFIG) \
		-derivedDataPath "$(BUILD_DIR)" \
		$(UNSIGNED) \
		build 2>&1 | tee build.log | grep -E "error:|warning:|BUILD SUCCEEDED|BUILD FAILED|^/" || true
	@if grep -q "BUILD FAILED" build.log 2>/dev/null; then \
		echo ""; \
		echo "❌ Build failed! Errors:"; \
		grep "error:" build.log | head -20; \
		exit 1; \
	elif grep -q "BUILD SUCCEEDED" build.log 2>/dev/null; then \
		echo "✅ Build succeeded"; \
	fi

# Export a note (or matching subset) to every supported format under OUTPUT.
# Usage:
#   make test-formats OUTPUT=/path/to/dir                     # all notes, every format
#   make test-formats OUTPUT=/path FILTER="vacation"          # notes whose title contains "vacation"
#   make test-formats OUTPUT=/path FILTER=test FORMATS="pdf html md"  # subset of formats
OUTPUT ?= $(HOME)/Downloads/ane-format-test
FILTER ?=
FORMATS ?= html pdf pdf-vector markdown anytype rtf txt tex json jsonl xml csv opml org docx odt epub enex

test-formats: build
	@CLI="$(BUILD_DIR)/Build/Products/$(CONFIG)/$(APP_NAME)/Contents/SharedSupport/notes-export"; \
	if [ ! -x "$$CLI" ]; then echo "❌ Embedded CLI not found at $$CLI"; exit 1; fi; \
	mkdir -p "$(OUTPUT)"; \
	FILTER_ARG=""; \
	if [ -n "$(FILTER)" ]; then FILTER_ARG="--title-contains $(FILTER)"; fi; \
	echo ""; \
	echo "📤 Testing all export formats"; \
	echo "   Output:  $(OUTPUT)"; \
	echo "   Filter:  $${FILTER:-<none, all notes>}"; \
	echo "   CLI:     $$CLI"; \
	echo ""; \
	printf "%-10s %-4s %-5s %-5s %s\n" "FORMAT" "RC" "EXP" "FAIL" "OUTPUT"; \
	echo "-------------------------------------------------------------"; \
	passed=0; failed=0; \
	for f in $(FORMATS); do \
		dir="$(OUTPUT)/$$f"; \
		rm -rf "$$dir"; \
		mkdir -p "$$dir"; \
		result=$$("$$CLI" export --output "$$dir" --format "$$f" $$FILTER_ARG 2>&1); \
		rc=$$?; \
		exp=$$(echo "$$result" | grep -o '"exported" : [0-9]*' | head -1 | awk '{print $$NF}'); \
		fl=$$(echo "$$result" | grep -o '"failed" : [0-9]*' | head -1 | awk '{print $$NF}'); \
		if [ "$$rc" = "0" ] && [ "$${fl:-0}" = "0" ]; then passed=$$((passed+1)); status="✓"; else failed=$$((failed+1)); status="✗"; fi; \
		printf "%-10s %-4s %-5s %-5s %s %s\n" "$$f" "$$rc" "$${exp:-?}" "$${fl:-?}" "$$status" "$$dir"; \
	done; \
	echo "-------------------------------------------------------------"; \
	echo "✓ $$passed passed, ✗ $$failed failed of $$(echo $(FORMATS) | wc -w | tr -d ' ') formats"; \
	if [ "$$failed" -gt 0 ]; then exit 1; fi

# Offline CLI checks: no NoteStore and no Full Disk Access required.
# Covers help text (--folder id/descendants, sync history), sync-status JSON
# against a fixture manifest, and export failure on a missing --db path.
CLI_BIN = $(BUILD_DIR)/Build/Products/$(CONFIG)/$(APP_NAME)/Contents/SharedSupport/notes-export
MCP_BIN = $(BUILD_DIR)/Build/Products/$(CONFIG)/$(APP_NAME)/Contents/SharedSupport/notes-export-mcp

test-cli: build
	@if [ ! -x "$(CLI_BIN)" ]; then echo "❌ CLI not found at $(CLI_BIN)"; exit 1; fi
	@if [ ! -x "$(MCP_BIN)" ]; then echo "❌ MCP not found at $(MCP_BIN)"; exit 1; fi
	@bash scripts/test-cli-offline.sh "$(CLI_BIN)"

# Export every format into every destination against a generated fixture
# database and validate what comes out: XML parses with one root, JSON is an
# array when joined, packages open as zips, and so on. Needs no Notes library
# and no Full Disk Access, so it runs in CI.
FIXTURE_DB = $(BUILD_DIR)/fixture/NoteStore.sqlite

test-matrix: build
	@if [ ! -x "$(CLI_BIN)" ]; then echo "❌ CLI not found at $(CLI_BIN)"; exit 1; fi
	@bash scripts/make-fixture-notestore.sh "$(FIXTURE_DB)"
	@python3 scripts/test-export-matrix.py "$(CLI_BIN)" "$(FIXTURE_DB)"

test-all: test test-cli test-matrix

# Build and run
run: build
	@echo "🚀 Launching $(APP_NAME)..."
	@open "$(BUILD_DIR)/Build/Products/$(CONFIG)/$(APP_NAME)"

# Clean build artifacts
clean:
	@echo "🧹 Cleaning build artifacts..."
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		clean
	rm -rf "$(BUILD_DIR)"

# Clean and rebuild
rebuild: clean build

# Stream app logs (use in separate tmux pane/window)
logs:
	@echo "📋 Streaming logs for $(APP_NAME)..."
	@echo "Press Ctrl+C to stop"
	log stream --predicate 'subsystem == "$(BUNDLE_ID)"' --level debug

# Alternative: stream by process name
logs-process:
	@echo "📋 Streaming logs for process '$(SCHEME)'..."
	log stream --process "$(SCHEME)"

# Run unit tests. UI tests are excluded: the unsigned UITest runner exits
# before bootstrapping (xcodebuild: "Test crashed with signal kill").
test:
	@echo "🧪 Running unit tests..."
	@set -o pipefail && xcodebuild test \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(BUILD_DIR)" \
		-only-testing:"Apple Notes ExporterTests" \
		$(UNSIGNED) \
		2>&1 | tee test.log | grep -E "error:|warning:|passed on|failed on|TEST SUCCEEDED|TEST FAILED|^/" || true
	@if grep -q "TEST FAILED" test.log 2>/dev/null; then \
		echo ""; \
		echo "❌ Tests failed:"; \
		grep -E "failed on|error:" test.log | head -20; \
		exit 1; \
	elif grep -q "TEST SUCCEEDED" test.log 2>/dev/null; then \
		echo "✅ Tests passed"; \
	else \
		echo "❌ xcodebuild did not report TEST SUCCEEDED (see test.log)"; \
		exit 1; \
	fi

test-ui:
	@echo "🧪 Running UI tests..."
	xcodebuild test \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(BUILD_DIR)" \
		-only-testing:"Apple Notes ExporterUITests" \
		$(UNSIGNED)

# Build release version (used by `install`; not a distributable artifact).
release-build:
	@echo "🔨 Building Release configuration..."
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration Release \
		-derivedDataPath "$(BUILD_DIR)" \
		build

# Install to /Applications
install: release-build
	@echo "📦 Installing to /Applications..."
	@# Replace the bundle, never merge into it. `cp -R src.app /Applications/`
	@# copies *into* an existing bundle of the same name, so any file the old
	@# version shipped and the new one dropped survives. The new signature does
	@# not seal that leftover, and the install fails verification with
	@# "a sealed resource is missing or invalid".
	@set -e; \
		SRC="$(BUILD_DIR)/Build/Products/Release/$(APP_NAME)"; \
		DEST="/Applications/$(APP_NAME)"; \
		rm -rf "$$DEST"; \
		ditto "$$SRC" "$$DEST"; \
		codesign --verify --strict --verbose=2 "$$DEST"
	@echo "✅ Installed to /Applications/$(APP_NAME)"

# ─────────────────────────────────────────────────────────────────────────
# Release pipeline: archive → export → notarize → staple → zip
# Final artifact: release/AppleNotesExporter_v<MARKETING>[-<BUILD>].zip
# ─────────────────────────────────────────────────────────────────────────

release: release-archive release-export release-notarize release-zip
	@echo ""
	@echo "✅ Release complete."
	@echo "    Artifact: $(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip"
	@echo "    Upload to GitHub Releases via:"
	@echo "      gh release create v$(RELEASE_VERSION)$(RELEASE_SUFFIX) \\"
	@echo "        $(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip"
	@echo "    Then publish the update to Sparkle users:"
	@echo "      make release-appcast   (and commit $(APPCAST) to main)"

release-archive:
	@echo "📦 Archiving Release configuration..."
	@mkdir -p "$(RELEASE_DIR)"
	@rm -rf "$(RELEASE_DIR)/Apple Notes Exporter.xcarchive"
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration Release \
		-archivePath "$(RELEASE_DIR)/Apple Notes Exporter.xcarchive" \
		archive
	@echo "✅ Archive created at $(RELEASE_DIR)/Apple Notes Exporter.xcarchive"

release-export:
	@echo "📤 Exporting .app from archive (Developer ID)..."
	@if [ ! -d "$(RELEASE_DIR)/Apple Notes Exporter.xcarchive" ]; then \
		echo "❌ Archive not found. Run 'make release-archive' first."; exit 1; \
	fi
	@printf '%s\n' \
		'<?xml version="1.0" encoding="UTF-8"?>' \
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
		'<plist version="1.0">' \
		'<dict>' \
		'    <key>method</key>' \
		'    <string>developer-id</string>' \
		'    <key>teamID</key>' \
		'    <string>$(RELEASE_TEAM_ID)</string>' \
		'    <key>signingStyle</key>' \
		'    <string>automatic</string>' \
		'</dict>' \
		'</plist>' \
		> "$(RELEASE_DIR)/ExportOptions.plist"
	@rm -rf "$(RELEASE_DIR)/Export"
	xcodebuild -exportArchive \
		-archivePath "$(RELEASE_DIR)/Apple Notes Exporter.xcarchive" \
		-exportPath "$(RELEASE_DIR)/Export" \
		-exportOptionsPlist "$(RELEASE_DIR)/ExportOptions.plist"
	@echo "🔐 Verifying signatures..."
	@# `set -e` matters: these used to be `;`-chained with a trailing `|| true`,
	@# so the recipe always exited 0 and a broken build sailed through to
	@# notarization. Apple also deprecates --deep for verification, so each
	@# nested binary is checked on its own.
	@set -e; APP="$(RELEASE_DIR)/Export/$(APP_NAME)"; \
		codesign --verify --strict --verbose=2 "$$APP"; \
		for nested in "$$APP/Contents/SharedSupport/"* "$$APP/Contents/Frameworks/"*; do \
			[ -f "$$nested" ] || continue; \
			codesign --verify --strict --verbose=2 "$$nested"; \
		done
	@# Gatekeeper cannot pass before notarization, so this is informational here
	@# and enforced in release-notarize and release-zip.
	@APP="$(RELEASE_DIR)/Export/$(APP_NAME)"; \
		echo "   Gatekeeper (expected to be rejected until notarized):"; \
		spctl --assess --type execute --verbose "$$APP" 2>&1 | sed 's/^/     /' || true
	@echo "✅ Exported to $(RELEASE_DIR)/Export/$(APP_NAME)"

release-notarize:
	@echo "🍎 Submitting to Apple notary service..."
	@if [ ! -d "$(RELEASE_DIR)/Export/$(APP_NAME)" ]; then \
		echo "❌ Exported app not found. Run 'make release-export' first."; exit 1; \
	fi
	@if ! xcrun notarytool history --keychain-profile "$(NOTARY_PROFILE)" >/dev/null 2>&1; then \
		echo ""; \
		echo "❌ Notary credential profile '$(NOTARY_PROFILE)' is not set up."; \
		echo "   First-time setup:"; \
		echo "     xcrun notarytool store-credentials \"$(NOTARY_PROFILE)\" \\"; \
		echo "       --apple-id <your-apple-id> \\"; \
		echo "       --team-id $(RELEASE_TEAM_ID) \\"; \
		echo "       --password <app-specific-password>"; \
		echo "   App-specific passwords: https://account.apple.com → Sign-In and Security → App-Specific Passwords"; \
		exit 1; \
	fi
	@rm -f "$(RELEASE_DIR)/notarize.zip"
	ditto -c -k --keepParent "$(RELEASE_DIR)/Export/$(APP_NAME)" "$(RELEASE_DIR)/notarize.zip"
	xcrun notarytool submit "$(RELEASE_DIR)/notarize.zip" \
		--keychain-profile "$(NOTARY_PROFILE)" \
		--wait
	@rm -f "$(RELEASE_DIR)/notarize.zip"
	@echo "📎 Stapling notarization ticket to .app..."
	xcrun stapler staple "$(RELEASE_DIR)/Export/$(APP_NAME)"
	xcrun stapler validate "$(RELEASE_DIR)/Export/$(APP_NAME)"
	@# Now that the ticket is stapled, Gatekeeper acceptance is a hard gate.
	@set -e; APP="$(RELEASE_DIR)/Export/$(APP_NAME)"; \
		spctl --assess --type execute --verbose "$$APP"
	@echo "✅ Notarized and stapled."

release-zip:
	@echo "🗜  Creating distribution zip..."
	@if [ ! -d "$(RELEASE_DIR)/Export/$(APP_NAME)" ]; then \
		echo "❌ Stapled app not found. Run 'make release-notarize' first."; exit 1; \
	fi
	@rm -f "$(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip"
	ditto -c -k --keepParent "$(RELEASE_DIR)/Export/$(APP_NAME)" "$(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip"
	@SIZE=$$(du -h "$(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip" | cut -f1); \
		echo "✅ Created $(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip ($$SIZE)"
	@$(MAKE) --no-print-directory release-verify ZIP="$(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip"

# Verify the artifact a user actually downloads, by extracting the zip and
# checking that copy rather than the export directory it was made from. Also
# prints the reference values worth publishing alongside a release, so a report
# of "your release fails codesign" can be checked against something.
#   make release-verify ZIP=release/AppleNotesExporter_v2.0-2.zip
ZIP ?= $(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip

release-verify:
	@if [ ! -f "$(ZIP)" ]; then echo "❌ Zip not found: $(ZIP)"; exit 1; fi
	@echo "🔎 Verifying the distributed artifact: $(ZIP)"
	@set -e; \
		TMP=$$(mktemp -d); \
		trap 'rm -rf "$$TMP"' EXIT; \
		ditto -x -k "$(ZIP)" "$$TMP"; \
		APP="$$TMP/$(APP_NAME)"; \
		if [ ! -d "$$APP" ]; then echo "❌ $(APP_NAME) not found inside the zip"; exit 1; fi; \
		codesign --verify --strict --verbose=2 "$$APP"; \
		for nested in "$$APP/Contents/SharedSupport/"* "$$APP/Contents/Frameworks/"*; do \
			[ -f "$$nested" ] || continue; \
			codesign --verify --strict --verbose=2 "$$nested"; \
		done; \
		spctl --assess --type execute --verbose "$$APP"; \
		xcrun stapler validate "$$APP"; \
		echo ""; \
		echo "   Reference values (publish these in the release notes):"; \
		echo "     zip sha256   $$(shasum -a 256 "$(ZIP)" | cut -d' ' -f1)"; \
		codesign -dvvv --arch arm64  "$$APP" 2>&1 | awk -F= '/^CDHash/{print "     app arm64    "$$2}'; \
		codesign -dvvv --arch x86_64 "$$APP" 2>&1 | awk -F= '/^CDHash/{print "     app x86_64   "$$2}'; \
		codesign -dvvv "$$APP" 2>&1 | awk '/^Runtime Version/{print "     "$$0} /^Sealed Resources/{print "     "$$0}'
	@echo "✅ Distributed artifact verifies clean"

release-clean:
	@echo "🧹 Removing $(RELEASE_DIR)/..."
	@rm -rf "$(RELEASE_DIR)"
	@echo "✅ Release artifacts cleaned"

# Quick debug (build + run + logs)
# Run this in tmux with multiple panes:
#   Pane 1: make debug
#   Pane 2: make logs
debug: run

# Show build settings
settings:
	@xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-showBuildSettings

# List available schemes
schemes:
	@xcodebuild -project "$(PROJECT)" -list

# Check for build errors
check:
	@echo "🔍 Running build check..."
	@xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration $(CONFIG) \
		-derivedDataPath "$(BUILD_DIR)" \
		-dry-run \
		build 2>&1 | grep -i error || echo "✅ No build errors detected"

# Generate app icon from SVG
icon:
	@echo "🎨 Generating app icon from $(ICON_SVG)..."
	@if ! command -v rsvg-convert >/dev/null 2>&1 && ! command -v inkscape >/dev/null 2>&1; then \
		echo "❌ Error: Neither rsvg-convert nor inkscape found."; \
		echo "Install librsvg with: brew install librsvg"; \
		echo "Or install Inkscape with: brew install --cask inkscape"; \
		exit 1; \
	fi
	@if [ ! -f "$(ICON_SVG)" ]; then \
		echo "❌ Error: $(ICON_SVG) not found"; \
		exit 1; \
	fi
	@echo "Generating PNG files at various sizes..."
	@mkdir -p "$(ICON_DIR)"
	@for size in 16 32 64 128 256 512 1024; do \
		if command -v rsvg-convert >/dev/null 2>&1; then \
			rsvg-convert -w $$size -h $$size "$(ICON_SVG)" -o "$(ICON_DIR)/icon_$$size.png"; \
		else \
			inkscape "$(ICON_SVG)" -w $$size -h $$size -o "$(ICON_DIR)/icon_$$size.png" 2>/dev/null; \
		fi; \
		echo "  ✓ Generated icon_$$size.png"; \
	done
	@echo ""
	@echo "📦 Copying icons to Xcode asset catalog..."
	@cp "$(ICON_DIR)/icon_16.png" "$(ICONSET_DIR)/icon_16.png"
	@cp "$(ICON_DIR)/icon_32.png" "$(ICONSET_DIR)/icon_32.png"
	@cp "$(ICON_DIR)/icon_32.png" "$(ICONSET_DIR)/icon_32 1.png"
	@cp "$(ICON_DIR)/icon_64.png" "$(ICONSET_DIR)/icon_64.png"
	@cp "$(ICON_DIR)/icon_128.png" "$(ICONSET_DIR)/icon_128.png"
	@cp "$(ICON_DIR)/icon_256.png" "$(ICONSET_DIR)/icon_256.png"
	@cp "$(ICON_DIR)/icon_256.png" "$(ICONSET_DIR)/icon_256 1.png"
	@cp "$(ICON_DIR)/icon_512.png" "$(ICONSET_DIR)/icon_512.png"
	@cp "$(ICON_DIR)/icon_512.png" "$(ICONSET_DIR)/icon_512 1.png"
	@cp "$(ICON_DIR)/icon_1024.png" "$(ICONSET_DIR)/icon_1024.png"
	@echo "  ✓ Copied all icon sizes to $(ICONSET_DIR)"
	@echo ""
	@echo "✅ Icon generation complete!"
	@echo ""
	@echo "Generated files in $(ICON_DIR)/:"
	@ls -lh "$(ICON_DIR)"/icon_*.png 2>/dev/null | awk '{print "  " $$9 " (" $$5 ")"}'

# ─────────────────────────────────────────────────────────────────────────
# Sparkle updates
# ─────────────────────────────────────────────────────────────────────────

# One-time setup. generate_keys creates the key pair in the login Keychain, or
# reuses the one already there. The private key is exported straight into .env
# without being printed; the public key goes into Info.plist, which is
# committed, since every build needs it to verify updates. Keep a copy of the
# private key in a password manager: losing it means existing installs can no
# longer accept updates.
sparkle-keys:
	@if [ -z "$(SPARKLE_BIN)" ]; then \
		echo "❌ Sparkle's tools were not found. Build the app once so Xcode fetches the package."; exit 1; \
	fi
	@if grep -qs '^SPARKLE_PRIVATE_KEY=.' .env; then \
		echo "❌ .env already has SPARKLE_PRIVATE_KEY. Remove that line first if you mean to replace it."; exit 1; \
	fi
	@"$(SPARKLE_BIN)/generate_keys" >/dev/null
	@set -e; \
		DIR=$$(mktemp -d -t sparkle-key); \
		trap 'rm -rf "$$DIR" .env.tmp' EXIT; \
		"$(SPARKLE_BIN)/generate_keys" -x "$$DIR/key" >/dev/null; \
		test -s "$$DIR/key"; \
		touch .env; \
		{ grep -v '^SPARKLE_PRIVATE_KEY=' .env || true; \
		  printf 'SPARKLE_PRIVATE_KEY=%s\n' "$$(cat "$$DIR/key")"; } > .env.tmp; \
		chmod 600 .env.tmp; \
		mv .env.tmp .env
	@PUB=$$("$(SPARKLE_BIN)/generate_keys" -p); \
		/usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$(INFO_PLIST)" >/dev/null 2>&1; \
		/usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $$PUB" "$(INFO_PLIST)" && \
		echo "✅ Private key saved to .env (not committed). Copy it into your password manager." && \
		echo "✅ Public key $$PUB written to $(INFO_PLIST)."

# Add the release zip to the appcast and sign it. Run after the zip is uploaded
# to the GitHub release, since the appcast points at that download. Existing
# entries are kept: generate_appcast updates the appcast already in its folder.
release-appcast:
	@if [ -z "$(SPARKLE_BIN)" ]; then \
		echo "❌ Sparkle's tools were not found. Build the app once so Xcode fetches the package."; exit 1; \
	fi
	@if [ ! -f "$(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip" ]; then \
		echo "❌ $(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip not found. Run 'make release' first."; exit 1; \
	fi
	@if [ ! -f "$(RELEASE_NOTES)" ]; then \
		echo "❌ $(RELEASE_NOTES) not found. Write the release notes Sparkle shows in its update dialog."; exit 1; \
	fi
	@rm -rf "$(APPCAST_STAGING)" && mkdir -p "$(APPCAST_STAGING)" "$(dir $(APPCAST))"
	@# The published appcast lives on main. Start from it when this branch has
	@# no copy, so earlier releases stay in the feed.
	@if [ -f "$(APPCAST)" ]; then cp "$(APPCAST)" "$(APPCAST_STAGING)/appcast.xml"; \
	elif git show origin/main:$(APPCAST) > "$(APPCAST_STAGING)/appcast.xml" 2>/dev/null; then \
		echo "ℹ️  Starting from origin/main's $(APPCAST)."; \
	else rm -f "$(APPCAST_STAGING)/appcast.xml"; fi
	@cp "$(RELEASE_DIR)/$(RELEASE_ZIP_NAME).zip" "$(APPCAST_STAGING)/"
	@cp "$(RELEASE_NOTES)" "$(APPCAST_STAGING)/$(RELEASE_ZIP_NAME).html"
	@if [ -n "$$SPARKLE_PRIVATE_KEY" ]; then \
		printf '%s' "$$SPARKLE_PRIVATE_KEY" | "$(SPARKLE_BIN)/generate_appcast" --ed-key-file - \
			--download-url-prefix "$(RELEASES_URL)/v$(RELEASE_VERSION)$(RELEASE_SUFFIX)/" \
			--embed-release-notes --full-release-notes-url "$(RELEASE_PAGE_URL)" --link "$(RELEASE_PAGE_URL)" \
			"$(APPCAST_STAGING)"; \
	else \
		echo "ℹ️  SPARKLE_PRIVATE_KEY is not set in .env; using the key in the login Keychain."; \
		"$(SPARKLE_BIN)/generate_appcast" \
			--download-url-prefix "$(RELEASES_URL)/v$(RELEASE_VERSION)$(RELEASE_SUFFIX)/" \
			--embed-release-notes --full-release-notes-url "$(RELEASE_PAGE_URL)" --link "$(RELEASE_PAGE_URL)" \
			"$(APPCAST_STAGING)"; \
	fi
	@cp "$(APPCAST_STAGING)/appcast.xml" "$(APPCAST)"
	@echo "✅ Updated $(APPCAST). Commit it to main; GitHub Pages serves it to the app."

# Every resolved package's license (and Apache NOTICE file) bundled, current
# and listed on the license screen. Compares text against the package
# sources when a build has fetched them; CI runs it after its Debug build.
check-licenses:
	@python3 scripts/check-licenses.py
