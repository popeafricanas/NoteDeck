# NoteDeck
 
A menu-bar notes app for capturing requests during calls and checking them off through the day.
Native Swift/SwiftUI + AppKit, macOS 14 or later. Separate from SiteDeck.
 
## Run it from Xcode
 
1. Open `NoteDeck.xcodeproj`.
2. Pick the **NoteDeck** scheme and **My Mac**, then press **⌘R**.
3. Look for the checklist icon in the menu bar. NoteDeck has no Dock icon; everything starts from that icon or the shortcuts.
## Install it so it runs without Xcode
 
From the `NoteDeck` folder in Terminal:
 
```bash
xcodebuild -project NoteDeck.xcodeproj -target NoteDeck -configuration Release SYMROOT="$PWD/build"
cp -R build/Release/NoteDeck.app /Applications/
open /Applications/NoteDeck.app
```
 
The first time NoteDeck runs from **Applications**, it turns on **Open at login**. You can turn that off in Settings.
 
## Using it
 
**Menu-bar icon**
- **Add Note…** (default ⌃⌥N) opens the quick-add popup over whatever you're doing, including a full-screen call.
- **Open App** (default ⌃⌥O) opens the main window on top of whatever you're in, including full-screen apps. The green button (or ⌃⌘F) makes it fill the screen.
- You can change both shortcuts in **Settings…**. They work from any app.
**Quick-add popup**
- The cursor starts on a checkbox. Press ↩ for the next checkbox, and ⌫ on an empty one to remove it.
- **Label** and **Issue** are optional. ⇥ / ⇧⇥ move between fields.
- Paste (⌘V) or drag images in. Use the **Code** button for a code line.
- **⌘↩** adds the note and **Esc** cancels.
- Notes are added like this:
  - Same label, same day: the lines go into that day's note, under the Issue as a bold heading.
  - New day (after midnight): a fresh note starts for each label.
  - Different label, or a blank one: the lines go into that label's own note. Blank labels go under "No label".
**Main window**
- The sidebar has **New Note** (⌘N), **Open Items**, and notes grouped by Today / This Week / Last Week / month. Each note shows "x of y open".
- **Open Items** lists every unchecked item from every note, oldest first. Click an item to jump to it.
- The label filter at the bottom of the sidebar applies to both the note list and Open Items.
- Each line is a checkbox, text or code block. Switch with the toolbar or ⇧⌘L / ⇧⌘T / ⇧⌘K.
  - ↩ starts a new line of the same kind.
  - ↩ on an empty checkbox turns it into a text line.
  - ⌫ at the start of a line turns it back into text, or joins it to the line above.
- Checked items get a line through them and turn grey. They stay in the note.
- Formatting: font, size, colour, bold (⌘B), italic (⌘I), underline (⌘U), strikethrough (⇧⌘X). Code blocks are always plain monospace.
- Pasting several lines of text makes several checkboxes, with "- " and "• " markers removed.
- Images show as thumbnails. Click one, then press **Space** for Quick Look. Press ⌫ to remove it, or right-click for more options.
- Right-click a note in the sidebar to delete it.
## Where things are saved
 
Everything stays on this Mac in `~/Library/Application Support/NoteDeck/`:
 
- `notes/` holds one JSON file per note.
- `images/` holds copies of the images you add.
- `settings.json` holds your shortcuts.
## Known limits in this first prototype
 
- NoteDeck has no Dock icon and doesn't show in ⌘-Tab. The main window can't get a full-screen Space of its own.
- Each line is its own block, so you can't drag-select across several lines.
- Undo (⌘Z) works within a line. It doesn't undo joining, splitting or deleting lines.
- Code blocks have no syntax colouring yet.
- Images you add to the popup and then cancel stay in the `images` folder.
 