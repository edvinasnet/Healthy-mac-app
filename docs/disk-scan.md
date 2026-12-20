# Disk Scan

Finds what fills the disk, especially folders that tools generate and can regenerate
(dependency installs, build output, download caches), which pile up across many projects.

## Scope

| Scope | Walks | Shown as |
|---|---|---|
| **Home** | your home folder | real paths |
| **Entire Disk** | `/System/Volumes/Data`, the writable data volume (users, apps, `/Library`, `/private`, `/opt`, `/usr/local`, system-managed assets) | firmlinked paths such as `/Users/…`, `/Applications/…` |
| **Folder…** | any folder you pick | real paths |

The read-only, sealed system volume isn't scanned: it can't be changed and is the same on
every Mac.

## One pass — `DiskScanner.scan`

Each folder is read with `getattrlistbulk` (`DiskScan/BulkDir.swift`): one system call
returns the names, types, sizes, dates and link counts of hundreds of entries at once.

- Symlinks are never followed. Folders are opened with `O_NOFOLLOW`, so a folder swapped for
  a link while the scan runs is not entered either.
- The walk stays on one volume: mount points and anything with another device id are skipped
  (external drives, network mounts, Time Machine and other APFS volumes).
- **Parallel:** the subfolders of the top 4 levels each get their own task (a Swift task
  group), and so do the top 4 levels inside every generated folder such as `node_modules`.
  Deeper levels run inside the task that reached them. Reading file metadata is what takes
  the time, and the disk serves several readers much faster than one. Each task counts into
  its own totals and hands them over in batches, so tasks rarely wait for each other.

Sizes are **allocated** sizes, so sparse files (Docker's disk image) and iCloud files that
aren't downloaded count only what they really use. Hard-linked files (link count above 1) are
counted once, tracked by file id. Because folders are walked in parallel, *which* of two
folders sharing a hard-linked file gets its size can differ between scans; totals don't.

### Bounded memory

A full tree of millions of entries would take gigabytes, so the tree is pruned while walking:

- When a folder finishes, child folders under **1 MB** are merged
  into the parent's `hiddenCount` / `hiddenSize` ("N smaller items" in the Explorer).
- Files under **25 MB** are never stored as nodes, only added to their folder's size.
- Inside a detected generated folder (for example `node_modules`) no nodes are created at
  all; sizes are summed into that folder.

Measured on a developer folder with 2.15 million files (15-core Mac, warm cache): about 9 s,
against 43 s for a single-threaded walk; the kept tree was 4,469 nodes, about 2 MB.

### Unreadable folders

Folders that can't be opened and entries whose attributes can't be read (permission denied,
mostly protected app data without Full Disk Access) are counted and shown as "N items
unreadable". Their parents still close correctly.

### Progress and cancel

The cancel flag is checked at the start of every folder, so a scan stops promptly. Every
4,000 entries a task hands its counts over and, at most every 150 ms,
reports files, bytes and the current folder to the UI. A cancelled scan keeps the partial
results.

## Generated & caches — `JunkRules`

### Project folders (by name + marker file)

A folder name alone isn't enough (`build` and `target` are common names), so most rules
also need a **marker** next to or inside the folder:

| Folder | Needs | Kind |
|---|---|---|
| `node_modules` | `package.json` next to it | node_modules |
| `.next` | `package.json` / `next.config.*` | Next.js build |
| `.nuxt`, `.output` | `nuxt.config.*` | Nuxt build |
| `.svelte-kit` | `svelte.config.js` / `package.json` | SvelteKit build |
| `.angular` | `angular.json` | Angular cache |
| `.expo` | `app.json` / `package.json` | Expo cache |
| `target` | `Cargo.toml` or `pom.xml` | Rust / Maven build |
| `build`, `.gradle` | `build.gradle(.kts)` / `settings.gradle(.kts)` | Gradle build |
| `build`, `.dart_tool` | `pubspec.yaml` | Flutter / Dart build |
| `Pods` | `Podfile` | CocoaPods |
| `.build` | `Package.swift` | SwiftPM build |
| `cmake-build-*` | `CMakeLists.txt` | CMake build |
| `.venv`, `venv`, `env`, `.virtualenv` | `pyvenv.cfg` **inside** | Python virtualenv |
| `.turbo`, `.parcel-cache`, `.pytest_cache`, `.mypy_cache`, `.ruff_cache`, `.tox`, `.terraform`, `.zig-cache`, `DerivedData` | nothing (the name is specific enough) | various |

### Global caches (by path)

`~/.npm/_cacache`, Yarn, pnpm store/cache, Bun, pip, uv, Homebrew, Gradle caches, Maven
`~/.m2/repository`, Cargo registry, Go modules and build cache, CocoaPods, Xcode DerivedData,
Archives and iOS DeviceSupport, simulator caches, Playwright/Puppeteer browsers, JetBrains
caches, and AI model stores (`~/.cache/huggingface`, `~/.ollama/models`, labelled as large
re-downloads).

Only folders of **1 MB or more** are listed. Once a folder matches, nothing inside it is
matched again (no `node_modules` inside `node_modules`).

### Using the list

- Each row shows the project folder, the kind, the **last-modified age** (orange after 30
  days) and the size. Hover for the restore hint ("Restore with npm install"…).
- Filter by kind, sort by size or oldest first.
- **Select unused > 30 days** ticks folders in which no file changed for 30 days, usually
  projects you haven't touched. The age is the newest file anywhere inside the folder. Xcode
  archives, AI models and the Maven repository are never ticked by this button.
- Nothing is ticked automatically.

## Large files

Files of **100 MB or more**, largest first, with hints for known types:

- `Docker.raw`: shrink with `docker system prune` or in Docker settings; don't delete it.
- System-managed assets under `/System/…` (simulator runtimes): remove them in Xcode →
  Settings → Components. The safety guard blocks deleting them here.
- Ollama / Hugging Face models, iOS backups, simulator data, disk images, firmware, archives.

## Explorer

Browse the pruned tree with a breadcrumb to jump back. Two layouts, switched at the top right:

- **Map** (default) – a treemap: every item in the folder is a tile whose area is its share of
  the folder, so the biggest space users are obvious at a glance. Up to 40 items of at least
  0.4% get their own tile; the rest share one "N smaller items" tile. Orange marks an item
  that takes more than half of the folder, purple a generated folder, teal a file; a stronger tint means a bigger share.
- **List** – rows sorted by size with a bar and percentage of the parent.

Click a folder to open it. The context menu offers Reveal in Finder, Copy Path and Move to
Trash / Delete in both layouts. Generated folders are marked with their kind and aren't
expanded (their contents weren't stored).

The tile layout is `Treemap.layout` (`DiskScan/Treemap.swift`), a squarified treemap: tiles
are placed in rows along the shorter side of the remaining space, and a row is closed as soon
as adding the next tile would make its worst tile less square.

## Deleting

All three tabs use the same `Remover` as the uninstaller (see
[privileges-and-safety.md](privileges-and-safety.md)): safety guard, Trash or permanent delete,
one admin prompt for root-owned items. After deletion the item is removed from the tree and its
size is subtracted from every parent folder, so totals stay correct without rescanning.

Moving `node_modules` to the Trash is instant (a rename), but space is freed only after you
empty the Trash. Choose **Delete Permanently** to free it immediately.
