# Dotshelf

A shelf for whatever you are dragging. Free and open source, for macOS 14 or later.

Shake the pointer while you drag something and a small shelf appears under it. Drop things on it, go where you were going, and drag them out again.

![A shelf holding five items](docs/shelf.png)

## Install

Download the latest disk image from [Releases](https://github.com/ysrdevs/dotshelf/releases/latest), open it and drag Dotshelf to Applications. It is a universal app for Apple silicon and Intel, signed and notarized, and it keeps itself up to date.

## Asking for a shelf

- **Shake** the pointer while dragging. How hard a shake it takes is a setting, and apps can be left out.
- **Hold a key** while dragging, if you would rather not shake (off until you switch it on).
- **Drop on the menu bar icon**, or drag to **the notch**.
- **⌃⌥S** opens an empty shelf at the pointer, **⌃⌥V** one holding the clipboard. Both can be changed.
- From elsewhere: the Services menu ("Add to Dotshelf"), `open -a Dotshelf file …`, or a link such as `dotshelf://add?path=/a/file&text=some%20words`.

A shelf asked for mid-drag that gets nothing goes away again by itself.

![An empty shelf with something dragged over it](docs/shelf-drop.png)

## What a shelf holds

Files and folders, pictures dragged out of a browser, text, links, and files that apps such as Photos and Mail only promise until they are dropped. Files stay where they are: a shelf refers to them and never copies them. If a file is moved or renamed meanwhile, the shelf follows it.

Items sit in a pile you can drag out all at once. Double-click the pile, or press the grid button, to see every item and pick some.

![Every item side by side](docs/shelf-grid.png)

- Space for Quick Look, Return to rename, ⌘C to copy, ⌘R to show in Finder, ⌫ to remove, ⌘Z to put back.
- Dragging out moves or copies as the Finder always does (Option copies). There is a setting to always copy.
- Items leave the shelf when they are dragged out. Pin a shelf to keep them, or hold Shift as you let go to keep them once.
- Several shelves can be open at once. The last ten you closed can be opened again from the menu bar, and open shelves are still there after a restart.

## The notch

When a drag starts, the notch grows a small lip that says DROP. Come near and it opens into a tray; what you drop there stays until you take it out. On screens without a notch the tray can be a small tab at the top edge instead (Settings › Summon).

![The notch saying DROP](docs/notch-lip.png)

![The tray open](docs/notch-open.png)

## Actions

Right-click an item, or use the ··· button, for what can be done with what a shelf holds:

- Compress to a zip
- Convert and resize images, remove their metadata, stitch them together
- Make a PDF from images and PDFs
- Recognize text in images, on this Mac
- Copy or move to favourite folders, rename several at once
- Share, AirDrop, move to the Trash

Results take the place of the items they were made from; your original files are left alone unless the action says otherwise (Rename, Move, Trash).

## Privacy

No account, no analytics. Dotshelf needs no Accessibility, screen recording or other special permission: it only listens for the mouse moving while its button is down, which macOS lets any app do.

The one thing it asks the network is which version is newest, from GitHub, once a day. That can be switched off in Settings.

macOS may ask once whether Dotshelf may read your Desktop, Documents or Downloads folder, when a shelf holding files from there is opened again after a restart.

## Build

```bash
Scripts/build.sh release --run
```

Needs Xcode's command line tools (Swift 6). `Scripts/package.sh` builds the notarized disk image, `Scripts/screenshots.sh` retakes the pictures in `docs/` from made-up shelves, and `docs/NOTES.md` explains how the app works inside.

## Licence

MIT.
