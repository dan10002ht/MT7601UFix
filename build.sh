#!/bin/bash
#
# Build MT7601UFix.kext and "MT Wi-Fi.app" (x86_64) without Xcode.
#
#   ./build.sh          build/ + dist/MT7601UFix-<version>.zip
#   ./build.sh clean    remove build/ and dist/ (deps/ is kept)
#
# Requirements: Xcode Command Line Tools (clang, swiftc, macOS SDK), git.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

NAME=MT7601UFix
BUNDLE_ID=io.github.dan10002ht.MT7601UFix
APP_ID=io.github.dan10002ht.MTWiFiMenu
VERSION="$(tr -d '[:space:]' < VERSION)"
MACKERNELSDK_COMMIT=3f750085caa17ec3a7880f11c11bf4f48cd6a164

DEPS="$ROOT/deps"; BUILD="$ROOT/build"; DIST="$ROOT/dist"

if [[ "${1:-}" == "clean" ]]; then rm -rf "$BUILD" "$DIST"; echo "cleaned"; exit 0; fi

# --- dependencies -----------------------------------------------------------
mkdir -p "$DEPS"
KSDK="$DEPS/MacKernelSDK"
if [[ "$(git -C "$KSDK" rev-parse HEAD 2>/dev/null || true)" != "$MACKERNELSDK_COMMIT" ]]; then
	echo "==> fetching MacKernelSDK @ ${MACKERNELSDK_COMMIT:0:7}"
	rm -rf "$KSDK"; git init -q "$KSDK"
	git -C "$KSDK" fetch -q --depth 1 https://github.com/acidanthera/MacKernelSDK.git "$MACKERNELSDK_COMMIT"
	git -C "$KSDK" checkout -q FETCH_HEAD
fi

rm -rf "$BUILD"; mkdir -p "$BUILD/obj"

# --- kext -------------------------------------------------------------------
SDK="$(xcrun --sdk macosx --show-sdk-path)"
CLANG_RT="$(clang -print-resource-dir)/lib/darwin/libclang_rt.cc_kext.a"
[[ -f "$CLANG_RT" ]] || { echo "error: $CLANG_RT not found" >&2; exit 1; }
TARGET=(-target x86_64-apple-macos12.0 -isysroot "$SDK")
COMMON=("${TARGET[@]}" -nostdinc -I"$KSDK/Headers"
	-mkernel -fapple-kext -fno-builtin -fno-common -fno-stack-protector -O2 -Wall
	-DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
	-DBUNDLE_ID="$BUNDLE_ID" -DMODULE_VERSION="\"$VERSION\"")

echo "==> compiling $NAME.kext $VERSION"
clang++ "${COMMON[@]}" -std=c++17 -fno-rtti -fno-exceptions -c kext/src/MT7601UFix.cpp -o "$BUILD/obj/fix.o"
clang   "${COMMON[@]}" -c kext/src/kmod_info.c -o "$BUILD/obj/kmod_info.o" 2>&1 | grep -v 'fapple-kext' || true
KEXT="$BUILD/$NAME.kext"
mkdir -p "$KEXT/Contents/MacOS"
clang++ "${TARGET[@]}" -nostdlib -Xlinker -kext -Xlinker -export_dynamic \
	"$BUILD"/obj/*.o -L"$KSDK/Library/x86_64" -lkmod "$CLANG_RT" -o "$KEXT/Contents/MacOS/$NAME"
sed -e "s/@BUNDLE_ID@/$BUNDLE_ID/g" -e "s/@VERSION@/$VERSION/g" kext/Resources/Info.plist > "$KEXT/Contents/Info.plist"
plutil -lint -s "$KEXT/Contents/Info.plist"
file "$KEXT/Contents/MacOS/$NAME" | grep -q 'kext bundle x86_64' || { echo "error: not an x86_64 kext" >&2; exit 1; }
strings -a "$KEXT/Contents/MacOS/$NAME" | grep -qx "$BUNDLE_ID" || { echo "error: kmod_info bundle id mismatch" >&2; exit 1; }

# --- app --------------------------------------------------------------------
echo "==> compiling MT Wi-Fi.app $VERSION"
APP="$BUILD/MT Wi-Fi.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -target x86_64-apple-macos13.0 -import-objc-header app/Sources/rtwifi.h \
	app/Sources/main.swift app/Sources/rtwifi.c -framework IOKit -framework Security -framework AppKit \
	-o "$APP/Contents/MacOS/MTWiFiMenu"
sed -e "s/@APP_ID@/$APP_ID/g" -e "s/@VERSION@/$VERSION/g" app/Info.plist > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

# --- package ----------------------------------------------------------------
mkdir -p "$DIST"
ZIP="$DIST/$NAME-$VERSION.zip"; rm -f "$ZIP"
STAGE="$BUILD/stage/$NAME-$VERSION"; mkdir -p "$STAGE"
cp -R "$KEXT" "$APP" "$STAGE/"
cp app/io.github.dan10002ht.MTWiFiMenu.plist README.md LICENSE "$STAGE/"
( cd "$BUILD/stage" && ditto -c -k --keepParent --norsrc "$NAME-$VERSION" "$ZIP" )
( cd "$DIST" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256" )
echo "==> done: $KEXT, $APP, $ZIP"
