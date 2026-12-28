#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="LumiShot"
DEFAULT_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION" 2>/dev/null || echo "1.5.0")"
APP_VERSION="${APP_VERSION:-$DEFAULT_VERSION}"
BUILD_NUMBER="$(git -C "$ROOT_DIR" rev-list --count HEAD 2>/dev/null || echo "1")"
BUNDLE_ID="com.pikecode.LumiShot"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

UNIVERSAL=false
CREATE_DMG=false
INSTALL_APP=false

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
    --dmg)       CREATE_DMG=true ;;
    --install)   INSTALL_APP=true ;;
    -h|--help)
      echo "Usage: $0 [--universal] [--dmg] [--install]"
      echo "  --universal  Build Universal Binary (Apple Silicon arm64 + Intel x86_64)"
      echo "  --dmg        Create distributable .dmg disk image in dist/"
      echo "  --install    Install LumiShot.app to /Applications/"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

cd "$ROOT_DIR"
mkdir -p "$DIST_DIR"

if [[ "$UNIVERSAL" == "true" ]]; then
  echo "==> Building $APP_NAME Universal Binary (arm64 + x86_64)..."
  swift build -c release --product "$APP_NAME" --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$APP_NAME"
  ARCH_SUFFIX="universal"
else
  echo "==> Building $APP_NAME (native release)..."
  swift build -c release --product "$APP_NAME"
  BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
  ARCH_SUFFIX="$(uname -m)"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

# Generate .icns icon
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

# Write Info.plist
cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION%%-*}</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>LumiShot 需要屏幕录制权限以实现截图、滚动长截图与录屏功能。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>LumiShot 需要麦克风权限以便在录屏时同时录制解说声音。</string>
</dict>
</plist>
EOF

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
AUTO_SELECTED_IDENTITY=false
if [[ -z "$SIGN_IDENTITY" ]]; then
  AUTO_SELECTED_IDENTITY=true
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if [[ "$CREATE_DMG" == "true" ]]; then
    # For distributable DMGs, only auto-select a Developer ID certificate; avoid personal Apple Development certs
    SIGN_IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk -F'"' '/Developer ID Application/ {print $2; exit}' || true)"
  else
    for pattern in "Developer ID Application" "LumiShot Local Dev" "Apple Development"; do
      SIGN_IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk -F'"' -v pat="$pattern" '$0 ~ pat {print $2; exit}' || true)"
      [[ -n "$SIGN_IDENTITY" ]] && break
    done
  fi
fi

if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
  echo "==> Code signing with identity: $SIGN_IDENTITY"
  codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE" 2>/dev/null \
    || codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  if [[ "$AUTO_SELECTED_IDENTITY" == "true" ]]; then
    ASSESS_OUT="$(spctl --assess --type execute --verbose=4 "$APP_BUNDLE" 2>&1 || true)"
    if [[ "$ASSESS_OUT" == *"CSSMERR_TP_CERT_REVOKED"* || "$ASSESS_OUT" == *"CSSMERR_TP_CERT_EXPIRED"* ]]; then
      echo "==> Warning: Auto-selected certificate is revoked or expired; falling back to ad-hoc signing..."
      codesign --force --deep --sign - "$APP_BUNDLE"
    fi
  fi
else
  echo "==> Ad-hoc code signing..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
echo "==> Designated requirement:"
codesign -dr - "$APP_BUNDLE" 2>&1 || true
echo "==> Binary architectures:"
lipo -info "$MACOS_DIR/$APP_NAME"

if [[ "$CREATE_DMG" == "true" ]]; then
  DMG_STAGE="$DIST_DIR/dmg_stage"
  DMG_PATH="$DIST_DIR/${APP_NAME}-${APP_VERSION}-${ARCH_SUFFIX}.dmg"
  echo "==> Creating DMG image: $DMG_PATH..."
  rm -rf "$DMG_STAGE" "$DMG_PATH"
  mkdir -p "$DMG_STAGE"
  cp -R "$APP_BUNDLE" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"

  cat > "$DMG_STAGE/安装说明.txt" <<'TXT'
LumiShot 安装说明
================

1. 将 LumiShot.app 拖入右侧的 Applications（应用程序）文件夹。
2. 首次打开前请核对来源和 SHA-256 校验值。若提示已损坏，请停止安装，重新下载或从源码构建。
3. 打开后点击顶部菜单栏的相机图标，或直接按 Option + A (⌥A) 即可截图！
4. 首次截图/录屏时，请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中勾选 LumiShot。
TXT

  for attempt in 1 2 3; do
    if hdiutil create \
      -volname "$APP_NAME $APP_VERSION" \
      -srcfolder "$DMG_STAGE" \
      -ov -format UDZO \
      "$DMG_PATH"; then
      break
    fi
    echo "hdiutil attempt $attempt failed, retrying in 3s..."
    sleep 3
    if [[ "$attempt" == "3" ]]; then
      echo "Error: hdiutil failed after 3 attempts" >&2
      exit 1
    fi
  done
  rm -rf "$DMG_STAGE"
  shasum -a 256 "$DMG_PATH" | awk '{print $1 "  " "'"$(basename "$DMG_PATH")"'"}' > "${DMG_PATH}.sha256"
  (cd "$DIST_DIR" && shasum -a 256 -c "$(basename "$DMG_PATH").sha256")
  echo "==> DMG ready: $DMG_PATH"
  echo "==> SHA256 ready: ${DMG_PATH}.sha256"
fi

if [[ "$INSTALL_APP" == "true" ]]; then
  echo "==> Installing to /Applications/$APP_NAME.app..."
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
  echo "==> Installed to /Applications/$APP_NAME.app"
fi

echo "==> All done!"
