#!/bin/bash
# Runs a build on an iOS Simulator, without rebuilding base/ for it: the arm64
# device libraries are retagged for the simulator, and only the launcher is
# compiled. Takes the bundle from a Release archive, the Lua from the repo.
#
#   platform/ios/run-simulator.sh <simulator-udid> [archive]
#
# Simulator's Metal driver crashes on SDL's texture updates, so this uses
# OpenGL ES. Rendering is not representative, input and layout are.
set -euo pipefail
cd "$(dirname "$0")/../.."

DEVICE="${1:?usage: $0 <simulator-udid> [archive]}"
ARCHIVE="${2:-$(ls -td build/KOReader-*.xcarchive | head -1)}"
WORK=build/simulator
BUILD_DIR=base/build/arm64-apple-ios14.0
STAGING=koreader-ios-arm64-apple-ios14.0/koreader
BUNDLE_ID=com.bparker2003.koreaderios
SDK_PATH="$(xcrun --sdk iphonesimulator --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk iphonesimulator --show-sdk-version)"

rm -rf "${WORK}"
mkdir -p "${WORK}/libs"
APP="${WORK}/KOReader.app"
cp -R "${ARCHIVE}/Products/Applications/KOReader.app" "${APP}"
# The widget is built for devices only.
rm -rf "${APP}/PlugIns"
rm -rf "${APP}/_CodeSignature" "${APP}/embedded.mobileprovision" "${APP}/KOReader"
rsync -aL \
    --exclude '/koreader' --exclude '/libs' --exclude '/luajit' --exclude '/sdcv' \
    --exclude '*.dSYM' --exclude 'cache' --exclude 'history' --exclude 'screenshots' \
    --exclude 'spec' --exclude 'tools' --exclude '*.po' --exclude '*.pot' --exclude '/resources/fonts' \
    "${STAGING}/" "${APP}/app/"
rsync -a platform/ios/fonts/ "${APP}/app/fonts/"

platform/ios/write-git-rev.sh . "${APP}/app"
platform/ios/precompile-lua.sh "${APP}/app"

for entry in libluajit.dylib:luajit libSDL3.0.dylib:SDL3 libkoreader-monolibtic.dylib:koreader-monolibtic; do
    dylib="${entry%%:*}"
    name="${entry##*:}"
    xcrun vtool -set-build-version iossim 15.0 "${SDK_VERSION}" -replace \
        -output "${WORK}/libs/${dylib}" "${BUILD_DIR}/libs/${dylib}" >/dev/null
    binary="${APP}/Frameworks/${name}.framework/${name}"
    cp "${WORK}/libs/${dylib}" "${binary}"
    install_name_tool -id "@rpath/${name}.framework/${name}" \
        -change @rpath/libluajit.dylib @rpath/luajit.framework/luajit "${binary}" 2>/dev/null
done
ln -sf libSDL3.0.dylib "${WORK}/libs/libSDL3.dylib"

mkdir -p "${WORK}/obj"
# What Xcode does for Siri and Shortcuts: gather the App Intents, then describe
# them in Metadata.appintents (below).
cat > "${WORK}/obj/protocols.json" <<'JSON'
["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","OpenIntent","IndexedEntity","EntityStringQuery"]
JSON
xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios18.0-simulator -sdk "${SDK_PATH}" \
    -parse-as-library -wmo -Onone -g -module-name KOReader \
    -import-objc-header platform/ios/KOReader-Bridging-Header.h -I "${BUILD_DIR}/staging/include" \
    -emit-const-values-path "${WORK}/obj/swift.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "${WORK}/obj/protocols.json" \
    -c platform/ios/*.swift platform/ios/widget/WidgetShelf.swift -o "${WORK}/obj/swift.o"
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -isysroot "${SDK_PATH}" \
    -fobjc-arc -O1 -g -L "${SDK_PATH}/usr/lib/swift" \
    -I "${BUILD_DIR}/staging/include" -I "${BUILD_DIR}/staging/include/luajit-2.1" \
    -L "${WORK}/libs" -lluajit -lSDL3 -lbz2 \
    -framework AVFoundation -framework Foundation -framework SwiftUI -framework MediaPlayer -framework UIKit -framework CoreFoundation \
    -framework CoreGraphics -framework CoreLocation -framework CoreText -framework UniformTypeIdentifiers \
    -Wl,-headerpad_max_install_names -Wl,-rpath,@executable_path/Frameworks \
    -Wl,-sectcreate,__TEXT,__entitlements,platform/ios/widget/KOReaderWidgets.entitlements \
    -o "${APP}/KOReader" platform/ios/ios_*.m platform/ios/ios_exit.c "${WORK}/obj/swift.o"
install_name_tool \
    -change @rpath/libSDL3.0.dylib @rpath/SDL3.framework/SDL3 \
    -change @rpath/libluajit.dylib @rpath/luajit.framework/luajit "${APP}/KOReader"

TOOLCHAIN="$(dirname "$(dirname "$(dirname "$(xcrun -f swiftc)")")")"
ls "${PWD}"/platform/ios/*.swift "${PWD}/platform/ios/widget/WidgetShelf.swift" > "${WORK}/obj/sources.txt"
echo "${WORK}/obj/swift.swiftconstvalues" > "${WORK}/obj/constvalues.txt"
rm -rf "${APP}/Metadata.appintents"
xcrun appintentsmetadataprocessor --output "${APP}" --toolchain-dir "${TOOLCHAIN}" --module-name KOReader \
    --sdk-root "${SDK_PATH}" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
    --platform-family iOS --deployment-target 18.0 --target-triple arm64-apple-ios18.0-simulator \
    --source-file-list "${WORK}/obj/sources.txt" \
    --swift-const-vals-list "${WORK}/obj/constvalues.txt" --force 2>&1 | grep -E "error|warning" || true

plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "${APP}/Info.plist"
plutil -replace DTPlatformName -string iphonesimulator "${APP}/Info.plist"
for framework in "${APP}"/Frameworks/*.framework; do
    codesign -f -s - --timestamp=none "${framework}" 2>/dev/null
done
codesign -f -s - --timestamp=none "${APP}" 2>/dev/null

xcrun simctl boot "${DEVICE}" 2>/dev/null || true
xcrun simctl bootstatus "${DEVICE}" -b >/dev/null
xcrun simctl install "${DEVICE}" "${APP}"
SIMCTL_CHILD_SDL_RENDER_DRIVER=opengles2 xcrun simctl launch --terminate-running-process "${DEVICE}" "${BUNDLE_ID}"
