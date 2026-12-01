# Notch Clipboard

macOS menu-bar app (Swift, SwiftUI, AppKit). Hovering the notch opens a clipboard
history panel. Built with plain `swiftc` (no Xcode project), targets macOS 14.

## Layout
- Top-level `*.swift`: logic. `NotchClipboard.swift` is the app delegate (hover,
  open/close, Spaces, status menu). `ClipboardStore` captures and saves clips,
  `ClipboardModel` feeds the views, `ClipCategorizer` talks to Apple's on-device
  model, `AccentColor` is the user's colour (any hex; `AccentShade` keeps hue,
  strength and brightness for the picker), `PanelSurface` rebuilds a lost window,
  `ImageFiles` writes image clips as PNGs to ~/Pictures/Notch Clipboard.
- `components/`: every SwiftUI view. Reuse these; new UI goes here too.
- `*Tests.swift`: one small executable per area, run by the scripts below.
- `sources.zsh`: shared source lists, plugin path and `-target` for all scripts.
- `docs/redesign-plan.md`: agreed 1.2 design (replaced in parts by 1.3).
- `docs/plan-1.3.md`: 1.3 spec and decisions, built and installed.
- `docs/handoff-prompt.md`: exact state of the 1.3 work and what is left.
- `demo/`: Remotion demo film (67 s) on the owner's live wallpaper, dark mode. The panel is drawn
  from the components' numbers; the camera keeps the notch at top centre. `npm run setup` (fonts,
  symbols, wallpaper; not in git), `npm run render` writes `demo/out/`. Story in `src/script.ts`.
- 1.3 files: `CategoryList` (list, tabs, edit draft), `ClipSorting` (model sorting),
  `ClipSelection` (Select mode picks).

## Commands
- `./build.sh`, `./install.sh` (installs to ~/Applications and restarts it).
- `./test.sh` unit tests (`./test.sh ImageFilesTests` runs one); `./test-ui-inputs.sh` native clicks on a test panel
  (`palette` or `settings` as argument runs only those; run only what you changed);
  `./test-saved-removal.sh`, `./test-presentation.sh`; `./test-live.sh` drives the
  installed app and moves the real pointer; `./test-spaces.sh` opens windows.

## Rules
- Top-left filters: All, Text, URLs, Numbers, Images, auto-classified by Apple Intelligence.
  Saved is a stackable bookmark toggle icon on the top right, left of the colour picker.
  Copying or picking an already-saved clip again never adds it back into recent history.
- Categories are user data (1 to 10, names up to 20), starting Work, Personal, Creative
  (no Reference). More hides when 3 or fewer categories exist so Search widens. Add/Edit
  categories lives in Settings under Save images as files. Clicking a row's chip opens a
  modal to switch or create a category; manual picks stay locked across auto re-sorts.
- FoundationModels is weak-linked; guard with `#available(macOS 26, *)`.
- Select mode joins multiple text clips with newlines. Selecting multiple images arms
  `ImageBatchPaster` (requests Accessibility once on first install) to rapidly paste each
  image in order on Cmd+V with no separator, repeating until something new is copied.
- Image thumbnails float a larger preview beside the cursor on hover (isolated in
  `HoverPreviewState` to avoid redrawing rows) and smoothly expand on click with crisp
  spatial parting (no blur), clearing hover instantly. High-res preview cache clears on close.
- Tests never touch the real clipboard (`NSPasteboard.withUniqueName()`), the
  real model (`categorizer: nil` or a fake) or real defaults (a UUID suite).
- Rows show no type icons (image thumbnails only), one clickable category chip, a compact
  right trio of eye (hide behind custom label; hidden images show `resources/hidden-cat.jpg`
  with hover/expand disabled while still copying the real content), delete trash, and bookmark
  buttons, and support dragging clips out of the notch. Category tabs sit right of search,
  text only. Reorder history is off by default.
- Screenshot OCR uses Apple's built-in Vision framework (`VNRecognizeTextRequest`, fast mode)
  off the main thread so Search matches words inside copied images; saved images persist OCR text.
- Global hotkey `Cmd + /` (`GlobalHotKey` via Carbon) toggles the panel open/closed. While open,
  `i`/`k` and `Up`/`Down` move focus, `j`/`l` and `Left`/`Right` switch categories, `q`/`e` switch
  top-left filters, `s` toggles Saved view, `Option + s` saves/unsaves, `Option + d` deletes,
  `/` focuses Search, `Return` picks (and auto-pastes when Auto-paste is on), `Shift + Return`
  picks multiple into Select mode, and `Esc` dismisses overlays then closes. Hotkey-opened panels
  stay open while the outside cursor stays still and close on outside cursor move, outside click, or Esc.
- Settings: Reorder history, Save images as files, Auto-paste (all three off by default),
  Add/Edit categories (plain text, no icon), Quit.
- Accent picker: default `#D4CFCF` (Stone), 9 presets (Stone first, white last), hex box,
  shade square, hue bar. Any colour.
- Light on resources: the loop runs at 120 Hz only while the panel is open or the pointer is
  within 160 pt of a notch, else 10 Hz (`MonitorSchedule.interval`); the clipboard is checked
  twice a second. History has no size limit.
- UI tests type before any `screenImage`: screencapture takes keyboard focus away.
- Icon colour checks in UIInputTests read the screen (`screenImage`): offscreen
  `cacheDisplay` paints the palette symbol white under the panel clip.
- Git: main on github.com/anubhav-qt/notch-clipboard (public, MIT), tags v1, v1.1 and v2 (app version in `build.sh`). `release/` (ignored) holds each zip and sha256, made with `ditto`.
