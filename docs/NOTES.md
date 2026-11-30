# How Dotshelf works

Notes for whoever works on the code. The README says what the app does; this says how and why.

## Layout

```
Sources/Dotshelf
  App/       startup, the main menu, made-up data, pictures and checks
  Kit/       the look: colours, the dot font, pictures made of dots
  Model/     items, shelves, the store, settings, reading a pasteboard, thumbnails
  Shelf/     a shelf's window and views: the card, the pile, the grid, the field of dots
  Summon/    how a shelf is asked for: the drag watcher and its shake detector, shortcuts, the menu bar item,
             screenshots
  Notch/     the tray at the top of a screen
  Actions/   what can be done with items
  Settings/  the Settings and welcome windows
  Update/    updates from GitHub releases
Scripts/     build, package, icon, install image, pictures for docs/
```

It is a Swift package with one program and no dependencies. `Scripts/build.sh` wraps the program in an app bundle
and signs it; nothing needs the Xcode app.

## Items and shelves

An item (`ShelfItem`) is a file, a text or a link. A file is kept as its path plus a bookmark, never as a copy:
if the file is moved or renamed, the bookmark finds it again, and if it is gone the item says so. The only files
the app keeps itself are ones that did not exist as files before (a picture dragged out of a browser as bare
data, a promised file from Photos or Mail, the result of an action). Those live in a holding folder under
Application Support, each in a folder of its own, and carry `owned`. `ShelfStore.sweepHolding` deletes a held
file once nothing refers to it: no open shelf, no recently closed one, not the last removal (so Undo still
works).

`ShelfStore` is the one place shelves change. It announces each change (`.shelfChanged`, `.shelvesChanged`) and
writes `shelves.json` after it, so shelves survive a restart. Windows never change a shelf directly; they ask
the store and redraw when told. There are three kinds of shelf in it: the open ones, the last ten closed, and
the one that lives in the notch.

`Intake` turns a pasteboard into items, one pasteboard entry at a time: a real file wins, then a promised file,
then picture data, then a web address, then text.

## A shelf's window

A shelf is a borderless, non-activating panel at floating level that joins every Space, full-screen ones too.
It can become key (so the space bar and the arrow keys work once it is clicked) without ever making Dotshelf
the app in front. The exceptions are Quick Look and renaming, which need the keyboard for real.

`ShelfView` draws the card with layers: a gradient, a hairline that is brighter at the top, the dot display, the
field of dots (`DotField`), and inside the field either the pile (`PileView`) or the grid (`GridView`). The whole
card takes drops. Everything about a shelf that is not drawing lives in `ShelfController`: taking things in,
dragging out, the menus, the keys, Quick Look.

**Nothing is drawn per frame.** Dot pictures are bitmaps made once (`Dots`) and handed to layers. The rings that
spread through the field while something is dragged over it are a radial gradient moving behind a mask of dots,
animated by the render server. The gradient sits on a square layer, so the rings are circles a fixed distance
apart whatever the field's shape: on the wide tray of the notch they show as arcs spreading sideways. A ring
comes up just outside the arrow and grows fainter as it travels, and a round ends exactly where the next
begins, so the motion repeats without a seam (`Ripple`). With no shelf doing anything the app runs no timer and uses no CPU: over 45
seconds idle it used 0.00 s of processor time and 28 MB.

The dots of the small display are two points apart so that a dot is a whole pixel on any screen, including
non-Retina ones, where a disc cannot be drawn and each dot is a square pixel.

## Dragging out

`ShelfController.beginDrag` starts an ordinary dragging session with one entry per item: a file URL, a string,
or a web address. The Finder then decides between moving and copying exactly as it does for any drag, which is
why Option copies. "Always copy" narrows what the session offers to copying.

When the session ends (`finishDrag`), what was dropped leaves the shelf, unless the shelf is pinned, the "keep"
setting is on, or Shift is held. A kept item whose file the Finder moved is followed by its bookmark. Dropping
on another shelf hands the very same items over (`ShelfDrag`), so a held file stays held.

## Asking for a shelf

`DragWatcher` listens, in every app, to the left button going down, the mouse moving with it down, and the
button coming up. macOS lets any app listen to mouse events; no Accessibility permission is involved, and keys
are never listened to. It does not read what is being dragged. Two cheap facts tell it enough: the drag
pasteboard's change counter differs from what it was when the button went down (so a drag with something on it
began, as opposed to a window being moved or text being selected), and the kinds on that pasteboard include one
a shelf takes.

`ShakeDetector` is a plain value fed the pointer's place and a time. On each axis it counts turns: the pointer
going at least a stroke one way and then at least a stroke back. Three turns inside 0.9 seconds are a shake.
The sensitivity setting is the length of the stroke, from 100 points down to 30. It has no clock of its own, so
the checks feed it made-up movements.

The held key works from the same mouse events: they carry the modifier keys, so no keyboard listening is needed.

A shelf summoned mid-drag appears with the middle of its field under the pointer, so letting go at once drops
there. If the drag ends somewhere else, the empty shelf closes itself.

Shortcuts are Carbon hot keys, which also need no permission.

## The notch

`NotchGeometry` finds the notch from the screen's own measurements: the gap between the two halves of the menu
bar. A screen without one gets a small tab instead, if that is switched on.

The tray has three states. At **rest** its window is exactly the notch (or the tab), so nothing beside it is
ever covered, and it shows nothing unless it holds something, when the notch grows a lip with a count. When a
drag starts anywhere it shows the **lip**, saying DROP, with a glow. When the drag comes near, or the pointer
rests on it while it holds something, it **opens** into the tray.

Going between states is one outline turning into another: every outline is built from the same points in the
same order (`NotchGeometry.outline`), so the render server can animate the path. The window takes the larger of
the two frames while that happens and the smaller one afterwards.

The tray opens by the pointer's place, reported by the drag watcher, not by waiting for the drag to enter the
window. That way it does not depend on how the window server treats the see-through margins of a window.

The tray is the same `ShelfView` in a second layout (one row that scrolls sideways) and `NotchController` is a
`ShelfController`, so everything a shelf can do works there too.

## Actions

Actions are in three layers. `ActionEngine` is plain functions from files to files that throw: nothing in it
knows about shelves or the main thread, which is why the checks can try every action on files they make
themselves. `ActionRunner` takes the work off the main thread, holds a word on the shelf's display while it
runs and flashes the outcome. `Actions` builds the menu and applies results. An action captures its files when
it starts and, when done, looks its items up again by id on the main thread, so several actions on one shelf
cannot see it half changed. A result is a new file in a holding folder of its own, added as a held item in
front of the first original; the originals are then removed in one step, so one Undo brings them all back.
Rename, Move and Trash are the only actions that touch the user's files; renaming several is all or nothing.

Pictures go through ImageIO only. Resizing uses the thumbnail path, which decodes a JPEG or HEIC at reduced
size: a 24-megapixel JPEG becomes a 1280-pixel one in 0.07 s without the full bitmap ever existing. Removing
metadata copies an upright JPEG, PNG or TIFF without decoding it; anything else is drawn upright and encoded
again. A picture goes into a PDF undecoded. PDF pages that carry their own text give that text exactly; only
scanned pages are read by Vision. Zip is written by hand on zlib, because shelf items come from different
folders and each must sit at the top of the archive, which `ditto` and `zip` only do for one folder.

Words on the display are eight characters at most: the compact shelf's display has 51 columns of dots.

## Settings and the welcome card

Settings is a window made when asked for and released when closed, with a toolbar as its tab strip and a
grouped SwiftUI `Form` for the chosen tab. Every control writes through `Choices.set`, which keeps the value in
`Preferences`, tells the part of the app that shows it (accent, menu bar item, shortcuts) and posts
`.settingsChanged`, which the trays and the screenshot watcher follow. The shortcut field lets go of the app's
own hot keys while it records, so typing the current shortcut records it instead of opening a shelf. Launch at
login only reads its state from macOS except on a click.

The pad for trying a shake and the welcome card share `DotSign`, a shelf's field of dots made into a sign: the
words are lit in the field's own dots. The pad feeds a real `ShakeDetector` with the slider's value.

## Updates

Once a day, unless that is switched off, the app asks GitHub for the newest release of `ysrdevs/dotshelf`: one
request, with nothing about the Mac in it. The first look is twenty seconds after launch; after that one task
sleeps until the next is due. There is no repeating timer.

Nothing is downloaded until Install and Relaunch is pressed. Then the release's disk image is downloaded and
has to be the size GitHub gave. It is opened read-only and out of sight, and the app inside is checked by macOS
against one rule: it is Dotshelf, signed with the developer's Developer ID, and notarized by Apple. Its version
has to be newer than the one running. It is copied beside the installed app and checked again, the two change
places in one step, and the new one is opened. Where a download came from is never the reason to trust it.

The notes shown are the release's text up to its `## Install` or `## Checksum` heading. A release needs a tag
that is a version (`v1.1`) and a `.dmg` with `Dotshelf.app` at its top.

## Icon and packaging

`swift Scripts/make-icon.swift Resources` draws the icon in code and writes `Resources/AppIcon.icns` and
`docs/icon.png`. Every size is drawn at that size; at 64, 32 and 16 pixels the layout is whole pixels chosen by
hand, so nothing is a blurred reduction.

`Scripts/package.sh` builds `dist/Dotshelf-<version>.dmg`: an Apple silicon build (1.0 was the last that also ran
on Intel), signed with Developer ID and the hardened runtime, notarized and stapled, in a laid-out image that is
itself signed, notarized and stapled. The app needs no entitlements. The notary profile's name comes from `NOTARY_PROFILE` in the environment, then the
untracked `Scripts/local.env`. The Finder writes icon names black in Light and white in Dark whatever is behind
them, so in the image's window the icons sit on a mid grey.

## Checks and pictures

Nothing in the app can be tried by hand from a script without moving the real pointer, so the checks run inside
the app and stand in for the hand: `--self-test core` (with `actions`, `settings` and `update` beside it) builds shelves in a scratch folder, drops made-up
pasteboards on real views through a stand-in for a drag, ends drags by calling `finishDrag`, feeds the shake
detector drawn movements, and walks the tray through its states.

Every check and picture needs `DOTSHELF_HOME=<folder>`, which moves shelves, held files and settings into that
folder and keeps every window far off screen. They refuse to run without it.

| Switch | What it does |
| --- | --- |
| `DOTSHELF_HOME=<folder>` | Shelves, held files and settings live there for this run; windows stay off screen |
| `DOTSHELF_SET="key=value,…"` | Settings for one run, not saved |
| `DOTSHELF_SUMMON=off` | No drag watcher |
| `DOTSHELF_MENU=off` | No menu bar item |
| `DOTSHELF_HOTKEYS=off` | No shortcuts |
| `DOTSHELF_NOTCH=off` / `fake` | No tray / pretend every screen has a notch |
| `DOTSHELF_SCALE=2` | Pictures at that scale whatever the screen |
| `DOTSHELF_STILL=1` | No motion, so a picture shows the settled state |
| `DOTSHELF_PHASE=0…1` | How far the rings of a lit field have spread in such a picture |
| `DOTSHELF_DEMO=<name>` with `DOTSHELF_CAPTURE=<png>` | A picture of a made-up shelf (pile, grid, empty, one, text, link, hover, hover-empty, grid-selected, pinned, notch-lip, notch-open, notch-hover, tab-rest, tab-held …) |
| `DOTSHELF_BACKDROP=none` | That picture with nothing behind the shelf |
| `--self-test <name>` | Runs a check and exits |

`Scripts/screenshots.sh` retakes everything in `docs/`.
