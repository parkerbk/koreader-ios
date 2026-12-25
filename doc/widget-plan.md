# Plan: Continue Reading widget

Planned 2026-12-25. This replaces an earlier idea, natural offline voices: the Kokoro voices already shipped.

## What you see
- **Small:** the current book's cover, title and how far in you are. Tap to carry on reading.
- **Medium:** the same, with today's minutes against the goal and the last three books.
- **Lock Screen:** progress ring, and one line with the title.
- With no book open yet it says so and opens the library.

## How it works
- A `KOReaderWidgets` extension. It reads one small file and does no work of its own.
- The app writes that file (title, author, percent, minutes, goal, small cover) to a shared App Group when a book closes, when
  the app goes to the background and when the library changes, and only if something changed.
- Taps use `koreader://continue`, which exists. A listed book opens by its path inside Documents, checked like any other link.
- Covers are shrunk before saving: a widget has about 30 MB to work with.
- Book titles show on the Lock Screen, so they are marked private for when the device is locked.

## Risks
- The project builds for devices only, so the widget's views are checked in a separate small simulator build.
- The app keeps its symbols for Lua (`STRIP_INSTALLED_PRODUCT: NO`); the extension must not copy that setting's bundle steps.
- **App Groups is a new capability.** The store profiles may need one export from Xcode's Organizer by the user first.

## Tests
Writing and reading the file, missing and damaged files, a book deleted since, titles with odd characters, percent limits, links
outside Documents refused.

## Built (2026-12-25), on the branch `continue-widget`
- `WidgetFeed.swift` in the app, `platform/ios/widget/` for the extension. `platform/ios/check-widget.sh` checks the file, limits
  and links on the Mac. `run-simulator.sh` includes the app's side, and the shelf file was seen there.
- **Before the first upload:** the App Group and the widget's bundle ID (`com.bparker2003.koreaderios.widgets`) don't exist yet.
  Open the project in Xcode, choose the KOReader and KOReaderWidgets targets under Signing & Capabilities so Xcode registers both,
  then archive once and distribute from the Organizer to make the store profiles. After that `testflight.sh` works again, and this
  branch can go into `master`.
- Not seen yet: the real widget on a Home or Lock Screen, and a tap on it.
