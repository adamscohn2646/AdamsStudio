#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
BUNDLE_SIDECAR="${BUNDLE_SIDECAR:-1}"
GRPC_SERVER_SRC="${GRPC_SERVER_SRC:-$ROOT_DIR/dist/Engine/gRPCServerCLI}"
ENGINE_SRC="${ENGINE_SRC:-$ROOT_DIR/dist/Engine/draw-things-cli}"
APP_NAME="Adam's Studio"
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
LEGACY_APP_DIR="$ROOT_DIR/dist/Atelier.app"

echo "==> Building $APP_NAME ($CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG" --product Atelier

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/Atelier"

echo "==> Packaging $APP_DIR..."
rm -rf "$APP_DIR" "$LEGACY_APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources/Engine"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Atelier"
chmod +x "$APP_DIR/Contents/MacOS/Atelier"

if [[ -f "$ROOT_DIR/Assets/AppIcon.icns" ]]; then
  echo "==> Embedding AppIcon.icns..."
  cp "$ROOT_DIR/Assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

if [[ -f "$ROOT_DIR/Assets/AppLogo.png" ]]; then
  echo "==> Embedding AppLogo.png..."
  cp "$ROOT_DIR/Assets/AppLogo.png" "$APP_DIR/Contents/Resources/AppLogo.png"
fi

for bundle in "$BIN_DIR"/*.bundle; do
  if [[ -d "$bundle" ]]; then
    cp -R "$bundle" "$APP_DIR/Contents/Resources/"
  fi
done

if [[ "$BUNDLE_SIDECAR" == "1" ]]; then
  if [[ -x "$GRPC_SERVER_SRC" ]]; then
    echo "==> Bundling standalone open-source gRPCServerCLI from $GRPC_SERVER_SRC..."
    cp "$GRPC_SERVER_SRC" "$APP_DIR/Contents/Resources/Engine/gRPCServerCLI"
    chmod +x "$APP_DIR/Contents/Resources/Engine/gRPCServerCLI"
  else
    echo "==> Note: gRPCServerCLI not found at $GRPC_SERVER_SRC (run ./scripts/sync-engine.sh to build)."
  fi

  if [[ -x "$ENGINE_SRC" ]]; then
    echo "==> Bundling fallback draw-things-cli from $ENGINE_SRC..."
    cp "$ENGINE_SRC" "$APP_DIR/Contents/Resources/Engine/draw-things-cli"
    chmod +x "$APP_DIR/Contents/Resources/Engine/draw-things-cli"
  fi

  if [[ -f "$ROOT_DIR/dist/Engine/engine-manifest.json" ]]; then
    cp "$ROOT_DIR/dist/Engine/engine-manifest.json" "$APP_DIR/Contents/Resources/Engine/engine-manifest.json"
  fi
fi

cat > "$APP_DIR/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Adam's Studio</string>
    <key>CFBundleExecutable</key>
    <string>Atelier</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.atelier.imagestudio</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Adam's Studio</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.3</string>
    <key>CFBundleVersion</key>
    <string>7</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

echo "==> Built: $APP_DIR"
echo "Launch with: open \"$APP_DIR\""
