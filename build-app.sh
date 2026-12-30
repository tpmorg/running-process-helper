#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
APP="$ROOT/Localhost.app"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$ROOT/.build/module-cache"
CLANG_MODULE_CACHE_PATH="$ROOT/.build/module-cache" swiftc -module-cache-path "$ROOT/.build/module-cache" -swift-version 5 -O "$ROOT/MenuBarApp/LocalhostApp.swift" -o "$APP/Contents/MacOS/Localhost"
cp "$ROOT/MenuBarApp/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
printf 'Built %s\n' "$APP"
