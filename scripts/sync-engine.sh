#!/usr/bin/env bash
# Builds and syncs Adam's Studio's standalone open-source Draw Things engines
# (`gRPCServerCLI` + `draw-things-cli`) from https://github.com/drawthingsai/draw-things-community
#
# Usage:
#   ./scripts/sync-engine.sh            # Build tested pinned upstream commit (recommended)
#   ./scripts/sync-engine.sh --latest   # Pull latest upstream main, refresh wire schemas & rebuild
#   ./scripts/sync-engine.sh --check    # Compare pinned, local, and upstream HEAD commits
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
UPSTREAM_REPO="https://github.com/drawthingsai/draw-things-community.git"
PINNED_UPSTREAM_COMMIT="770ec609685d437acaec1df8bd3b7d803fd5ffd7"
CHECKOUT_DIR="$ROOT_DIR/.engine-src/draw-things-community"
OUT_DIR="$ROOT_DIR/dist/Engine"
MANIFEST_PATH="$OUT_DIR/engine-manifest.json"
APP_SUPPORT_MANIFEST="$HOME/Library/Application Support/Atelier/engine-manifest.json"

MODE="${1:---pinned}"

if [[ "$MODE" == "--check" ]]; then
  echo "==> Checking upstream $UPSTREAM_REPO..."
  REMOTE_HEAD="$(git ls-remote "$UPSTREAM_REPO" HEAD | awk '{print $1}')"
  LOCAL_COMMIT="none"
  if [[ -f "$MANIFEST_PATH" ]]; then
    LOCAL_COMMIT="$(python3 -c "import json; print(json.load(open('$MANIFEST_PATH')).get('upstreamCommit','none'))")"
  fi
  echo "Pinned commit : $PINNED_UPSTREAM_COMMIT"
  echo "Local synced  : $LOCAL_COMMIT"
  echo "Upstream HEAD : $REMOTE_HEAD"
  if [[ "$REMOTE_HEAD" == "$LOCAL_COMMIT" ]]; then
    echo "Status: Up to date with upstream HEAD!"
  elif [[ "$PINNED_UPSTREAM_COMMIT" == "$LOCAL_COMMIT" ]]; then
    echo "Status: Matches pinned tested commit (upstream has newer commits; run ./scripts/sync-engine.sh --latest to test updating)."
  else
    echo "Status: Engine not built or out of date. Run ./scripts/sync-engine.sh to build pinned commit."
  fi
  exit 0
fi

mkdir -p "$(dirname "$CHECKOUT_DIR")" "$OUT_DIR" "$(dirname "$APP_SUPPORT_MANIFEST")"

if [[ "$MODE" == "--latest" ]]; then
  if [[ -d "$CHECKOUT_DIR/.git" ]]; then
    echo "==> Pulling latest draw-things-community (origin/main)..."
    git -C "$CHECKOUT_DIR" fetch --depth 1 origin main
    git -C "$CHECKOUT_DIR" reset --hard origin/main
  else
    echo "==> Cloning draw-things-community (latest shallow)..."
    git clone --depth 1 "$UPSTREAM_REPO" "$CHECKOUT_DIR"
  fi
elif [[ "$MODE" == "--pinned" || "$MODE" == "--sync" ]]; then
  echo "==> Syncing draw-things-community to tested pinned commit $PINNED_UPSTREAM_COMMIT..."
  if [[ ! -d "$CHECKOUT_DIR/.git" ]]; then
    git init "$CHECKOUT_DIR"
    git -C "$CHECKOUT_DIR" remote add origin "$UPSTREAM_REPO"
  fi
  git -C "$CHECKOUT_DIR" fetch --depth 1 origin "$PINNED_UPSTREAM_COMMIT"
  git -C "$CHECKOUT_DIR" checkout --force FETCH_HEAD
else
  echo "Unknown option: $MODE"
  echo "Usage: $0 [--pinned | --latest | --check]"
  exit 1
fi

COMMIT="$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
SYNCED_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

if [[ "$MODE" == "--latest" ]]; then
  echo "==> Refreshing upstream gRPC/FlatBuffer wire schemas..."
  mkdir -p "$ROOT_DIR/Sources/DrawThingsWire"
  cp "$CHECKOUT_DIR/Libraries/GRPC/Models/Sources/imageService/imageService.pb.swift" "$ROOT_DIR/Sources/DrawThingsWire/"
  cp "$CHECKOUT_DIR/Libraries/GRPC/Models/Sources/imageService/imageService.grpc.swift" "$ROOT_DIR/Sources/DrawThingsWire/"
  cp "$CHECKOUT_DIR/Libraries/DataModels/PreGeneratedSPM/config_generated.swift" "$ROOT_DIR/Sources/DrawThingsWire/"
fi

echo "==> Building standalone gRPCServerCLI + draw-things-cli from commit $COMMIT..."
cd "$CHECKOUT_DIR"
swift build -c release --product gRPCServerCLI
swift build -c release --product draw-things-cli

BIN_DIR="$(swift build -c release --show-bin-path)"
cp "$BIN_DIR/gRPCServerCLI" "$OUT_DIR/gRPCServerCLI"
chmod +x "$OUT_DIR/gRPCServerCLI"
cp "$BIN_DIR/draw-things-cli" "$OUT_DIR/draw-things-cli"
chmod +x "$OUT_DIR/draw-things-cli"

cat > "$MANIFEST_PATH" <<EOF
{
  "repository": "$UPSTREAM_REPO",
  "upstreamCommit": "$COMMIT",
  "syncedAt": "$SYNCED_AT",
  "binaryPath": "$OUT_DIR/gRPCServerCLI",
  "cliBinaryPath": "$OUT_DIR/draw-things-cli"
}
EOF
cp "$MANIFEST_PATH" "$APP_SUPPORT_MANIFEST"

echo "==> Verifying rebuilt binaries..."
"$OUT_DIR/gRPCServerCLI" --help | head -n 5
"$OUT_DIR/draw-things-cli" --version
echo "==> Done! Re-run ./scripts/build-app.sh to bundle into Adam's Studio.app."
