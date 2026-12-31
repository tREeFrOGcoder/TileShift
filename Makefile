SDK := $(shell /usr/bin/xcrun --show-sdk-path)
SWIFTC := /usr/bin/xcrun swiftc
CLANG := /usr/bin/xcrun clang
LIPO := /usr/bin/xcrun lipo
SIGN := /usr/bin/codesign
CACHE := build/module-cache
TARGET := apple-macosx14.0
FLAGS := -swift-version 5 -O -module-cache-path $(CACHE) -sdk $(SDK)
LIBS := -framework ScreenSaver -framework AppKit -framework QuartzCore -framework ImageIO -framework Vision -framework UniformTypeIdentifiers
SHARED := $(wildcard Sources/Shared/*.swift)
SRC := $(wildcard Sources/TileShiftSaver/*.swift) $(SHARED)
SAVER := build/TileShift.saver
BIN := $(SAVER)/Contents/MacOS/TileShift
HOST := build/TileShiftHost
HOST_SOURCE := $(wildcard Sources/TileShiftHost/*.swift) $(SHARED) Sources/TileShiftSaver/PhotoScanner.swift
APP := build/TileShift.app
APP_SIGNED := $(APP)/Contents/_CodeSignature/CodeResources

.PHONY: all tileshift host app preview test benchmark audit-check install source clean
all: tileshift host app
tileshift: $(BIN)
host: $(HOST)
app: $(APP_SIGNED)

build/tmp/saver-%: $(SRC) Makefile
	@mkdir -p build/tmp $(CACHE)
	$(SWIFTC) $(FLAGS) -parse-as-library -whole-module-optimization -emit-object \
		-target $*-$(TARGET) -module-name TileShift -o $@.o $(SRC)
	$(CLANG) -bundle -isysroot $(SDK) -target $*-$(TARGET) -L/usr/lib/swift \
		-Wl,-rpath,/usr/lib/swift $(LIBS) -o $@ $@.o

$(BIN): build/tmp/saver-arm64 build/tmp/saver-x86_64 Sources/TileShiftSaver/Info.plist
	@mkdir -p $(SAVER)/Contents/MacOS
	$(LIPO) -create $(filter build/tmp/%,$^) -output $@
	cp Sources/TileShiftSaver/Info.plist $(SAVER)/Contents/Info.plist
	$(SIGN) --force --sign - $(SAVER)

build/tmp/host-%: $(HOST_SOURCE) Makefile
	@mkdir -p build/tmp $(CACHE)
	$(SWIFTC) $(FLAGS) -target $*-$(TARGET) -module-name TileShiftStudio -o $@ $(HOST_SOURCE)

$(HOST): build/tmp/host-arm64 build/tmp/host-x86_64
	$(LIPO) -create $^ -output $@
	$(SIGN) --force --sign - $@

build/Art/TileShift.icns: Tools/Artwork/main.swift Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o build/Artwork $<
	build/Artwork build/Art
	/usr/bin/iconutil -c icns build/Art/TileShift.iconset -o $@

$(APP_SIGNED): $(HOST) $(BIN) Sources/TileShiftHost/Info.plist build/Art/TileShift.icns
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/PlugIns
	mkdir -p $(APP)/Contents/Resources
	cp build/Art/TileShift.icns $(APP)/Contents/Resources/
	/usr/bin/ditto build/Art/Demo $(APP)/Contents/Resources/Demo
	cp $(HOST) $(APP)/Contents/MacOS/
	cp Sources/TileShiftHost/Info.plist $(APP)/Contents/Info.plist
	/usr/bin/ditto $(SAVER) $(APP)/Contents/PlugIns/TileShift.saver
	$(SIGN) --force --sign - $(APP)

preview: app
	open $(APP)

build/TSChecks: Tests/main.swift Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o $@ $<

build/ServiceChecks: Tests/Services/main.swift $(SHARED) $(addprefix Sources/TileShiftSaver/,PhotoScanner.swift ImagePipeline.swift TileShiftConfig.swift) Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o $@ $(filter %.swift,$^)

build/LayoutChecks: Tests/Layout/main.swift $(addprefix Sources/TileShiftSaver/,PhotoScanner.swift LayoutChoreographer.swift) Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o $@ $(filter %.swift,$^)

build/LibraryTests: Tests/Library/main.swift $(SHARED) Sources/TileShiftHost/Albums.swift Sources/TileShiftSaver/PhotoScanner.swift Sources/TileShiftSaver/TileShiftConfig.swift Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o $@ $(filter %.swift,$^)

build/Profile: Tools/Profile/main.swift Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o $@ $<

build/DetailProbe: Tools/DetailProbe/main.swift $(addprefix Sources/TileShiftSaver/,PhotoScanner.swift ImagePipeline.swift) Makefile
	@mkdir -p $(CACHE)
	$(SWIFTC) $(FLAGS) -o $@ $(filter %.swift,$^)

test: all build/ServiceChecks build/LayoutChecks build/TSChecks build/LibraryTests build/Profile
	build/LibraryTests
	build/ServiceChecks
	build/LayoutChecks
	build/TSChecks "$(CURDIR)/$(SAVER)"
	$(HOST) --test

benchmark: all
	$(HOST) --benchmark

install: all
	/bin/bash scripts/install.sh

source:
	/usr/bin/python3 scripts/package.py

audit-check: test source build/DetailProbe
	@set -e; for binary in $(BIN) $(HOST) $(APP)/Contents/MacOS/TileShiftHost; do \
		arches="$$($(LIPO) -archs "$$binary")"; \
		echo "$$binary $$arches"; \
		for arch in arm64 x86_64; do echo "$$arches" | grep -qw "$$arch"; done; \
	done
	$(SIGN) --verify --deep --strict --all-architectures $(SAVER)
	$(SIGN) --verify --deep --strict --all-architectures $(APP)
	/bin/bash Tests/release.sh

clean:
	rm -rf build
