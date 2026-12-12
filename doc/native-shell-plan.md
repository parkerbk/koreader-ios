# Native shell plan

Move the screens around the page to native Swift and SwiftUI, one at a time,
while KOReader's Lua core, its rendering engines and its plugins stay as they
are. This continues what the native main menu (`nativetouchmenu.lua`), settings
sheet (`nativeconfigdialog.lua`) and alerts (`nativedialogs.lua`) started.

## What stays and what moves

Stays in KOReader:

- **Page rendering**: crengine for EPUB and FB2, MuPDF for PDF and comics, DjVu.
  iOS has no EPUB renderer; the iOS 27.2 SDK only names the file type. Keeping
  crengine keeps typography, hyphenation, highlight positions and progress sync
  with KOReader on other devices.
- **Reader logic**: the `frontend/apps/reader/modules` that own the TOC,
  bookmarks, search, highlights, progress and settings.
- **Plugins**, unchanged. Menu items they add already show in the native menu,
  and their dialogs show natively when they're plain text and buttons.
- **Screens plugins draw themselves**, such as Bookshelf and Cover Browser.
  They keep KOReader's look unless they are rewritten.
- **Text selection on the page**, since it is drawn into the page.

Moves to Swift: the bars, lists, sheets and popups around the page, in the order
below.

## Rules every phase follows

1. **Describe or fall back.** A native screen is built from a description of
   the KOReader widget, as `NativeDialogs.describe` does. If a widget has
   something the native screen can't show (custom rows, images, a plugin's own
   drawing), it keeps its KOReader look. Nothing that works today stops working.
2. **The Lua widget stays the source of truth.** It stays in `UIManager`'s stack,
   unpainted, and its callbacks run as before, so code that opened it, including
   plugins, sees no difference.
3. **Hooks into upstream files stay one line.** For example, `readermenu.lua`
   picks `nativetouchmenu` with `Device:hasNativeMenu()`. Everything else lives in
   iOS-only files, so `platform/ios/update-koreader.sh` merges stay easy.
4. **A setting turns each native screen off**, for plugins that patch
   KOReader's widgets and would lose their patches, and for comparing the two.
5. **Every phase is checked on the iPhone, iPhone Duo (closed and open) and
   iPad simulators, in light, dark and night mode, before a TestFlight build.**

## Phase 0: groundwork

- **Swift in the project.** New native code is Swift and SwiftUI. It exports
  C functions with `@_cdecl("ko_ios_…")`, so Lua calls it through the FFI exactly
  like today's Objective-C. The existing `.m` files stay and move to Swift only
  when touched for other reasons.
- **Deployment target iOS 17**, up from 15, for `@Observable`, `NavigationStack`
  and sheet detents without fallbacks. KOReader iOS is internal-only on TestFlight,
  and every test device runs iOS 27.
- **One bridge for all native screens.** Lua sends a JSON snapshot of a screen,
  and Swift queues what the user does, as today. But today each screen polls its
  own queue every 50 ms, and the dialog and settings-sheet polls keep running for
  as long as those are open. Instead, Swift pushes an SDL user event when
  something is queued. That wakes `UIManager`'s input loop, which drains one
  shared queue, so nothing polls.
- **A native host over the page.** A `UIHostingController` layer above SDL's view
  presents SwiftUI bars, sheets and popovers. It follows night mode and the Duo's
  fold and camera areas (reserved regions).
- **Move the three existing native screens onto the bridge,** so phase 1 starts
  on a tested base.

Size: medium. Nothing visible changes, except less battery use with a dialog
open.

## Phase 1: reader bars

An Apple Books–style pair of bars over the page, shown and hidden with a tap in
the middle of the page. Page-turn taps and swipes stay as they are.

- **Top bar**: back to the library, book title, table of contents, search,
  bookmark this page, Aa (opens the existing native settings sheet), and More
  (opens the existing native main menu with every setting and plugin item).
- **Bottom bar**: a progress slider, page *n* of *m* (or the book's printed page
  numbers when it has them), chapter title, and time left in the chapter.
- **Wiring**: each button sends an event the reader already handles:
  `ShowToc`, `ShowFulltextSearchInput`, `ToggleBookmark`, `ShowConfigMenu`,
  `ShowMenu`, `GotoPercent`. A plugin that listens for those events keeps working.
- **Data**: a small Lua module collects title, page, chapter and time left from
  the same places `ReaderFooter` reads them, and sends a snapshot on page turns.
- **The on-page status line** (`ReaderFooter`) stays as an option. Its default on
  iOS changes to off once the bottom bar shows the same information.
- **The top and bottom tap zones** open the bars instead of the menu and settings
  sheet directly. Both stay one tap away in the bars.
- **iPhone Duo**: bars sit clear of the fold when open. Closed, they go vertical
  where the system moves bars to the side.

Size: medium.

## Phase 2: lists

A native list for `Menu` widgets whose rows are plain text. 16 files in
`frontend` and `plugins` use `Menu`, so one native list covers many screens.
Lists with custom rows fall back.

In order:

1. **Table of contents**: indentation, expanding and collapsing chapters, the
   current chapter marked, and page numbers. Owned by `readertoc.lua`.
2. **Bookmarks and highlights**: highlighted text, notes, date and page; swipe to
   delete, tap to jump, edit the note in a native text editor. Owned by
   `readerbookmark.lua`.
3. **Search results**: each match with its surrounding text, and jumping between
   matches from the bottom bar. Owned by `readersearch.lua`.
4. **Other plain lists**: history, collections, and the dictionary and font
   choosers when their rows are plain.

Size: large, mostly in the TOC and bookmarks.

## Phase 3: popups on the page

- **Highlight actions**: the menu after selecting text (highlight, note,
  dictionary, copy, share, search) becomes the native edit menu
  (`UIEditMenuInteraction`) at the selection. Owned by `readerhighlight.lua`.
  Plugin-added actions show in it too.
- **Footnotes**: a native sheet instead of the bottom popup. Its text comes from
  crengine as HTML; whether that shows as attributed text or in a small web view
  is decided in this phase.
- **Go to page**: a number field and slider in a sheet, opened from the bottom
  bar (replaces `SkimToWidget` and the go-to dialog).
- **Note editing**: full-screen `InputDialog`, which `NativeDialogs` skips today,
  becomes a native text editor sheet.
- **Dictionary**: Apple's dictionary is already native
  (`ko_ios_dictionary_show`). Results from KOReader's own dictionaries
  (`DictQuickLookup`) move to a native sheet.

Size: medium.

## Phase 4: library and book screens

- **Book details and end-of-book** (`BookInfo`, `BookStatusWidget`) as native
  sheets.
- **File browser**: a native list or grid with covers from Cover Browser's
  database, only if Bookshelf isn't used as the library (see open questions).

Size: medium to large, depending on the library decision.

## Not planned

- A Swift rendering engine or Readium. That gives up plugin compatibility, KOReader
  progress sync, FB2 and DjVu.
- Rewriting third-party plugins. They keep working; a native version of one is
  separate work for that plugin.

## Open questions

- **Library**: keep Bookshelf as the library, or build a native one in phase 4?
- **On-page status line**: off by default once the bottom bar exists, or kept on?
