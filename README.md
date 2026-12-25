# Lucent

<p align="center">
  <strong>A native macOS file manager crafted with SwiftUI and Liquid Glass.</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README_ZH.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/sunp8741/Lucent/releases"><img src="https://img.shields.io/github/v/release/sunp8741/Lucent?style=flat-square" alt="Release"></a>
  <a href="https://github.com/sunp8741/Lucent/actions/workflows/release.yml"><img src="https://img.shields.io/github/actions/workflow/status/sunp8741/Lucent/release.yml?style=flat-square&label=release%20build" alt="Release Build"></a>
  <img src="https://img.shields.io/badge/macOS-15.0%2B%20(Liquid%20Glass%20on%2026%2B)-000000?style=flat-square&logo=apple" alt="macOS 15.0+">
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Intel-blue?style=flat-square" alt="Apple Silicon & Intel">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sunp8741/Lucent?style=flat-square" alt="MIT License"></a>
</p>

![Main Interface](docs/screenshot-main.png)

---

## Features

- **Multi-Tab, Multi-Window & Workspaces**
  - Native macOS segmented tab bar with independent history stacks, selections, and column depth per tab, plus last-tab protection and configurable default new-tab directories.
  - Open multiple independent windows (`⌘N`); closing a window keeps the app running in the background.
  - Save and restore multi-tab **Workspaces** (`⇧⌘S`) for different projects.
- **Dual-Pane Browsing (`⌥⌘D`)**
  - Side-by-side dual panes with independent view modes and sorting per pane; switch active pane focus instantly with `Tab`.
- **Four View Modes with Per-Folder Memory**
  - **List (`⌥⌘2`)**: Sortable columns (Name, Date Modified, Size, Kind), draggable column widths, and expandable folder trees with full action parity (select, copy, preview, drag, context menu).
  - **Icons (`⌥⌘1`)**: Adaptive grid with cached Quick Look content thumbnails.
  - **Columns (`⌥⌘3`)**: Cascading Miller columns with keyboard navigation.
  - **Gallery (`⌥⌘4`)**: Large preview header with a filmstrip thumbnail bar below.
  - Folders always sort ahead of files; view mode and sort preferences are remembered per directory.
- **Command Palette (`⌘K`)**
  - Fuzzy quick jump across folders, tabs, workspaces, and actions with frecency ranking and a customizable shortcut with built-in conflict detection.
- **Built-in Content Preview (`Space`)**
  - Zero third-party dependencies — built entirely on Apple system frameworks:
    - **Images**, **PDF** (PDFKit continuous scrolling), **Word** (`doc`/`docx`/`rtf`), **Excel** (`xlsx`/`xlsm` multi-sheet tables), **Plain Text & Source Code** with syntax highlighting (including auto-formatted JSON), **Folders**, and fallback to system Quick Look (`QLPreviewView`).
- **Archive Browser, Compression & Extraction**
  - Inspect archive contents directly without extracting first.
  - Compress files/folders into `.zip` with automatic conflict numbering; extract `zip`, `tar`, `tar.gz`, `tgz`, `tar.bz2`, `tbz2`, and `tar.xz` archives.
- **Dual-Engine Search (`⌘F`)**
  - Dedicated search window combining Spotlight indexing with live filesystem traversal.
  - Search within the current folder, current workspace, global directories, or a chosen folder; match by filename and/or text content; filter by kind (Folder, Image, Document, Audio, Video, Archive, Code).
- **Release Space (Disk Storage Analyzer & Cleanup)**
  - Visual disk usage overview and categorized cleanup scanner (caches, installers, old downloads, duplicates, app leftovers) with safety guards, hard whitelists, symlink/TOCTOU checks, and undo support.
- **Connect to Server (`⌘E`)**
  - Built-in Bonjour LAN discovery and mounting for **SMB**, **WebDAV**, and **FTP** file servers.
- **Menu Bar Popover & Recent Files**
  - Optional menu bar status item providing quick access to recent files and actions.
- **Native Inspector (`⌘I`) & Finder Tags**
  - Right-hand inspector panel showing detailed metadata and Finder color tag dots.
- **Complete File Operations & Clipboard**
  - Copy (`⌘C`), Cut (`⌘X`), Paste (`⌘V`), Move Here (`⌥⌘V`), **Paste Clipboard Images or Text directly as files**, background transfer manager with conflict resolution sheet, Undo (`⌘Z`), Inline Rename & Batch Rename (find/replace, prefix/suffix, sequential numbering with live preview), Duplicate, Copy Path (`⌥⌘C`), Move to Trash (`⌘⌫`), Immediate Delete (`⌥⌘⌫`), system Share sheet, Open in Terminal, and custom external commands (e.g., `code .`).
- **Live FSEvents Refresh & High Performance**
  - Real-time filesystem watching across all open tabs, dual panes, and expanded list folders.
  - Background directory loading, bounded caches, and native virtualized views — tested smoothly on 20,000-item directories (see benchmark reports in [`docs/`](docs/)).
- **Customizable & Bilingual UI**
  - Full **English** and **Simplified Chinese (简体中文)** localization with in-app language switching.
  - Reorderable right-click context menu, customizable sidebar items and favorites, Full Disk Access status indicator, and optional takeover of other apps' *"Reveal in Finder"* requests.
  - Designed for **macOS 26 Liquid Glass** with clean native fallbacks on **macOS 15 Sequoia**.

---

## Screenshots

| Dual-Pane Browsing (`⌥⌘D`) | Command Palette (`⌘K`) |
| :---: | :---: |
| ![Dual-Pane Mode](docs/screenshot-dual-pane.png) | ![Command Palette](docs/screenshot-command-palette.png) |

| Release Space (Storage & Cleanup) | Built-in Code Preview (`Space`) |
| :---: | :---: |
| ![Release Space](docs/screenshot-release-space.png) | ![Content Preview](docs/screenshot-preview.png) |

<details>
<summary>More: Settings Panel (6-Section Sidebar)</summary>
<br>

![Settings Panel](docs/screenshot-settings.png)

</details>

---

## Installation & Running

### Option 1: Download Prebuilt Release (Recommended)

Download the matching build for your Mac from [GitHub Releases](https://github.com/sunp8741/Lucent/releases):

| Architecture | Mac Models | Artifacts |
| --- | --- | --- |
| **ARM64** | Apple Silicon (M1 / M2 / M3 / M4+) | `Lucent-<version>-arm64.dmg` / `Lucent-<version>-arm64.zip` |
| **x86_64** | Intel Macs | `Lucent-<version>-x86_64.dmg` / `Lucent-<version>-x86_64.zip` |

Verify file integrity (optional):

```bash
shasum -a 256 -c SHA256SUMS.txt
```

> **First-Launch Gatekeeper Notice:** Releases are ad-hoc signed without a paid Apple Developer notarization certificate. If macOS displays *"FileManage.app is damaged and can't be opened"* or *"cannot be opened because the developer cannot be verified"*, drag `FileManage.app` into `/Applications` and clear the quarantine attribute once:
>
> ```bash
> xattr -cr /Applications/FileManage.app
> ```

### Option 2: Build & Run with Xcode

#### Requirements

- **Runtime:** macOS 15.0 (Sequoia) or later *(Liquid Glass effects activate automatically on macOS 26+)*
- **Build Tools:** Xcode 26 or later *(macOS 26 SDK is required to compile `#available(macOS 26, *)` Liquid Glass APIs)*

#### Steps

1. Clone the repository:
   ```bash
   git clone https://github.com/sunp8741/Lucent.git
   cd Lucent
   ```
2. Open `FileManage.xcodeproj` in Xcode.
3. Select the `FileManage` scheme and press `⌘R` to build and run.

*(The project uses Xcode File System Synchronized Groups — adding or removing Swift files under `FileManage/` requires no manual `.pbxproj` edits.)*

### Option 3: Build & Run via Command Line (`xcodebuild`)

```bash
git clone https://github.com/sunp8741/Lucent.git
cd Lucent

# Build Release for Apple Silicon (arm64)
xcodebuild -project FileManage.xcodeproj -scheme FileManage \
  -configuration Release -arch arm64 ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build

# Or build Release for Intel (x86_64)
xcodebuild -project FileManage.xcodeproj -scheme FileManage \
  -configuration Release -arch x86_64 ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build

# Launch the built app
open build/Build/Products/Release/FileManage.app
```

---

## Keyboard Shortcuts

| Action | Shortcut |
| --- | --- |
| Command Palette (Quick Jump) | `⌘K` *(customizable)* |
| New Window | `⌘N` |
| New Tab / Close Tab | `⌘T` / `⌘W` |
| Previous / Next Tab | `⇧⌘[` / `⇧⌘]` |
| Switch to Tab 1–9 | `⌘1` – `⌘9` |
| Save Current Workspace | `⇧⌘S` |
| Toggle Dual-Pane Mode | `⌥⌘D` |
| Switch Dual-Pane Focus | `Tab` |
| Icons / List / Columns / Gallery View | `⌥⌘1` / `⌥⌘2` / `⌥⌘3` / `⌥⌘4` |
| Back / Forward / Enclosing Folder | `⌘[` / `⌘]` / `⌘↑` |
| Go to Folder / Edit Path Bar | `⇧⌘G` / `⌘L` |
| Connect to Server | `⌘E` |
| Home / Desktop / Documents / Downloads / Apps | `⇧⌘H` / `⇧⌘D` / `⇧⌘O` / `⌥⌘L` / `⇧⌘A` |
| Refresh / Toggle Hidden Files | `⌘R` / `⇧⌘.` |
| Search | `⌘F` |
| Quick Look Preview | `Space` |
| Open Selection / New Folder | `⌘O` (or `Return`) / `⇧⌘N` |
| Show / Hide Inspector | `⌘I` |
| Copy / Cut / Paste / Select All | `⌘C` / `⌘X` / `⌘V` / `⌘A` |
| Move Clipboard Items Here | `⌥⌘V` |
| Copy Path | `⌥⌘C` |
| Undo File Operation | `⌘Z` |
| Move to Trash / Delete Immediately | `⌘⌫` / `⌥⌘⌫` |

---

## Permissions

The app runs without App Sandbox so it can browse arbitrary volumes and directories:

- **Files & Folders / Full Disk Access:** macOS prompts when first accessing Desktop, Documents, or Downloads. To browse protected directories and system locations, grant permission in **System Settings → Privacy & Security → Full Disk Access** (accessible directly from **Settings → General** inside the app).
- **Automation (Finder):** Required only if you trigger Finder's native Get Info via AppleScript.
- **Local Network:** Used by *Connect to Server* to discover SMB, WebDAV, and FTP servers via Bonjour.

---

## Project Structure

```text
.
├── FileManage/
│   ├── App/                 # App entry point, global state, menu commands, windows, menu bar controller
│   ├── Models/              # File entries, directory loader, browser state, tabs, settings, shortcuts
│   ├── Services/            # File actions, transfer engine, preview, search, archive, cleanup, networking
│   ├── Views/               # SwiftUI views (list/icon/column/gallery, dual pane, preview, settings, etc.)
│   ├── Assets.xcassets/     # App icon and assets
│   ├── Localizable.xcstrings# English & Simplified Chinese string catalog
│   ├── en.lproj/            # English InfoPlist strings
│   └── zh-Hans.lproj/       # Simplified Chinese InfoPlist strings
├── Tests/                   # Standalone Swift test suites
├── Benchmarks/              # Performance & memory benchmark harness and baseline data
├── docs/                    # Screenshots and performance analysis reports
├── .github/workflows/       # GitHub Actions CI & automated ARM64/x86_64 release workflow
├── FileManage.xcodeproj/    # Xcode project
└── Info.plist               # Bundle metadata and document type declarations
```

---

## Known Limitations

- Multi-selection and drag-in copy are supported; drag-to-move between arbitrary external destinations is still limited.
- Built-in Excel preview extracts cell values and text to render tables; cell background colors, merged cells, and custom date/currency formatting are not preserved.
- Built-in Word preview preserves core layout and tables; complex floating objects and comments may differ from Microsoft Word.
- *"Reveal in Finder"* takeover relies on the global `NSFileViewer` preference and requires restarting running apps to take effect; on macOS 26.4+, some third-party apps may bypass forwarding.
- Do **not** remove the `public.data` (`AllFiles`) document type declaration in `Info.plist`: sandboxed apps (such as WeChat) validate this entry before forwarding reveal requests.
- Taking over double-clicking folders via `public.folder` / `LSHandlers` is restricted by modern macOS and therefore not exposed.

---

## License

Released under the [MIT License](LICENSE).
