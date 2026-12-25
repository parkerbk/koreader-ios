# Plan: Daily Highlights

Planned 2026-12-25. A few highlights from all your books, brought back once a day. The kind of review Readwise charges for,
done on the device from the highlights already in each book's settings. No server and no account.

## What you see
- **Home** gets a Daily Highlights row once any book has notes, with a check mark when today's are done.
- It opens a sheet with five highlights, one per page: the text, your note, the book, chapter and date.
- **Open in Book** goes to the place in the book; **Share** sends the text with its title and author.
- The last page says you're done and offers five more.

## How it works
- `frontend/highlightreview.lua` picks, from plain tables, so it can be tested: those never shown first, then those shown
  longest ago, at most two from one book when others can fill the day, and none made today.
- The day's five stay the same however often the sheet opens. What was shown and when is in `settings/highlight_review.lua`.
- `frontend/ui/highlightreviewscreen.lua` gathers them when the sheet opens, not at launch: it reads each annotated book's settings.
- `platform/ios/HighlightReview.swift` shows them.
- Books that are only in iCloud are left out until they're downloaded.

## Tests
`spec/unit/highlightreview_spec.lua`: the order, the limit per book, the same five all day, deleted highlights, more on request.

## Built (2026-12-25), on the branch `highlight-review`
- As planned. Checked in the simulator with two books: the row on Home, paging, Show More and Open in Book.
- Not seen yet: on a real iPhone with a large library, where gathering reads each annotated book's settings when the sheet opens.
