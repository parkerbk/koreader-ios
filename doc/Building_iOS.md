# Building KOReader for iOS / iPadOS

These instructions cover building KOReader as a sideloadable iOS / iPadOS
app from a macOS host. The build cross-compiles against the iOS SDK
shipped with Xcode.

For other targets, see [`Building_targets.md`](Building_targets.md). For
general macOS development setup (the emulator, common prereqs), see
[`Building.md`](Building.md).

## Prerequisites

### macOS + Xcode

You need the full **Xcode** install (App Store or
https://developer.apple.com/xcode/) — the Command-Line Tools alone don't
include the iOS SDK. After installing, run Xcode once to accept the
license, then verify:

```sh
xcrun --sdk iphoneos --show-sdk-path
```

Should print something like `/Applications/Xcode.app/.../iPhoneOS<version>.sdk`.

### Apple ID for sideloading

A free personal team works for personal builds (the resulting app
expires after 7 days; you re-sign by clicking Run again). A paid Apple
Developer Program membership ($99/year) gives you a 1-year cert and
unlocks iCloud Drive containers. You need an iPhone or iPad on iOS 18 or later.

### Homebrew packages

Install everything in one command:

```sh
brew install autoconf automake bash binutils cmake coreutils findutils \
    gettext gnu-getopt libtool make meson nasm ninja pkgconf sdl3 \
    util-linux wget xcodegen
```

Then put the GNU versions of `make`/`find`/`getopt`/`flock` ahead of the
BSD ones on PATH (KOReader's Makefiles need GNU make ≥ 4.1, GNU
`getopt`, GNU `find`, and `flock` from `util-linux`):

```sh
export PATH="$(brew --prefix)/opt/findutils/libexec/gnubin:$(brew --prefix)/opt/gnu-getopt/bin:$(brew --prefix)/opt/make/libexec/gnubin:$(brew --prefix)/opt/util-linux/bin:${PATH}"
```

Add that line to your shell profile (`~/.zshrc`, `~/.bash_profile`,
etc.) if you're going to be building often.

### Optional: macOS emulator build

If you build the macOS emulator first, the iOS build can reuse its host
LuaJIT to precompile the bundled `.lua` files to bytecode at build
time, knocking 30–50% off cold-launch time on the iOS device:

```sh
make TARGET=macos base
```

This is optional — the build skips precompile silently if no host
LuaJIT is around.

## Quick verification

There's a preflight script that checks for everything above and reports
any gaps in one pass. The build will run it automatically, but you can
run it standalone:

```sh
./platform/ios/check-prereqs.sh
```

If it prints `[check-prereqs] all required tools present`, you're set.
Otherwise it prints a single `brew install` command listing the missing
packages.

## Build

```sh
git clone --recurse-submodules https://github.com/parkerbk/koreader-ios.git
cd koreader-ios
platform/ios/build-sherpa.sh    # the Kokoro speech engine, only needed once
make TARGET=ios xcodeproj
```

The project uses this fork's team and app IDs, which won't work with your
Apple account. Change them before opening it:

1. In `platform/ios`, replace `com.bparker2003.koreaderios` everywhere with an
   ID of your own (the app, its widget, the app group and the iCloud container
   all use it).
2. Set `DEVELOPMENT_TEAM` in `platform/ios/project.yml` to your team.
3. With a free Apple account, remove the three iCloud entries from
   `platform/ios/KOReader.entitlements`. This is untested here.
4. Run `make TARGET=ios xcodeproj` again. `KOReader.xcodeproj` is made from
   `project.yml` and not kept in git, so change `project.yml`, not the project.

Then open `KOReader.xcodeproj`, plug in your iPhone or iPad, choose it from the
run-destination dropdown and hit ⌘R. The first build takes a while, since it
builds KOReader's libraries too.

The first launch on the device will require trusting your developer
profile in **Settings → General → VPN & Device Management** on the
phone.

## Headless / CI build

To validate the build without going through Xcode (e.g. as a CI smoke
test, or to verify changes compile before plugging in a device):

```sh
make TARGET=ios xcodeproj
xcodebuild -project KOReader.xcodeproj -scheme KOReader \
    -configuration Debug -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

The resulting `.app` bundle is under
`~/Library/Developer/Xcode/DerivedData/KOReader-*/Build/Products/Debug-iphoneos/KOReader.app`
and won't install on a device (no signing) but will pass structural
validation.

## What's actually built

- **One main exec** (`KOReader`) — the Objective-C and Swift files in
  `platform/ios`: SDL's start-up (`ios_loader.m`), file access, speech, and the
  SwiftUI screens around the page. Links `libluajit` and `libSDL3`. New files
  have to be listed in `platform/ios/project.yml`.
- **A widget extension** — Continue Reading, for the Home and Lock Screen.
- **One monolithic dylib** (`libkoreader-monolibtic.dylib`) — every
  thirdparty C/C++ library KOReader uses, statically linked into a
  single ~17 MiB shared library so iOS does one dyld load + signature
  check at launch instead of 30+.
- **`libluajit.dylib`** — separate so SDL3's iOS launcher can find its
  symbols at startup.
- **`libSDL3.0.dylib`** — separate, holds iOS-specific UIKit code.
- **`app/`** — the Lua frontend tree, all `.lua` files precompiled to
  bytecode (if a host LuaJIT was available).

## Limitations

- **No JIT.** iOS forbids writable and executable memory without a special
  entitlement, so LuaJIT runs as an interpreter. Heavy Lua work is slower than
  on macOS, and is done in small steps between frames.
- **No `fork()`.** `runInSubProcess` runs its work as a coroutine on the main
  thread, which pauses while iOS does its network requests
  (`frontend/device/sdl/iossubprocess.lua`).
- **No native code from plugins.** iOS only loads code signed with the app.
- **iCloud sync** needs a paid Apple Developer membership. Adding folders from
  Files (iCloud Drive, Dropbox and so on) works with a free account.

## Simulator

`platform/ios/run-simulator.sh <simulator-udid> [archive]` runs the app in the
simulator, on a Mac with Apple silicon. It takes the libraries from a Release
archive in `build/` (`KOReader-N.xcarchive`, as `testflight.sh` makes), retags them
for the simulator, and compiles only the app around them. It uses OpenGL ES,
because the simulator's Metal driver crashes. Input and layout are like on a
device, drawing and speed aren't.

## Troubleshooting

**`make: *** missing separator. Stop.`** or **`Recipe commences before first target`**

You're hitting macOS' BSD `make` (3.81) instead of GNU `make`. Run the
PATH export from the prereqs section above. Verify with `make --version`
— it should say `GNU Make 4.x` or higher.

**`Could not find Meson`** / **`meson: command not found`**

`brew install meson` (or use the full prereqs list above; meson is in
it).

**`flock: command not found`**

Provided by `util-linux`. Run `brew install util-linux` and add
`$(brew --prefix)/opt/util-linux/bin` to PATH (the export above does
this).

**`xcodegen: command not found`**

`brew install xcodegen`. It's in the full prereqs list above.

**`xcrun: error: SDK "iphoneos" cannot be located`**

You have only the Command-Line Tools, not Xcode. Install Xcode from the
App Store. Then `sudo xcode-select -s /Applications/Xcode.app`.

**Build succeeds but the app crashes on launch with a Lua error**

Likely a stale build artefact. Wipe the per-target build dir and rerun:

```sh
rm -rf base/build/arm64-apple-ios14.0
make TARGET=ios xcodeproj
```

**iOS warns about my dev profile when I tap the app icon**

Settings → General → VPN & Device Management → trust your developer
profile. iOS only asks once per device per Apple ID.

## Reporting build issues

If you hit a problem not covered above, open an issue at
https://github.com/parkerbk/koreader-ios/issues with:

- The output of `./platform/ios/check-prereqs.sh`
- Your macOS + Xcode versions (`sw_vers` + `xcodebuild -version`)
- The first error line from the build log
