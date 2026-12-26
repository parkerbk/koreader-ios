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

## Phase 0: groundwork (done 2026-12-13)

- **Swift in the project.** New native code is Swift and SwiftUI. It exports
  C functions with `@_cdecl("ko_ios_…")`, so Lua calls it through the FFI exactly
  like today's Objective-C. The existing `.m` files stay and move to Swift only
  when touched for other reasons.
- **Deployment target iOS 17**, up from 15, for `@Observable`, `NavigationStack`
  and sheet detents without fallbacks. KOReader iOS is internal-only on TestFlight,
  and every test device runs iOS 27.
- **One bridge for all native screens.** Lua sends a JSON snapshot of a screen,
  and the native side queues what the user does, as before. Each screen used to
  poll its queue every 50 ms for as long as it was open. Now each screen keeps
  its own queue, and queuing something calls `ko_ios_bridge_notify` with the
  screen's channel (`platform/ios/NativeBridge.swift`). That marks the channel
  and posts one SDL user event, which ends KOReader's wait for input;
  `frontend/ui/nativebridge.lua` takes the marked channels and runs their
  handlers, which drain their queues. Nothing polls.
- **Sheets step aside without polling.** The menu and settings sheets hide while
  a KOReader-drawn widget is above them. UIManager's show and close hooks call
  `NativeBridge:stackChanged()`, and the sheets check on the next tick.
- **The three existing native screens use the bridge**: the menu, the settings
  sheet and dialogs.

Moved to phase 1: the native host over the page (a `UIHostingController` layer
above SDL's view, following night mode and the Duo's fold and camera areas). It
has nothing to show until the bars exist, so it is built and tested with them.

## Phase 1: reader bars (done 2026-12-13)

An Apple Books–style pair of bars over the page, shown and hidden with a tap in
the middle of the page. Page-turn taps and swipes stay as they are. They are
the first screen on the native host over the page, which this phase adds.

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
- **The on-page status line** (`ReaderFooter`) is off by default on iOS once the
  bottom bar ships (decided 2026-12-12). It stays available in settings, and an
  existing setting someone turned on is kept.
- **The top and bottom tap zones** open the bars instead of the menu and settings
  sheet directly. Both stay one tap away in the bars.
- **iPhone Duo**: bars sit clear of the fold when open. Closed, they go vertical
  where the system moves bars to the side.

Size: medium.

As built:

- `platform/ios/ReaderBars.swift` hosts a SwiftUI `NavigationStack` in a
  `UIHostingController` over SDL's view. Its container swallows the touches
  SwiftUI leaves, so a tap that closes the bars never turns the page.
  `frontend/apps/reader/modules/readernativebars.lua` sends the snapshot as JSON
  and drains button actions on bridge channel 4 (`BARS`).
- `containerBackground(.clear, for: .navigation)` needs iOS 18, so the
  deployment target is now 18.0.
- The middle tap wraps KOReader's own `tap_forward` zone instead of adding one,
  so its overrides stay. With the status line off, a tap on the footer area
  opens the bars too.
- The bookmark button's state comes from `view.dogear_visible`.
- Time left uses the statistics plugin. On a chapter's last page it shows the
  time left in the book; with nothing left it shows nothing.
- Checked in the simulator on the closed and open Duo and an iPad Pro: every
  button, the slider and dismissing. Not yet on a device.
- Follow-up: on the open Duo the bottom panel is centred across the fold. Place
  it in one half using the fold's reserved region (iOS 27.1 SDK).
- Follow-up: Aa opens the settings sheet on its first tab; it could open on
  the font tab.

## Phase 2: lists (done 2026-12-13)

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

As built (items 1–3):

- `platform/ios/NativeList.swift`: one SwiftUI sheet for every list. Lua sends a
  JSON snapshot (rows, row and swipe actions, menu, current row) through
  `ko_ios_list_show`; taps and actions come back on bridge channel `LIST` (8).
  Rows can be a tree (TOC) or plain, carry a symbol, detail, caption and page,
  and can bold a part of the title (search matches). The sheet has a search
  field, a Close button and a More menu, both of which move to the side strip on
  the closed Duo. It steps aside while one of KOReader's own widgets is above
  it, and comes back if UIKit takes it down along with another sheet.
- `frontend/ui/widget/nativelist.lua`: the unpainted Lua widget that owns the
  sheet while it is on UIManager's stack.
- `frontend/apps/reader/modules/readernativelists.lua`: builds the TOC,
  bookmarks and search results lists. Each list's More menu has a
  "KOReader list" item that opens KOReader's own list.
- Hooks: `ReaderToc:onShowToc`, `ReaderBookmark:onShowBookmark` and
  `ReaderSearch:onShowFindAllResults` hand off to the native list when the
  device has the native menu.
- Bookmarks: tap jumps, swipe to delete or edit the note (native editor),
  context menu adds Details. The list refreshes after each change.
- Search results: tapping a result jumps to it; the result navigator's counter
  reopens the list on the current result.
- Not yet checked: night mode and the iPad.

As built (item 4):

- `frontend/ui/widget/nativemenu.lua`: a generic adapter. A plain KOReader
  `Menu` opts in with `native_list = true`; it then stays on UIManager's stack
  unpainted while a native list mirrors its rows (text, `mandatory` as the
  trailing detail, bold items as current) and sends taps, holds (as a "More
  options" context item), the title bar's left button (Options, Add or Done in
  the More menu) and Close back to the Menu's own handlers. `switchItemTable`
  refreshes the mirror, and "KOReader list" in the More menu goes back to the
  classic list for that Menu.
- Opted in: the collections list, a collection's connected folders, the
  collection properties list, folder shortcuts, the page-label list and the
  OPDS facet list.
- Lists can stack (collections → connected folders). There is one sheet, so
  the list on top owns it; closing it hands the sheet back to the one below.
- Left for phase 4: history and a collection's books, which show covers
  (CoverBrowser) and become part of the native library. The dictionary and
  font choosers are not `Menu` lists and stay as they are for now.
- Not yet checked: the page-label and OPDS lists on a device with that content,
  night mode and the iPad.

## Phase 3: popups on the page (done 2026-12-13)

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

As built (highlight actions):

- `platform/ios/EditMenu.swift`: the system edit menu (`UIEditMenuInteraction`)
  on a see-through view over SDL's view, pointed at the selection. Lua sends the
  items and the selection's rectangle in KOReader's screen pixels, with the
  screen size, so the mapping holds whatever scale the framebuffer uses. Choices
  and dismissals come back on bridge channel `EDIT_MENU` (16), tagged with the
  menu's number. A menu opened from another waits for the first to go. Also
  `ko_ios_share_text`, the system share sheet, so iOS now has "Share Text".
- `frontend/ui/widget/nativeeditmenu.lua`: an unpainted widget on the stack
  while the menu is up; a tap, hold or swipe on the page closes it, as tapping
  outside the old dialog did.
- `ReaderHighlight:onShowHighlightMenu` shows every enabled action from
  `_highlight_buttons`, plugins' included. Tapping a highlight shows Note,
  Style, Color, Details, Adjust (KOReader's dialog with the boundary arrows),
  More… (the text actions) and Delete.
- Not available in the edit menu: the hold actions on Dictionary and Search.
  Not yet checked: PDFs, night mode, the iPad and the open Duo.

As built (go to page, footnotes, notes, lookups):

- `platform/ios/GotoSheet.swift`: the go-to sheet, opened from the page
  number in the bottom bar and by the "Go to" and "Skim" actions. Chapter and
  position, a slider that turns pages as it moves, previous and next page
  buttons, a "Page or %" field, "Back to page N" once the page has moved, and a
  Pin menu (pin this page, go to the pinned page). Bridge channel `GOTO` (32);
  `readernativegoto.lua` does the work through `ReaderGoto`.
- `platform/ios/RichSheet.swift`: a sheet of formatted text, bridge channel
  `RICH` (64), with Lua's side in `nativerichsheet.lua` (stepping aside under
  KOReader's widgets and one owner of the sheet, as the list sheet does). HTML
  is turned into attributed text by UIKit's HTML import, links removed; it can
  be selected and copied. Actions go in the toolbar or under More, with
  optional previous and next arrows.
- Footnotes (`ReaderLink`, when "Show footnotes in popup" is on): the note in
  the sheet at a short detent, with "Go to footnote". Closing clears the link's
  marker, as before.
- Note editing: no new work. Highlight notes already use the native text box
  (`NativeDialogs` takes `allow_newline` input dialogs). The full-screen
  editors (style tweaks, the Text editor plugin) stay KOReader's: they need a
  monospace font, their own buttons and checks.
- Lookups: on iOS, dictionary lookups go to Apple's dictionary, so
  `DictQuickLookup` only shows Wikipedia here. `nativedictmirror.lua` shows the
  current result in the rich sheet while KOReader's window stays on the stack,
  unpainted, doing the work: result arrows, Full article (large detent, stacked
  above the intro), Save as EPUB, other languages and plugin buttons. Closing
  a lookup made from a selection brings back the highlight menu, as KOReader's
  dialog stays under the popup.
- Not yet checked: night mode in the sheets, the iPad and the open Duo, a
  dictionary result in the sheet (iOS always uses Apple's dictionary, so
  KOReader's own would only show if that changes), and footnotes in PDFs.

## Phase 4: native library

A native library replaces KOReader's file browser as the home screen (decided
2026-12-12). It takes its ideas from the Bookshelf plugin
(AndyHazz/bookshelf.koplugin), but uses this app's own look: the same bars,
sheets, type and symbols as phases 1–3, not Bookshelf's wood, planks, theme
packs or art. It is written from scratch; no Bookshelf code or assets are copied
(it is AGPL, and its theme packs are sold separately).

What it shows:

- **Home**: a "Continue reading" row of recent books with progress, then shelves.
- **Shelves**: by series, author, genre, collection and folder, each a
  horizontal row of covers; tapping a shelf's title opens all of it.
- **Three views**: a grid of covers, a list with title, author and progress, and
  a series view that stacks each series as one cover with a count. Bookshelf's
  spine view is left out for now.
- **Book card**: a sheet with cover, title, author, series and number, blurb,
  rating, progress, pages and last read, with Read, Mark as finished, Add to
  collection, Book details and Delete. Plugins' own actions for a book show in
  its More menu.
- **Search, sort and filter**: a search field in the bar; sort by recent, title,
  author or series; filter by unread, reading or finished.
- **iPad and open Duo**: a sidebar of shelves next to the covers.
- **Book details and end-of-book** (`BookInfo`, `BookStatusWidget`) become
  native sheets too.

Where the data comes from, all of it unchanged:

- **Covers and metadata**: Cover Browser's database (`bookinfo_cache.sqlite3`,
  built by `BookInfoManager`). Books it hasn't scanned yet are scanned in the
  background, as Cover Browser does now.
- **Progress, status and rating**: each book's `.sdr` settings, through
  `DocSettings`.
- **Recent books and collections**: `ReadHistory` and `ReadCollection`.
- **Folders**: the home folder set in KOReader, plus folders added with the iOS
  file picker.

Lua collects these into a snapshot and sends it once, then sends changes; Swift
loads covers from the database itself so they aren't passed through the bridge.
Opening a book sends the path back to Lua, which opens it as now.

KOReader's file browser stays one tap away (More > File browser) for file
operations the library doesn't cover, and for plugins that add to it. Bookshelf
can still be installed and chosen as the start screen by anyone who wants it.

Added 2026-12-25: Calibre and OPDS catalogues as shelves, and Hardcover (iOS spec
§10.3). Still later: Bookshelf's custom-source API for plugins.

Size: large.

As built:

- `frontend/apps/filemanager/nativelibrary.lua` collects the books and sends them
  to `platform/ios/LibraryScreen.swift`, first all of them, then only changes.
  Both go through `NativeScreen` (`frontend/ui/widget/nativescreen.lua`,
  `platform/ios/NativeScreen.swift`), which later screens share.
- Tabs for Home, Books, Shelves and Search. File Browser, and KOReader's own menu
  as "Settings and Tools", are in the More menu.
- Still KOReader's own: book details and the end-of-book dialog.

As built (book details, 2026-12-24):

- Edit Details (`EditDetails.swift`) changes the cover, title, authors, series,
  genres and description. It writes KOReader's own `custom_metadata.lua` and
  `cover.jpg`, only what differs from the book (`frontend/bookdetails.lua`), so
  a cleared field goes back to the book's own. They sync with the reading
  position (the newest change wins), covers included.
- Reset asks natively and tells iCloud (`CloudMerge.startOver`): a book without
  settings takes its state from there, and would undo the reset.
- What's left of the file browser's buttons is in the card's File menu.
- A cover's responder chain goes around SDL's view while it's visible. SDL
  keeps the key presses it gets, and a hardware keyboard couldn't type in the
  library's search.

## Phase 5: appearance (added 2026-12-24)

One native "Aa" sheet for how the page looks, in place of opening KOReader's
settings sheet on its first tab. That sheet stays one tap away, as
"All settings".

- **Background**: a day background and a night background, chosen separately.
  Day: White, Paper, Cream, Sepia, Gray, Green, or any color from the system
  color picker. Night: Black, Charcoal, Brown, Navy, or any dark color.
- **Text contrast**: a slider that softens black on white (and white on black),
  for glare.
- **Night mode**: Off, On, or automatic. Automatic follows one of:
  - the device's own light or dark appearance (the default choice, and it covers
    iOS's own sunset schedule with no location permission);
  - sunset to sunrise, worked out from the location KOReader already asks for;
  - set hours.
  Switching night mode by hand holds until the next automatic change, as iOS
  does. The AutoWarmth plugin's own night mode is left alone, but the two can't
  both be on: turning this on turns that schedule off.
- **Font**: every installed font, shown in its own face, with search, recently
  used ones first, and "Add font" to import a .ttf or .otf from Files. Size,
  weight, line spacing, margins, justification and columns are in the same sheet
  and change the page behind it as they move.
- **Brightness**: the system brightness, as in Books.
- **For this book or all books**: font and layout changes apply to the open book
  as KOReader does; "Use for all books" makes them the default.
- PDFs and comics show the parts that apply: background, night mode, brightness.

Size: medium.

As built: `platform/ios/AppearanceSheet.swift` and
`frontend/apps/reader/modules/readernativeappearance.lua`. The page-turn style and
"Keep screen on" from phase 7 are in the same sheet.

## Phase 6: iCloud sync (added 2026-12-24)

Reading position and the book library follow the user between their devices with
no account or server beyond iCloud. KOReader's own progress sync (kosync) stays
for non-Apple devices.

Where it lives: the app's iCloud Drive container, so files show in Files under
"KOReader" and count against the user's own storage.

    Documents/Books/…                    the books themselves
    Documents/Sync/<book id>/<device>.json    one device's state for one book

- **Book id** is KOReader's partial MD5, so a renamed file is still the same book.
- **Each device only ever writes its own files.** Two devices never write one
  file, so iCloud has no conflicts to resolve, and merging is a plain rule:
  the newest state wins.
- **Reading position**: the xpointer for EPUB and the page for PDF, with percent,
  status, rating and time. Written when a book closes, when the app goes to the
  background, and a few seconds after page turns stop. When a book opens, a newer
  position from another device moves the page there, with a message that names
  the device and can undo it. A position is never moved while reading.
- **Highlights, notes and bookmarks**: merged by position and time, with deletions
  kept as markers so a deleted highlight doesn't come back.
- **Library**: a book added on one device is copied to `Books/`. On other devices
  it shows in the library with its cover and a cloud symbol, and downloads when
  tapped, then stays on the device. "Remove download" takes the local copy away
  and keeps it in iCloud; "Delete everywhere" removes it from both.
- **Library details** (title, author, series, a small cover) are in the book's
  sync folder, so a book shows properly before it's downloaded.
- **Settings**: a switch for position and one for the library, what is waiting to
  upload, and "Sync now". Books over Wi-Fi only is the default for large files.
- **Signed out of iCloud, or full**: everything keeps working locally, and the
  settings screen says why nothing syncs.

Needs from the Apple account: the iCloud capability and a container
(`iCloud.com.bparker2003.koreaderios`) on the App ID, and a new App Store
profile. Only the user can add those, in Xcode.

Size: large.

As built:

- `platform/ios/CloudStore.swift` moves files, `frontend/cloudsync.lua` decides
  what to move, `frontend/cloudmerge.lua` merges (tests in
  `spec/unit/cloudmerge_spec.lua`), and `readercloudsync.lua` does it for the open
  book. Settings are in the library's More menu > iCloud.
- Syncing pauses when the device is signed in to another Apple Account, until the
  user says to sync with that one. Nothing is copied to it before that.
- "Delete from iCloud" leaves the copies that other devices have downloaded.
- While a book is being read, a newer position is offered, not followed.
- The capability and profile were added on 2026-12-24, so builds from 20 on have
  the entitlement. A build without it says so in the settings.
- Checked with two simulators sharing a folder that stands in for iCloud
  (`KO_CLOUD_DIR`), not yet with the real one.

## Phase 7: what an e-reader should have (added 2026-12-24)

Checked against Books, Kindle, Kobo and Readest. Already here, and only listed
so they aren't built twice: read aloud with Lock Screen controls, dictionary and
Wikipedia, translation, full-text search, highlights and notes, reading
statistics, vocabulary builder, OPDS and Calibre, highlight export, auto page
turn, scrolling view, page-turn gestures, two columns on the Duo.

Missing, in order:

1. **Open and import books**: tapping an EPUB in Files, Mail or Safari, or sharing
   it to KOReader, copies it into the library and opens it. Covers every format
   KOReader reads, not only EPUB and PDF. "Add books" in the library picks several
   files at once.
2. **Screen stays on while reading**, and is let go after ten minutes without a
   page turn.
3. **Page-turn style**: curl, slide, fade or none.
4. **Reading goal and streak**: minutes a day, days in a row, and books finished
   this year, in a native statistics screen fed by the statistics plugin.
5. **Highlights as text**: share a book's highlights and notes from the list.
6. **Page turns from a keyboard**: arrows, space and Page Up/Down on an iPad
   keyboard. Bluetooth page turners already send these.
7. **Home Screen and Lock Screen widgets**: the current book, and the goal. Needs an
   app extension, an app group and profiles for both.
8. **Siri, Shortcuts and Spotlight**: "Continue reading", and books in Spotlight.
9. **VoiceOver on the page**: the page is drawn pixels, so VoiceOver reads nothing
   there today. Put the page's text in an accessibility element.
10. **Backup and restore**: settings, highlights and statistics as one file.

As built (items 1–6 and 8–10; widgets are left, for the reason given there):

- **Files**: `ios_open.m` and `IncomingFiles.swift` copy, `frontend/ui/incomingfiles.lua`
  opens.
- **Page curl**: UIKit's own (`UIPageViewController`) between pictures of the old
  and the new page. Two pages side by side turn around the middle.
- **Page turns, keyboard, screen on, VoiceOver**: `readernativepage.lua`, with
  `PageTurn.swift` and `PageAccessibility.swift`. The page is one element with
  the page's text; a three-finger swipe turns it, and reading aloud carries on
  to the next page. The text is only gathered while VoiceOver is on.
- **Goal and statistics**: `frontend/ui/readingstats.lua` and `ReadingStats.swift`.
  A streak lasts until a whole day has gone by without a minute's reading.
  "Finished" is by the date a book was marked, so changing its rating later
  moves it.
- **Siri, Shortcuts, Spotlight**: `ReadingIntents.swift`. The library writes a list
  of books that Siri can read while Lua isn't running. Shortcuts keep a book's
  path inside Documents, so moving a book breaks a shortcut to it.
- **Backup**: `BackupScreen.swift`, `frontend/ui/nativebackup.lua` and
  `frontend/backupfiles.lua`. A restore is unpacked to `Documents/.restore` and put
  in place by `ios_loader.m` at the next start. Settings files are code that
  KOReader runs, so those from a backup are never run: a parser that knows only
  plain data reads them, and they're written out again. The device's own id,
  iCloud settings and plugin folder are kept. Fonts, plugins and books are not in it.

## Not planned

- **The book's cover on iPhone Duo's outer screen while reading on the inner
  one**: iOS 27.3 only shows an app's content there during camera capture
  (`UISceneAccessory.cameraCapture`), so the camera would have to run.

- A Swift rendering engine or Readium. That gives up plugin compatibility, KOReader
  progress sync, FB2 and DjVu.
- Rewriting third-party plugins. They keep working; a native version of one is
  separate work for that plugin.

As built (end of book and book status, 2026-12-24):

- `platform/ios/BookStatusSheet.swift` with
  `frontend/apps/reader/modules/readernativestatus.lua`: rating, status, review,
  time and days spent, sharing highlights, and what to read next.
  `ReaderStatus` shows it instead of its popup and `BookStatusWidget`; the other
  end-of-document actions in KOReader's settings still work.
- `frontend/upnext.lua` picks the next book: the next in the series, else the
  book being read last, else the newest unread one.

## Phase 8: X-Ray and recaps, on the device

Uses Apple's on-device model (`FoundationModels`, iOS 26 and an Apple
Intelligence device with it turned on). No text leaves the device: the cloud
models in the same framework aren't used. Where the model isn't available the
actions aren't shown.

- **X-Ray**: select a name, then X-Ray. KOReader finds the passages that mention
  it up to the current page, and the model says who or what it is from those
  alone, so nothing later in the book is given away. The passages are listed
  under the answer, and tapping one goes there.
- **The story so far**: a recap of the open book up to the current page.
- **Previously**: recaps of the earlier books of a series, offered when a later
  one is opened. The books have to be on the device.
- The model reads a few pages at a time, so a book is summarized in parts and
  the parts are combined. Parts are saved, so each is only done once.
- Answers are marked as written by AI, since a small model can get things wrong.
- Never sends more of the book than the reader has reached, except for books
  marked as finished.

As built:

- `frontend/apps/reader/modules/readerassistant.lua` finds the passages and the
  text, `platform/ios/BookAssistant.swift` asks the model and shows the answer.
  X-Ray is in the selection menu; the recaps are in the first tab of More.
- Holding a single capitalized word that iOS's dictionary doesn't have, and that
  the book never writes in lower case, opens X-Ray instead of an empty dictionary.
- X-Ray and the story so far work in anything crengine lays out, and since
  2026-12-25 in PDFs with text (`frontend/pagedtext.lua`). Earlier books have to
  be EPUBs (read by `frontend/epubtext.lua` without opening them) or PDFs.
- About six seconds for each 9,000 characters on a Mac's simulator, so around
  five minutes for a novel the first time. Given larger parts, the model wrote
  about one scene and skipped the others.
- The model isn't told to say what happened "most recently": it got that wrong.


## Speed (2026-12-24)

Launching and opening a book, less the time iOS takes to load the app's
libraries. Medians in the simulator on one Mac, before and after; no device has
been measured, and page turns didn't change.

| | Before | After |
|---|---|---|
| Launch into a long novel | 667 ms | 431 ms |
| Launch into the library | 484 ms | 337 ms |
| Open a novel from the library | 301 ms | 165 ms |

- `platform/ios/precompile-lua.sh` compiles all Lua when the app is built, with a
  LuaJIT it makes from the app's own source, and fails the build if it can't.
  Releases before this one shipped plain Lua without saying so.
- A book's layout cache is completed when the app goes to the background
  (`ReaderRolling:onAppBackground`). iOS ends apps without warning, and the
  cache used to be written only when a book was closed.
- The statistics are read with time zone offsets worked out once
  (`frontend/localday.lua`), not by SQLite for every row.
- Font folders are remembered between launches and looked at again later.
- The logo at launch and "Opening file" are gone where there's nothing to wait for.

After a change of font or size, KOReader lays out only the pages it shows, and
the whole book once nobody has touched it for a few seconds. On other devices a
second process does that; iOS has none, so the book reloads in place.

## Subprocesses that wait for a server

iOS has no `fork()`, so KOReader's subprocesses run inside the app, and one that
waited for a server froze it: Readest's sync did so for up to 10 seconds, a few
seconds after a page turn. `frontend/device/sdl/iossubprocess.lua` now runs each
as a coroutine, and `platform/ios/BackgroundHTTP.swift` makes its HTTPS requests
while the app goes on. With a server that took 4 seconds, the same syncs froze
the app for 16 seconds in 26 before, and not at all after.

Still in the way of the app: requests a plugin makes outside a subprocess, plain
HTTP ones, and work without a network such as reading covers.

## Night mode and sheets

`matchWindow(toNight:)` gives the app's window the page's style, so that sheets,
alerts and menus follow it. `ko_ios_system_is_dark` therefore has to ask the
window's scene, never a view. `setSheetStyle` does the same for a sheet's glass.
