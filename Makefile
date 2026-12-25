CXX       := clang++
CXXFLAGS  := -std=c++20 -O3 -Wall -Wextra -Wno-deprecated-declarations -pthread
OBJCXXFLAGS := $(CXXFLAGS) -fobjc-arc

FRAMEWORKS_CORE := -framework Foundation -framework AudioToolbox -framework CoreAudio
FRAMEWORKS_APP  := $(FRAMEWORKS_CORE) -framework Cocoa -framework QuartzCore -framework UniformTypeIdentifiers

BUILD_DIR := build
OBJ_DIR   := $(BUILD_DIR)/obj
APP_DIR   := $(BUILD_DIR)/AuraMaster.app
APP_BIN   := $(APP_DIR)/Contents/MacOS/AuraMaster
TEST_BIN  := $(BUILD_DIR)/test_dsp

DSP_SRCS := \
	src/dsp/fft.cpp \
	src/dsp/biquad.cpp \
	src/dsp/analyzer.cpp \
	src/dsp/processor.cpp \
	src/dsp/assistant.cpp \
	src/dsp/stems.cpp \
	src/session/session.cpp

AUDIO_MM_SRCS := \
	src/audio/audio_io.mm \
	src/audio/player.mm

UI_MM_SRCS := \
	src/ui/controls.mm \
	src/ui/tonal_chart.mm \
	src/ui/meters_panel.mm \
	src/ui/module_rack.mm \
	src/ui/stem_mixer.mm \
	src/ui/transport_bar.mm \
	src/ui/export_sheet.mm \
	src/ui/main.mm

DSP_OBJS      := $(patsubst src/%.cpp,$(OBJ_DIR)/%.o,$(DSP_SRCS))
AUDIO_MM_OBJS := $(patsubst src/%.mm,$(OBJ_DIR)/%.o,$(AUDIO_MM_SRCS))
UI_MM_OBJS    := $(patsubst src/%.mm,$(OBJ_DIR)/%.o,$(UI_MM_SRCS))

.PHONY: all app run test clean

all: app

$(OBJ_DIR)/%.o: src/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(OBJ_DIR)/%.o: src/%.mm
	@mkdir -p $(dir $@)
	$(CXX) $(OBJCXXFLAGS) -c $< -o $@

app: $(APP_BIN)

$(APP_BIN): $(DSP_OBJS) $(AUDIO_MM_OBJS) $(UI_MM_OBJS)
	@mkdir -p $(APP_DIR)/Contents/MacOS $(APP_DIR)/Contents/Resources
	$(CXX) $(OBJCXXFLAGS) $^ -o $@ $(FRAMEWORKS_APP)
	@cp assets/icon.png $(APP_DIR)/Contents/Resources/icon.png 2>/dev/null || true
	@printf '%s\n' \
		'<?xml version="1.0" encoding="UTF-8"?>' \
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
		'<plist version="1.0"><dict>' \
		'<key>CFBundleName</key><string>AuraMaster</string>' \
		'<key>CFBundleDisplayName</key><string>AuraMaster</string>' \
		'<key>CFBundleIdentifier</key><string>com.auramaster.studio</string>' \
		'<key>CFBundleVersion</key><string>2.0.0</string>' \
		'<key>CFBundleShortVersionString</key><string>2.0.0</string>' \
		'<key>CFBundleExecutable</key><string>AuraMaster</string>' \
		'<key>CFBundlePackageType</key><string>APPL</string>' \
		'<key>NSHighResolutionCapable</key><true/>' \
		'<key>NSRequiresAquaSystemAppearance</key><false/>' \
		'</dict></plist>' > $(APP_DIR)/Contents/Info.plist
	@echo "Built native macOS bundle: $(APP_DIR)"

$(TEST_BIN): $(DSP_OBJS) $(OBJ_DIR)/audio/audio_io.o tests/test_dsp.cpp
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) $(DSP_OBJS) $(OBJ_DIR)/audio/audio_io.o tests/test_dsp.cpp -o $@ $(FRAMEWORKS_CORE)

test: $(TEST_BIN)
	./$(TEST_BIN)

run: app
	open $(APP_DIR)

clean:
	rm -rf $(BUILD_DIR)
