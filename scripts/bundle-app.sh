#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_CONFIG="release"
SKIP_BUILD=0

for arg in "$@"; do
  case "$arg" in
    --debug)
      BUILD_CONFIG="debug"
      ;;
    --release)
      BUILD_CONFIG="release"
      ;;
    --skip-build)
      SKIP_BUILD=1
      ;;
    -h|--help)
      echo "Usage: $0 [--debug|--release] [--skip-build]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

cd "$ROOT_DIR"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  echo "[bundle-app] Building SwiftPM targets ($BUILD_CONFIG)..."
  if [[ "$BUILD_CONFIG" == "release" ]]; then
    # Avoid embedding the build machine's checkout path in a shared binary.
    swift build -c release -Xswiftc -gnone -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=/AlwaysDive"
  else
    swift build -c debug
  fi
fi

BIN_DIR="$(swift build -c "$BUILD_CONFIG" --show-bin-path)"
DIST_DIR="$ROOT_DIR/dist"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo "26.0")"
mkdir -p "$DIST_DIR"

# Opt in to a specific signing identity. Local builds use ad hoc signing.
SIGN_IDENTITY="${ALWAYSDIVE_CODESIGN_IDENTITY:--}"

stamp_build_version() {
  local binary_path="$1"
  if command -v vtool >/dev/null 2>&1; then
    vtool -set-build-version macos 26.0 "$SDK_VERSION" -replace \
      -output "$binary_path" \
      "$binary_path"
  fi
  # Remove linker debug-map paths before signing a distributable binary.
  if [[ "$BUILD_CONFIG" == "release" ]]; then
    /usr/bin/strip -S "$binary_path"
  fi
}

sign_item() {
  local target_path="$1"
  local identifier="$2"
  codesign --force --sign "$SIGN_IDENTITY" --identifier "$identifier" "$target_path"
}

copy_notices() {
  local destination="$1/Contents/Resources"
  local file
  for file in LICENSE THIRD_PARTY_NOTICES.md; do
    if [[ -f "$ROOT_DIR/$file" ]]; then
      cp "$ROOT_DIR/$file" "$destination/$file"
    fi
  done
}

# 1. Assemble AlwaysDive.app
ALWAYSDIVE_APP="$DIST_DIR/AlwaysDive.app"
rm -rf "$ALWAYSDIVE_APP"
mkdir -p "$ALWAYSDIVE_APP/Contents/MacOS" "$ALWAYSDIVE_APP/Contents/Resources"

cp "$BIN_DIR/AlwaysDiveApp" "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDive"
chmod +x "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDive"
stamp_build_version "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDive"

if [[ -f "$BIN_DIR/AlwaysDiveCLI" ]]; then
  cp "$BIN_DIR/AlwaysDiveCLI" "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDiveCLI"
  chmod +x "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDiveCLI"
  stamp_build_version "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDiveCLI"
  sign_item "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDiveCLI" "com.alwaysdive.cli"

  rm -f "$DIST_DIR/AlwaysDiveCLI"
  cp "$ALWAYSDIVE_APP/Contents/MacOS/AlwaysDiveCLI" "$DIST_DIR/AlwaysDiveCLI"
  chmod +x "$DIST_DIR/AlwaysDiveCLI"
  sign_item "$DIST_DIR/AlwaysDiveCLI" "com.alwaysdive.cli"
  codesign --verify --strict "$DIST_DIR/AlwaysDiveCLI"
fi

# Bundle local-asr Python source package if present (excluding .venv, tests, and caches)
if [[ -d "$ROOT_DIR/runtime/local-asr" ]]; then
  LOCAL_ASR_DEST="$ALWAYSDIVE_APP/Contents/Resources/local-asr"
  mkdir -p "$LOCAL_ASR_DEST"
  for item in pyproject.toml uv.lock server.py README.md; do
    if [[ -f "$ROOT_DIR/runtime/local-asr/$item" ]]; then
      cp "$ROOT_DIR/runtime/local-asr/$item" "$LOCAL_ASR_DEST/$item"
    fi
  done
  if [[ -d "$ROOT_DIR/runtime/local-asr/alwaysdive_asr" ]]; then
    mkdir -p "$LOCAL_ASR_DEST/alwaysdive_asr"
    find "$ROOT_DIR/runtime/local-asr/alwaysdive_asr" -maxdepth 2 -type f -name '*.py' -print0 | while IFS= read -r -d '' pyfile; do
      rel="${pyfile#"$ROOT_DIR/runtime/local-asr/alwaysdive_asr/"}"
      mkdir -p "$LOCAL_ASR_DEST/alwaysdive_asr/$(dirname "$rel")"
      cp "$pyfile" "$LOCAL_ASR_DEST/alwaysdive_asr/$rel"
    done
  fi
fi

cat > "$ALWAYSDIVE_APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>AlwaysDive</string>
  <key>CFBundleExecutable</key>
  <string>AlwaysDive</string>
  <key>CFBundleIdentifier</key>
  <string>com.alwaysdive.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>AlwaysDive</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.14</string>
  <key>CFBundleVersion</key>
  <string>16</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>AlwaysDive listens locally to detect when you intend to invoke Skydive without keeping Skydive open continuously.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>AlwaysDive may reopen Skydive when waking the desktop assistant.</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

copy_notices "$ALWAYSDIVE_APP"
plutil -lint "$ALWAYSDIVE_APP/Contents/Info.plist" >/dev/null
sign_item "$ALWAYSDIVE_APP" "com.alwaysdive.app"
codesign --verify --deep --strict "$ALWAYSDIVE_APP"
echo "[bundle-app] Built and signed $ALWAYSDIVE_APP"

# 2. Assemble MockSkydive.app
MOCK_APP="$DIST_DIR/MockSkydive.app"
rm -rf "$MOCK_APP"
mkdir -p "$MOCK_APP/Contents/MacOS" "$MOCK_APP/Contents/Resources"

cp "$BIN_DIR/MockSkydiveApp" "$MOCK_APP/Contents/MacOS/MockSkydive"
chmod +x "$MOCK_APP/Contents/MacOS/MockSkydive"
stamp_build_version "$MOCK_APP/Contents/MacOS/MockSkydive"

cat > "$MOCK_APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>MockSkydive</string>
  <key>CFBundleExecutable</key>
  <string>MockSkydive</string>
  <key>CFBundleIdentifier</key>
  <string>com.alwaysdive.mockskydive</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MockSkydive</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.14</string>
  <key>CFBundleVersion</key>
  <string>16</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

copy_notices "$MOCK_APP"
plutil -lint "$MOCK_APP/Contents/Info.plist" >/dev/null
sign_item "$MOCK_APP" "com.alwaysdive.mockskydive"
codesign --verify --deep --strict "$MOCK_APP"
echo "[bundle-app] Built and signed $MOCK_APP"

echo "[bundle-app] All bundles ready in $DIST_DIR"
