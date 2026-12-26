# KOReader for iPhone and iPad

[KOReader](https://koreader.rocks) reads almost any e-book format and lets you adjust nearly everything about the page.
This is an iOS and iPadOS version of it, with a native library, reading controls, iCloud sync and read aloud built
around KOReader's own engine.

<p>
  <img src="platform/ios/screenshots/library.png" height="380" alt="The library's Home tab, with Continue Reading, today's reading goal and Next in Series">
  <img src="platform/ios/screenshots/reader.png" height="380" alt="Reading controls over a page of Romeo and Juliet on an iPhone Duo">
  <img src="platform/ios/screenshots/read-aloud.png" height="380" alt="Read aloud, with the current sentence marked on the page">
  <img src="platform/ios/screenshots/fonts.png" height="380" alt="Choosing a font, with the page behind changing to match">
</p>

It's an unofficial personal project, not made or supported by the KOReader team. It started from
[hezi/koreader-ios](https://github.com/hezi/koreader-ios), which first brought KOReader to iOS.

**There's no public download.** It isn't on the App Store, and TestFlight builds go to internal testers only. To use it,
[build it yourself](#build-it) with Xcode.

## What it does

### Library
- Home, Books, Shelves and Search tabs, with shelves by series, author, genre, collection and folder
- Continue Reading, and the next book in a series you're reading
- Daily Highlights: a few past highlights from all your books, once a day
- OPDS catalogs as shelves: browse, search and download from Project Gutenberg, Standard Ebooks or your own calibre
  Content server. Books that calibre put on the device get a shelf too
- Edit a book's title, author, series, genres, description or cover without changing its file
- Open books from Files, Mail, Safari or a share sheet, or add folders from iCloud Drive and other Files providers

### Reading
- Native controls for contents, search, bookmarks and highlights, with footnotes and Wikipedia in sheets
- All pages as a grid of thumbnails, by chapter, with your bookmarks and highlights marked
- Fonts, text size, margins, page backgrounds and text contrast in one Appearance sheet
- Literata and Atkinson Hyperlegible included, alongside iOS's fonts, and you can add your own
- Reading templates that set the colors and text weight for bright rooms, direct sun, long sessions or low light
- Automatic night mode that follows the device, sunset or set hours
- Swipes that follow your finger, with page curl, slide, fade or no animation, and page turns from a keyboard
- iPhone Duo support: the page adapts as you fold and unfold, with two columns on the inner screen in landscape

### Read aloud
- Reads with iOS's built-in voices, and marks each word on the page as it's spoken
- Optional Kokoro voices (English), downloaded in the app. These mark sentences, not words
- Keeps going with the screen locked, with Lock Screen controls
- Works with e-books such as EPUB, and with PDFs that have text (not scans)

### X-Ray and recaps
- Select a name to see who or what it is, using only the part of the book you've read
- Get the story so far, or a recap of earlier books in a series
- Works with e-books and with PDFs that have text
- Runs on Apple's on-device model, so the book's text stays on your device. Needs iOS 26 or later and Apple Intelligence.
  Answers can be wrong

### Sync, goals and more
- iCloud sync for books, reading position, highlights, notes, bookmarks and the details you edit, with no other account
- [Hardcover](https://hardcover.app): books you link keep their status, progress and rating up to date there. Needs a key
  from your Hardcover account, which stays in the device's keychain
- Daily reading goal, streak and statistics
- Continue Reading widget for the Home and Lock Screen
- Siri, Shortcuts and Spotlight, and VoiceOver on the page
- Backup and restore for settings, highlights and statistics (not the books themselves)

### From KOReader
EPUB, PDF, DjVu, MOBI, FB2, CBZ and more, plus calibre wireless, KOReader progress sync and plugins.
[Storefront](https://github.com/ultimatejimmy/storefront.koplugin) is included for installing plugins and fonts.
KOReader's [user guide](http://koreader.rocks/user_guide/) covers the rest, though its menus look different here.

## Known limits
- **iCloud sync, Hardcover and the widget are new** and have had little testing on real devices. Make a backup before turning sync on.
- Plugins that include their own native code can't load, because iOS only runs code signed with the app.
- Dictionary lookups use iOS's dictionaries, not KOReader's StarDict ones.

## Build it

You need a Mac with **Xcode** (the full app, not only the Command Line Tools), [Homebrew](https://brew.sh), and an iPhone
or iPad on **iOS 18 or later**.

**1. Install the tools**

```sh
brew install autoconf automake bash binutils cmake coreutils findutils \
    gettext gnu-getopt libtool make meson nasm ninja pkgconf sdl3 \
    util-linux wget xcodegen
export PATH="$(brew --prefix)/opt/findutils/libexec/gnubin:$(brew --prefix)/opt/gnu-getopt/bin:$(brew --prefix)/opt/make/libexec/gnubin:$(brew --prefix)/opt/util-linux/bin:${PATH}"
```

**2. Get the code and make the project**

```sh
git clone --recurse-submodules https://github.com/parkerbk/koreader-ios.git
cd koreader-ios
platform/ios/build-sherpa.sh    # the Kokoro speech engine, only needed once
make TARGET=ios xcodeproj
```

**3. Make the signing yours**

The project uses my team and app IDs, which won't work with your Apple account. In `platform/ios`, replace
`com.bparker2003.koreaderios` everywhere with an ID of your own, and set `DEVELOPMENT_TEAM` in `project.yml` to your team.
Then run `make TARGET=ios xcodeproj` again.

iCloud needs a paid Apple Developer account. With a free one, also remove the three iCloud entries from
`platform/ios/KOReader.entitlements`. That setup is untested here, and Apple makes you reinstall the app every 7 days.

**4. Run it**

Open `KOReader.xcodeproj`, choose your device and press ⌘R. The first build takes a while, because it builds KOReader's
libraries too.

[Building for iOS](doc/Building_iOS.md) has troubleshooting help.

## How it's built

KOReader's Lua code and its rendering engines still open books, lay out pages and run plugins. The screens around the page
are Swift and SwiftUI, and most of the iOS code is in [`platform/ios`](platform/ios).

- [iOS spec](doc/iOS_spec.md): how the port works, and why
- [Native screens plan](doc/native-shell-plan.md): what was built, in order, and what's left
- [KOReader developer docs](http://koreader.rocks/doc/): the core app

`platform/ios/update-koreader.sh` merges the latest KOReader on a new branch for testing.

## Credits and license

Built on [KOReader](https://github.com/koreader/koreader) by its volunteer contributors, and on
[hezi/koreader-ios](https://github.com/hezi/koreader-ios). If you find KOReader useful, consider
[supporting the project](https://liberapay.com/KOReader). Please don't report problems with this version to them.

Licensed under the [GNU AGPL v3](COPYING), like KOReader.
