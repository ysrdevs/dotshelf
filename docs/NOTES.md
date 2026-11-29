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
travel through the field while something is dragged over it are a radial gradient moving behind a mask of dots,
animated by the render server. With no shelf doing anything the app runs no timer and uses no CPU: over 45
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

## Checks and pictures

Nothing in the app can be tried by hand from a script without moving the real pointer, so the checks run inside
the app and stand in for the hand: `--self-test core` builds shelves in a scratch folder, drops made-up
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
| `DOTSHELF_DEMO=<name>` with `DOTSHELF_CAPTURE=<png>` | A picture of a made-up shelf (pile, grid, empty, one, text, link, hover, hover-empty, grid-selected, pinned, notch-lip, notch-open, notch-hover, tab-rest, tab-held …) |
| `DOTSHELF_BACKDROP=none` | That picture with nothing behind the shelf |
| `--self-test <name>` | Runs a check and exits |

`Scripts/screenshots.sh` retakes everything in `docs/`.
