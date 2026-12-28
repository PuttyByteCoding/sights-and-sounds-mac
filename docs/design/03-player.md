# 03 — Player

**Comp:** `Mac Player Window.dc.html`
**Swift:** `Player/PlayerView.swift` (`PlayerContent` ~270, `InfoBar` ~380, `TransportBar` ~560,
`ScrubberView` ~700, `QueuePanel` ~960), `Player/TagPanelView.swift`,
`Player/OcrLinesPanel.swift`, `Player/KeyBindingsEditor.swift`,
`Playback/PlayerKeyMap.swift`, `Tagging/TagKeyBinding.swift`

The player is the deepest view in the app already: fitted video with a 2× upscale cap and an
anchor setting, panel widths clamped against a 150 pt video floor, waveform scrubber with
bucketed hover previews, hide blocks, clip authoring, queue cells that read `GridSettings`,
the ported key map, and per-library key bindings. Four things change — the focus model, the
segments rail, where on-screen text lives, and which keyboard map ships. Everything else is
tokens.

## Decisions

1. **Esc is the whole focus model.** Today focus is reclaimed by a tap gesture plus an
   `onChange` watcher on `showTagPanel`, and Esc means "close the tag panel, else leave the
   player". Make the stack explicit and unwind **exactly one layer** per press (the rule
   `02` §6 sets for browse): open sheet or popover → pending mark → focus back to the video.
   The stack ends there. **Esc never leaves the player** — from the video zone with nothing
   open it does nothing, because a key pressed by reflex must not close the window; the Back
   button is the way out. Tab / ⇧Tab walks **video → tags → segments → queue**, skipping
   collapsed panels. The focused zone carries a 1 pt amber inset ring and is named in the
   footer, so "where do my keys go" is always answerable without pressing anything.

2. **Keep the first-responder guard; extend it for the numpad.** `NSApp.keyWindow?.firstResponder
   is NSTextView` is what makes bare single-key shortcuts safe — while a field owns the
   keyboard, `d` spells a tag name. F-keys already pass through it. Add the numpad: seeking
   is the one thing done constantly *while* typing, and `event.location`/`Numpad*` codes
   separate it cleanly from the top row that is spelling the tag.

3. **One key map, chosen once — not two maps forever.** The two maps agree on everything but
   four rows. Ship a single `keyMap: .mac | .web` setting consulted in exactly those four
   places, offered once after migration and thereafter reachable from `?`. The `?` sheet is
   both the chooser and the permanent cheat sheet, and every hint in the window (transport
   tooltips, footer, empty segment state) reads its labels from the same table — a second
   copy of "the mark key is `[`" is how these drift.

   | Row | Web map | Mac map (ships today) |
   |---|---|---|
   | Previous / next item | `⇧←` `⇧→` | `←` `→` |
   | Open / close a segment | `[` `]` | `⌃{` `⌃}` |
   | Triage keep / issue / delete | `R` `W` `D` | bound letters + advance |
   | Everything else | identical | identical |

   Do not make it per-library or per-window. It is muscle memory, so it is one app setting.

4. **Segments are one rail with three kinds, and two storage homes.** Songs, clips and hide
   blocks all read as time ranges on the scrubber, so they get one list — but they are not
   one record, and pretending otherwise would put an edit instruction in the grid:

   - **Song and clip are the same thing already**: `createEmbeddedClip` writes a child
     `MediaItem` with `parentMediaItemID`, `clipStartSeconds/EndSeconds`, `isClip`. A named
     range that can be tagged and browsed. The only difference is the label, so store it as
     a role on that row rather than inventing a table.
   - **A hide block is not an item.** It is a `VideoBlock(kind: .hide)` — a skip during
     playback and an instruction to `BlockRemovalJob`. It appears on the scrubber and in the
     rail, and never in the grid.

   Scrubber lanes: songs above the waveform, clips below, hide blocks shaded across it (the
   existing red 18% fill). Selecting a rail row highlights its bar and vice versa. This
   **removes the hide-blocks `Menu` from the transport bar** — the rail is now the one place
   blocks are listed, and per §5 of the shared decisions nothing is destroyed by a removal
   that stages an edited copy.

5. **On-screen text is a bottom drawer, not a third side panel.** `OcrLinesPanel` currently
   competes with the tag panel for width, which is why `rightPanelWidths` has to scale two
   panels jointly against the video floor. The lines are short, timestamped rows — they read
   better wide than tall. Move them under the transport, resized by the same
   `HorizontalResizeHandle` the queue uses. The right side becomes one rail (tags over
   segments), the bottom two stacked drawers (text, queue), and the joint-scaling path goes
   away with it.

6. **The player acts on the playing item only.** An OCR line can be copied, turned into a tag
   applied to this item, or added as an alias of an existing tag. Anything plural — "every
   item whose text says this" — is a link into Tag Analysis, never an action here. That one
   rule is what stops OCR from becoming two implementations of one feature in two windows.

7. **The info strip's contents move to where each fact already lives.** `InfoBar` renders
   position, tag pills, the favourite star and Save a Copy between the video and the
   transport. Position → the footer. Favourite and the three flags → toolbar toggles (they
   are already mirrored there by `FlagButtons`; one name, one place). Tag pills → the tag
   panel, which shows the same taggings with their category hue. Save a Copy → the toolbar's
   overflow, still disabled when `fileURL` is nil. `InfoBarSettings` shrinks to the two
   toggles that still have a home: `showsPosition`, `showsDownload`.

8. **Triage is a mode, and it is the only place a flag advances.** Outside it, `F/R/W/D`
   toggle and stay put. Inside it, R (keep) / W (won't play) / D (delete) mark the current
   item and advance, and the toolbar shows a running count of what the pass has done. A
   bound tag key with `advance` behaves the same way and needs no mode — the mode exists to
   make the *fixed* flag keys advance without changing what they mean elsewhere.
   **`⇧⌫` is the one deletion key that needs no mode and no zone:** it toggles the deletion
   mark from anywhere in the window — either map, any zone, inside a tag field — and
   advances when it marks. Unmarking stays put, like a bound key, so what you just restored
   is still in front of you. Inside Triage it counts as one decision of the pass.

## Model and settings changes

| Change | Why | Where |
|---|---|---|
| `segmentRole: enum { song, clip }` on the child item | A song and a clip are both named ranges; only the label differs. | `Models/MediaItem` |
| `name` is optional at close | `createEmbeddedClip` requires a name; the rail needs to accept "New song" and let it be renamed in place. Blocking the close on a text field loses the range. | `Operations/ClipService` |
| `keyMap: .mac \| .web` | Four rows, one enum, read by the dispatcher and by every hint. | `Settings/AppSettings` |
| `InfoBarSettings` drops `showsTags`, `showsFavorite` | Both facts now have a permanent home elsewhere. | `Settings/AppSettings` |
| Numpad passes the typing guard | Seeking mid-word is the whole point of the numpad. | `PlayerView.handle(_:)` |

## Layout

Window content splits into a left column and a 352 pt right rail; a 30 pt footer spans both.

Left column, top to bottom: file-name strip on `#17130E` (the name as selectable mono
text, up to two lines; a double-click selects the words between the special characters —
letters, numbers and spaces run together, anything else is a wall, `String.wordRun(at:)`;
right-click copies it in the grid tile's two forms, or the selection) · video stage on
`#0A0806` (fitted, anchored; a marked-for-deletion or playback-issue item plays on through a
grey scrim with the tile's mark centred over it, trash can or wrench) ·
transport block on `#17130E` — 44 pt scrubber with the segment lanes, then one control row
(transport buttons, mono time, mark in/out, loop/mute) · on-screen-text drawer, 112 pt,
collapsed by default · queue drawer, 146 pt — a 22 pt header names the queue, counts it and
holds Refresh and a Sort menu (Name · Path · File Size · Duration · Shuffle) that re-orders the
snapshot in place; the queue is a snapshot the player owns, re-run only by Refresh (⌘R) — see
`docs/superpowers/specs/2026-09-08-play-queues-design.md`.
A **History** panel can join the right rail under Tags and Segments (off by default; the
panel toggles carry it): what you have watched, newest first, three columns — Item, Watched,
Stopped — read when the panel opens and when another player loads something, never re-read on
this player's own loads so the list holds still under the arrows. A click, or ↑ ↓ while the
History zone has the keys (Tab reaches it), selects the row AND loads that item here — the
arrows walk what you watched; no wrap, and a first press starts at the end the arrow came
from (`HistoryNavigation.next`). The playing item reads amber in the list.
An **Origin** panel sits at the foot of the right rail (on by default; the panel toggles carry
it): what the File Origin sweep concluded about the file on screen, origins first, then what has
been done to it. Opinions read "Probably" or "Possibly" with a confidence; a click on a line opens
the readings behind it. A file not examined yet offers **Examine This File**. As tall as its lines,
up to 240 pt, then it scrolls. In code the sweep is still `MediaSignal`.
A left **rail** panel (on by default in Tag Pivot and other aux players, off in the library window)
lists only the tags on the queue's items with their counts; clicking narrows the strip and the
arrows without touching the snapshot.
A History queue (the History window's list) is the one live queue: every load anywhere stamps the
history at once, and the History player's queue re-runs when another player loads something —
never on its own plays — and on Refresh.

Right rail: tags (flex 1.35) over segments (flex 1), divided by a 1 pt rule, each with a
10 px section label and a Tab badge that lights amber when the zone holds focus.

The tag panel's rows are the categories plus two pseudo-fields, each draggable to any slot:
**Universal** (find or create in any category) and **Tag Analysis Results** (↓ lists the tags
the companion found for this video that it does not yet wear, typing narrows, Enter applies
through the player; dimmed — `Open Tag Analysis to see results` — while no companion is open;
a spinner while it scans). In the Universal field, ↑ on an empty box is the session's history (the
last few applies, how many is Settings › General › "Recent tags on ↑", default 5),
↓ is what Tag Analysis found, and ⇧↓ (or numpad 2 from anywhere) reads the frame at the
playhead with Vision, runs the existing-tag pass over it, and lists the tags the text names
first and the raw lines under them — Enter on a tag applies it, Enter on a line opens New Tag
seeded with it to clean up and create. Esc closes whichever list is up and leaves the field
empty and focused.

Floors, all existing and all kept: video 150×150, tag panel 220, text panel 240, queue = one
whole cell (`QueueCell.metadataHeight` + 42). The rail's floor is now the tag floor; the two
panes inside it share the height and never resolve against each other.

Segment rows: mono `SONG`/`CLIP`/`HIDE` chip in the kind's hue (song `#6FBFB0`, clip
`#C58BB8`, hide `#D07A6A`), name, mono range + duration, play, remove. Selected row takes
`#241E16` with `inset 2px 0 0 #E9A23B`.

## Copy — verbatim

| Element | String |
|---|---|
| Marking indicator | `marking from <time> — <close key> to close` |
| No segments | `No songs or clips yet. Press <open key> to open a segment, <close key> to close it.` |
| Segment counts | `<n> songs · <n> clips` |
| Key map sheet title | `Keyboard map` |
| Tag field, empty, ↓ | a category field: its whole list, unapplied, name order, capped like autocomplete. Universal: only what Tag Analysis found, marked `analysis`, or `No Tags from Tag Analysis`. The list is taken once the companion's scan has finished — `Waiting for Tag Analysis…` until then — with the highlight on its first row, and held as taken until Esc, an apply or a new item: findings that land later wait for the next ↓ |
| Numpad 8 | focus the Universal tag field, opening the tag panel if it is closed; top-row 8 and numpad − keep the near-end seek |
| Numpad 2 | the Universal field, and the on-screen text read into it (⇧↓ in the field does the same); top-row 2 stays unbound |
| Key map sheet blurb | `Two maps disagree on four rows. Pick one — the hints throughout the window follow it.` |
| Key map footnote | `Rows that differ are highlighted. Everything else is identical in both maps.` |
| Focus footer, video | `<open> <close> segment · <triage> triage · numpad seek · Tab moves focus`, then ` · 1–9 stamp tags` or ` · 1–9 type` while any digit is bound, then ` · ⌃⌃ laptop numpad` while that layer is off (or ` · laptop numpad on (⌃⌃ off)` while it is on). In Triage the whole hint is prefixed `Triage · <n> done · `, so the mode is named where the keys are. |
| Focus footer, panels | `Esc releases to video · numpad seek still works · Tab moves focus`, with the same digit suffix |
| Digit keys | The top-row digits 1…9, 0 are tag keys, never seeks (a straight row is no numpad; the numpad keeps every seek). A bound digit stamps its tag from anywhere in the player, inside a tag field included, while Settings › Player › "Top-row digits stamp their bound tags" is on; off, digits type. The tag panel's header shows `1–9 stamp tags` / `1–9 type` whenever a digit is bound. Two clean taps of Shift within a third of a second, with no key between (`DoubleTapDetector`, fed by a window-scoped flags monitor), flip the mode from the keyboard. ⌥digit toggles the checkbox category's Nth tag in either mode. Each binding's own `advance` flag decides whether the stamp moves to the next item. |
| OCR drawer subtitle | `Vision OCR · click a line to seek` |
| OCR → tag sheet | `Creates the tag in the chosen category and applies it to this item only. The category's formatting rule normalizes the name.` |
| OCR → alias sheet | `The line becomes an alternative name for the tag you pick, so future searches and imports resolve it.` |
| OCR, plural action | `Find across the library →` |
| Laptop numpad | A layer for a keyboard without a keypad, off by default: U I O · J K L · M , . stand in for 7 8 9 · 4 5 6 · 1 2 3, ; for 0 and ' for − (`PlayerKeyMap.laptopNumpadKey`), inside a tag field too — it is a mode, and while it is on those keys are the keypad even mid-word. Two clean taps of Control flip it; the footer reads `laptop numpad on (⌃⌃ off)` while it is. Settings › Player has the switch. Ahead of the letter bindings and of M/L, since it borrows them. |
| Paste, anywhere | ⌘V into any text field in the app: a pasted run that looks like title case without its spaces — `BenFolds` off a file name — gets them back, `Ben Folds` (`String.splittingTitleCaseWords`: a word starts at a capital after a lower-case letter, or at the last capital of a run of them before a lower-case letter, so `DMBLive` is `DMB Live`; `Phish`, `ACDC`, `iPhone` and anything with a space are untouched). One app-wide key monitor (`PasteTitleCaseSplitter`) sees the ⌘V first and, when the text would change, inserts the split text into the focused field itself and swallows the key — the pasteboard is never touched. The tag sheet's Paste List button asks the same rule. Settings › General › Text turns it off; Paste from the Edit menu pastes as copied. |
| Bindings blurb | `A bound key toggles its tag on the playing item. Digits stamp from inside a tag field too. Only keys the fixed map leaves free are offered.` |
| Bindings editor, tag | Found, not scrolled to: `Find a tag to bind to <key>…` narrows the vocabulary (folded, every term, category name included); ↑ ↓ and Enter, or a click, pick — and the pick IS the bind, flagged by the Advance toggle beside the field. The field clears and the key picker steps to the next free key. `No tag matches that.` when nothing does. Each bound row carries its own `Advances` checkbox, rewritten at once. |
| Empty vocabulary | `No tag categories in this library yet — create them from the browse toolbar's Categories button.` *(existing)* |
| OCR empty | `No scanned text for this item yet.` / `Scan queued — reopen this panel when it finishes.` *(existing)* |
| Hide-block help | `Hide blocks: { opens at the playhead, } closes. They skip during playback; export an edited copy from the browse grid.` *(existing)* |

## Keep from the existing view

The fitted-video math and its 2× upscale cap in points, and `VideoAnchor` placement. The
paused-frame Live Text overlay with `onEmptyClick` resuming — text clicks belong to the
selection. Bucketed scrub previews and the clamped hover overlay. Waveform peaks from
`WaveformProvider`. Queue cells reading `GridSettings` so the queue and the grid never
disagree about what a tile says. Drag handles tracking in **global** coordinates (local
translation oscillates against a moving origin). `KeyBindingsEditor`'s filtering to
`TagKeyBinding.bindableKeys` and its `advances` label — note that `l` and `m` are bindable
and a binding on either **wins over** loop/mute, which is correct and already implemented.
`ClipError.nestedClip`: clips are authored on the parent, never inside a clip.
