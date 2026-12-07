# AGENTS.md

## What this is
- A macOS SwiftUI client for the Navidrome / Subsonic API, built as a Swift Package. It is NOT the Navidrome server.
- Four targets in `Package.swift`: `NavidromeClient` (library: HTTP client, API models, cache) and `Klopydrome` (executable SwiftUI app, macOS 14.0+) plus `NavidromeClientTests` / `KlopydromeTests`. `Klopydrome` depends on `NavidromeClient`.
- Ignore `.build/` (artifacts), `dist/` (release zips), and `vendor/` (audio engine fork).

## Project Structure & Core Subsystems
- **`Sources/NavidromeClient/`** (flat): Subsonic/Navidrome API client library, decoupled from SwiftUI.
  - Networking: `SubsonicClient.swift` (Subsonic REST, token/salt auth, `formPost`), `Endpoints.swift`, `NavidromeAPI.swift` (native `/api` with JWT: playlists, smart rules, shares, cover upload), `TransportHealth.swift` (failure classification, circuit breaker).
  - Models: `Models.swift`, `PayloadModels.swift`, `PlaylistModels.swift`, `LyricsModels.swift`, `SubsonicError.swift`.
  - Disk cache: `CacheManager.swift` (+ `CacheManager+Eviction.swift`) — `covers` / `streams` / `metadata` under `~/Library/Caches/NavidromeSwift`, size limits with oldest-first eviction, protected (offline) stream keys, and an in-memory artist discography cache (25 artists).
- **`Sources/Klopydrome/`**: macOS SwiftUI app (macOS 14.0+). `Assets.xcassets/` and `Resources/` (`en.lproj`, `ru.lproj`, `Licenses.json`, `PrivacyInfo.xcprivacy`) stay at the target root; all Swift code lives in one level of domain folders:
  - `App/` — entry point, `MainView`, toolbar, sidebar, command palette, server connection sheet, titlebar helpers.
  - `State/` — `AppState` (central `@Observable`) and its focused extensions (`+Playback`, `+Connection`, `+Navigation`, `+HealthMonitor`, `+ServerProfiles`, `+Cache`, `+Offline`, `+OfflineCaching`, `+OfflineMutations`, `+LibraryCache`, `+LibraryPersistence`, `+Playlists`, `+PlaylistLoading`, `+PlaylistDuplicates`, `+SmartPlaylists`, `+DownloadQueue`, `+TrackDownload`, `+Stars`, etc.), `ConnectionState`, `NetworkMonitor`, `ServerConfig`, `ServerProfile`, `KeychainStore`.
  - `Audio/` — `Player` (+ queue, seek, shuffle, preload, crossfade, transcode-seek, Now Playing extensions); engines `MPVPlaybackEngine` (libmpv) and AVFoundation (`Player+AVPlayer`); `CrossfadeMath`, `PlaybackLoudness` (ReplayGain, silence trim), `PlaybackVolume`, `AudioOutputDevices` (CoreAudio output selection & exclusive mode), `AudioFileValidator`.
  - `PlaybackUI/` — `PlayerLCDView`, transport controls, volume sliders, `QueuePanelView`, mini player (`MiniPlayerView`, `MiniPlayerPanelController`).
  - `Library/` — Home / Offline Home, Artists, Genres, Favorites, Songs, Search, `LibraryHeader`, album/artist/genre/song detail views, and info/share sheets.
  - `Playlists/` — playlists browser and detail (regular + smart), `CreatePlaylistModal`, server-backed smart playlist preview & editor.
  - `Lyrics/` — `LyricsView`, `KaraokeLineView`, `LyricsStore`, LRC parsing, scroll animation.
  - `Menus/` — single-source context menus (song, album, artist, playlist, add-to-playlist, Go To) and `SongActionContext`.
  - `DesignSystem/` — `Theme` (`AMFont`, `AMColor`), shared components (`Components.swift`), skeletons (`SkeletonKit`), shimmer, `SongTable`, `SongRow`, compact song grid, media cards, pills, detail scaffolding.
  - `Artwork/` — `CoverArtStore` (in-memory `NSCache` over `CacheManager` `.covers`), `CoverArtView`, cover resolution, Quick Look.
  - `Offline/` — offline models, migration, repository protocol, SwiftData implementation, mutation queue.
  - `Transfers/` — `TrackDownload`, `DownloadTask`, `URLSessionDownloadTask` downloads (`FileDownloadDelegate`), `DownloadsPopoverView`, `TrackDropDestination`, file export and drag-out, audio tag writers (FLAC, ID3v2, M4A).
  - `Settings/` — Settings window tabs, shares manager.
  - `Utilities/` — localization (`L10n`), licenses, memory pressure, `ScrollGate`, `DiagnosticsReport`, `TrackNotificationCenter`, `NSAlert+Suppressible`, Discord Rich Presence, small helpers.
- **`Tests/`**: `NavidromeClientTests/` (client, auth, URL building, decoding, cache) and `KlopydromeTests/` (player, offline, cache, UI logic).
- **`scripts/`**: `build-mpvkit-audio.sh` (libmpv), `build-app.sh` (app bundle), `lint.sh` (SwiftLint gate), `package-release.sh` (releases).
- New files go into the matching domain folder; never add Swift files to the `Sources/Klopydrome/` root.

## Setup & Toolchain
- Run `./scripts/build-mpvkit-audio.sh` once on checkout to build the Libmpv framework for the audio engine fork in `vendor/MPVKit-Audio`.
- `swift test` needs **full Xcode** (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`). `build-app.sh` and `lint.sh` handle this automatically.
- Note on sandboxed CLI: SwiftPM module caching in `/var/folders` and `.git/index.lock` creation may require bypassing the sandbox (`BypassSandbox: true`) when building, testing, or committing via tool commands.

## Delegate research to subagents
- Delegate self-contained research and analysis to subagents instead of doing it in the main thread: file hunts, cross-file impact analysis, and evaluating options/tradeoffs.
- Keep work in the main thread only when the full context matters (editing, deciding the final shape of a change, synthesizing results).
- Ask a subagent to return a concise, actionable summary — then verify its key claims yourself before acting.

## Surgical diffs & codebase footprint (No refactor sprawl)
- **Fix strictly the reported defect**: Make the smallest possible surgical intervention. Target the 1–3 files directly responsible for the symptom. Never patch symptoms in multiple caller files when fixing a bug.
- **Zero opportunistic refactoring**: Never rewrite neighboring methods, change unrelated architecture, add unprompted background tasks/prefetchers, or "clean up" adjacent code while fixing a bug.
- **Do not alter cross-module contracts unless unavoidable**: If a defect is reported in the app UI, solve it in `Klopydrome`. Do not touch `NavidromeClient` (changing public APIs, actor isolation, or model protocols) unless the client library itself is demonstrably broken.
- **Question expanding diffs immediately**: If a bugfix starts touching 4+ files or cascading across layers, stop: you are likely addressing symptoms in multiple downstream places instead of fixing the root cause locally.
- **Distinguish bug fixes from system unification**: While bug fixes must remain strictly localized to 1–3 files at the root cause, systemic improvements and architectural unifications must be applied cohesively across all consumer screens at the shared-entity level (see Deep system unification below).

## Root cause first, workarounds last
- Diagnose the root cause first and fix the cause. Never layer a behavior-changing wrapper over the UI to mask a bug.
- Workarounds only when the user explicitly allows them: small, tightly scoped, documented inline with why the root fix isn't possible, and re-applied on cadence if the system undoes it.

## Rely on native API (API-first consistency)
- **Prioritize native Subsonic/Navidrome API endpoints**: Never build client-side synthetic workarounds or multi-request cascades (e.g. querying search to reconstruct discographies or assembling shelves piecemeal) when the server provides a dedicated endpoint (`getStarred2`, `getAlbumList2`, `getTopSongs`, `getArtistInfo`).
- **Minimize request bursts**: Avoid issuing cascades of round-trips to replicate server logic locally. Group or reuse existing payloads wherever possible.
- **Client-side fallbacks only for genuine QoL features**: Custom local processing or fallback requests are allowed ONLY when the server API genuinely lacks the capability and the feature is an explicit user-facing QoL requirement (e.g. offline synthesis, duplicate addition protection, client-side sort preferences).

## Build, test, run
- `swift build` — compile check; run after any change.
- `swift test` — XCTest suite. Filter a single test: `swift test --filter <TestCase>`.
- `./scripts/build-app.sh [--release] [--arch arm64|x86_64|universal] [--no-test] [--no-lint]` — builds via Xcode into `.build/app/Klopydrome.app` (ad-hoc signed by default without hardened runtime, supports optional `SIGN_IDENTITY`/`SIGN_KEYCHAIN`, hand-embeds `NavidromeClient.framework`, runs `swift test` and `swiftlint lint --strict` unless skipped). Prefer over bare `swift run` so macOS activates the app properly.

## Version control & release
- **All changes to the working tree must be committed.** When completing any unit of work, commit it before moving on. There should be no uncommitted changes left behind.
- **Commit hygiene**: Intermediate commits exist for local rollback during active exploration. Before completing a task or submitting for review, squash and rebase unpushed fixup/revert commits into clean, logical conventional commits.
- Write concise, conventional commit messages. Do not push unless explicitly asked.
- Release flow: Makefile `make package` / `make dist` (`scripts/package-release.sh`). Releases are cut by bumping `VERSION`, committing, tagging `vX.Y.Z`, and pushing branch + tag to trigger CI.
- Pre-release commit hygiene: audit commit history since last tag, clean up throwaway fixups/reverts, and get explicit user approval before shipping.

## Cross-module gotchas
- Shared types (`AuthMode`, `SubsonicConfig`, `SubsonicSong`, `SubsonicEnvelope`, `CacheManager`, `CacheKind`) live in `NavidromeClient`. There is no re-export: every `Klopydrome` file that uses client types must `import NavidromeClient` explicitly.
- Client internal helpers (`buildURL`, `authQueryItems`, `md5Hex`, `randomSalt`) are accessible to tests via `@testable import NavidromeClient`.

## Language / architecture
- Package uses `swiftLanguageModes: [.v5]`. Shared state uses `@Observable` + `@MainActor` (macOS 14), view-local state uses `@State`/`@Bindable`. Do not introduce strict-concurrency-only APIs.
- `AppState` is injected via `.environment()`. `ServerConfig` is persisted; passwords live in Keychain via `KeychainStore`.
- Caching: `CacheManager` (disk, `~/Library/Caches/NavidromeSwift`) is the only disk cache; `CoverArtStore` keeps an in-memory `NSCache` on top of its `.covers` store, and `AppState` keeps in-memory library/detail caches persisted to `.metadata`.
- **NavigationSplitView detail navigation must use in-memory history**: Never nest a `NavigationStack` inside the `NavigationSplitView` detail column. All detail sub-pages route through `app.nav.history: [Destination]` and `app.navigateBack()`.
- **Detail views must fill all space**: Every detail view inside `DetailColumn` must specify `.frame(maxWidth: .infinity, maxHeight: .infinity)` before `.safeAreaInset` is applied.
- Crossfade: equal-power gains (`Audio/CrossfadeMath.swift`) applied across two `MPVPlaybackEngine` instances in `Audio/Player+Crossfade.swift`; gapless next-track preload in `Audio/Player+Preload.swift`. There is no Automix feature: crossfade settings persist under legacy `automix*` keys in `State/ServerConfig.swift` — do not rename them (Codable/UserDefaults compatibility).
- **Cross-version macOS parity & backwards compatibility (macOS 14.0+)**:
  Because the app supports macOS 14.0+ while development typically occurs on newer macOS releases, always account for platform-level discrepancies between OS versions:
  - **Window chrome & titlebars**: Older releases like Sonoma inject backdrop materials (`NSVisualEffectView`) and baseline separators across unified toolbars that can bleed into full-height sidebars.
  - **SwiftUI layout & safe areas**: Modifiers such as `.contentMargins` or `.searchable` placement interact differently with AppKit scroll views across major versions; verify that layout rules do not introduce double-insetting or jumpiness on the minimum deployment target.
  - **Framework capabilities**: System frameworks (AVFoundation, CoreMedia) have evolving codec and container support across macOS versions; verify codec and playback capabilities against the baseline OS rather than assuming newer host behavior.

## Code comments & readability (Zero comment bloat)
- **Code must be self-documenting**: Express intent through clear, concise naming of types, variables, and functions. Do NOT add docstrings (`///`) or inline comments (`//`) that simply restate what the code already says.
- **Forbidden**:
  - Tautological comments on properties (e.g. `/// Track duration`, `/// User preference for shuffle`).
  - Obvious step comments (e.g. `// Set up player`, `// Remove track`).
  - Gratuitous `// MARK: - ...` separators for 2–3 line sections or self-evident properties.
- **Allowed only by exception**:
  - Non-obvious C-interop caveats or unsafe pointer lifecycles (e.g. Libmpv C API specifics).
  - Mathematical and audio formulas (e.g. ReplayGain / equal-power crossfade math).
  - Low-level system workarounds (e.g. AppKit event tap quirks, pipe-offset audio seek limitations).

## Architectural discipline (KISS & DRY)
- **Single source of truth for core flows**:
  - All playback initiation must route through a single authoritative entry point in `AppState` (`app.play(...)`), which handles offline filtering, starting index resolution, and player state dispatch. Individual views and menus MUST NOT duplicate offline filtering or index recalculation.
  - Queue operations on `AppState` (`playNext`, `playLater`, `removeFromQueue`, `clearQueue`) must share one implementation (`enqueue` / batch removal); single-item overloads only forward to the collection version.
  - Playback source context is restricted strictly to `.album`, `.playlist`, and `.smartPlaylist`. Do not re-introduce synthetic or ad-hoc source types.
- **No overengineered crutches**: Avoid multi-timer cascades, synthetic data reconstruction, or speculative fallback logic. Keep the control flow direct, linear, and predictable.
- **Rule of Three & Anti-Over-Abstraction**:
  - Do not create generic wrapper views (`<Header: View, Content: View>`) or closure-soup helpers for 1–2 call sites or to wrap 6–10 lines of plain SwiftUI.
  - Keep component initializers to ≤5 parameters (use a compact `Style` preset or keep plain SwiftUI); never duplicate 10+-parameter `where Accessory == EmptyView` initializers.
- **Discoverable file placement**:
  - Never dump unrelated types, model extensions, or `extension AppState` at the bottom of a UI or `Menus/` file to reduce file count.
  - Any helper type used in only one file MUST be `private`.
- **Verify hidden runtime contracts before deleting code**:
  - Before removing any AppKit bridge, event monitor, lock, or side-effecting step, `grep` all consumers and trace the full runtime path.
  - Sacred invariants that must never be broken:
    - `TitlebarPassThrough` + `TitlebarButtonDragMonitor` are required so volume slider and LCD drags work in `.fullSizeContentView`.
    - `AudioMetadataWriter.inject` is required when writing `.streams` cache files because `TrackFilePromiseDrag` passes `cachedURL` directly to Finder as `.fileURL`.
    - `MiniPlayerPanelController` uses native `contentAspectRatio = 1:1` when collapsed, and `resizeIncrements = 1×1` + `detailHostHeightConstraint` at priority `490` (`< .windowSizeStayPut`) with `sizingOptions = []` when the drawer is open.
- **High-frequency SwiftUI & `@Observable` discipline**:
  - Never mutate `@State` or `@Observable` properties on every `player.currentTime` tick (4–25 Hz) or per-frame `CADisplayLink`/scroll callback.
  - Never mutate an `@Observable` stored property inside its own `didSet` (use a backing value struct like `BoundedCache`).
  - Never animate `.blur(radius:)` with a long `.spring(...)` across multiple rows — animate blur separately with a short `.easeOut`.
- **Accurate capability gating vs blanket restrictions**: When a feature, format, or codec is genuinely unsupported in the current environment (e.g. on older macOS versions or under a specific audio engine), clearly reflect that in the UI by disabling the control rather than letting the user trigger a doomed action. However:
  1. Strictly scope the restriction to the genuinely affected OS versions or configurations (e.g. via `#available(...)`), never disabling features for users on newer systems where they work natively.
  2. Verify that the SwiftUI control actually reflects the disabled state in AppKit (for example, AppKit `NSPopUpButton` does not cleanly render `.disabled(...)` on individual menu items).
  3. Never silently mutate user settings in `.onChange` without explicit user intent or visible feedback.
- **Auto Layout & NSHostingView Container Geometry**:
  - When hosting scrollable SwiftUI views (`ScrollView`, `List`, `LazyVStack`) in an `NSHostingView` inside an AppKit clipping container or drawer:
    1. **Never leave `NSHostingView` unconstrained in the scroll axis**: An unconstrained height (`bottomAnchor >= clipHost.bottomAnchor` without an explicit upper bound) causes SwiftUI to report its entire content height (e.g. 20,000+ pt for 400+ rows) as fitting size. This causes `ScrollView.bounds.height == content.height`, completely breaking `LazyVStack` virtualization (eagerly realizing all rows) and destroying scrollability (rubber-banding at 0 without scrolling).
    2. **Never tie `NSHostingView.bottomAnchor` to `clipHost.bottomAnchor` with `.required` equality during resize animations**: An equality constraint steals space from sibling views. If siblings have 1:1 aspect ratio constraints (such as square artwork), Auto Layout shrinks their width, collapsing the window into an un-resizable miniature pill.
    3. **The established drawer pattern**: Bound the hosted view's height to the intended target height (`heightAnchor.constraint(equalToConstant: targetHeight)` at priority 490 — strictly below `.windowSizeStayPut` / 500 so Auto Layout never caps `NSWindow` vertical resize) with `sizingOptions = []` and `bottomAnchor.constraint(greaterThanOrEqualTo: clipHost.bottomAnchor)`. The clipping host masks content during transitions without squeezing adjacent views, capping window height, or allowing unbounded height growth.
- **Scroll Virtualization & Large Collection Performance**:
  - In `ScrollView` + `LazyVStack`, avoid allocating temporary enumerated arrays (`ForEach(Array(list.enumerated()), id: \.offset)`). Use index ranges (`ForEach(0..<list.count, id: \.self)`) or stable identifiers (`id: \.id`).
  - Never attach `NotificationCenter` listeners (e.g. `ScrollGate` observers) or allocate class-based hover trackers inside individual row views (`QueueTrackRow`, `SongRow`). Hover state must remain strictly view-local (`.onHover { hovering = $0 }` or `.scrollGatedHover($hovering)`).
  - **Streaming API Ingestion & Table Virtualization**: During background streaming or incremental search ingestion (`search3`, library sync), throttle UI table view updates to at most once per second (1 Hz) to prevent layout thrashing and continuous cell mounting during user scrolling. Fast-path cache/download checks with O(1) lookups before touching disk.

## UI conventions & Design System
- **Mandatory reuse of core UI assets — never invent custom duplicates:**
  - `SongTable` (`DesignSystem/SongTable.swift`): full tabular song list with sorting and columns (used in Songs browser and Genre detail).
  - `SongRow` (`DesignSystem/SongRow.swift`): standard track row for detail lists (Album, Playlist, Artist, Favorites, Downloads).
  - `CompactSongsSection` / `CompactSongColumn` (`DesignSystem/CompactSongsGrid.swift`): 3-row Apple Music-style compact song blocks/shelves.
  - `LibraryHeader` (`Library/LibraryHeader.swift`): standard library/playlist top bar with sort/filter menu and native expandable `NSSearchField`.
  - `AlbumGridView` (`Library/AlbumGridView.swift`), `ExpandableAlbumShelf` (`DesignSystem/ExpandableAlbumShelf.swift`), `HorizontalShelf` (`DesignSystem/Components.swift`), and `AlbumCard` (`DesignSystem/AlbumCard.swift`): standard square album tiles and shelves with hover play/actions.
  - `ContentPillGrid` + `PlaylistPillCard` / `ArtistPillCard` / `AlbumPillCard` / `SongPillCard` (`DesignSystem/ContentPillCard.swift`): 8pt continuous radius, 40pt artwork thumbnail. Search "Top Results" MUST reuse these canonical pills from Home Quick Access rather than inventing divergent search cards.
  - `SkeletonKit` (`DesignSystem/SkeletonKit.swift`): unified shimmer loading skeletons (`SkeletonSongList`, `SkeletonCardShelf`, `SkeletonCardGrid`, `SkeletonCompactSongColumn`, `SkeletonPillCard`).
  - `DetailScaffoldKit` (`DesignSystem/DetailScaffoldKit.swift`): shared `DetailUnavailableView` (empty/error states), `LastFMText`, `InfoMetaRow`, and `InfoSheetFooter`.
- **Context actions have ONE source of truth (`Menus/`):**
  - Playlist actions: `PlaylistContextMenuItems` in `Menus/PlaylistMenu.swift`.
  - Song actions: `SongActionItems` in `Menus/SongMenu.swift` (+ `Menus/SongMenu+AppKit.swift` for `NSTableView`, sharing `Menus/SongActionContext.swift`).
  - Album actions: `AlbumContextMenuItems` in `Menus/AlbumMenu.swift`.
  - Artist actions: `ArtistContextMenuItems` in `Menus/ArtistMenu.swift`.
  - Navigation menu: `Menus/GoToMenu.swift`.
- **Hit targets are larger than visual glyphs:** Keep padding inside the label and add `.contentShape(Rectangle())`. Action buttons and ellipsis menus must have square, generous hit targets (24–28pt), never restricted to the tiny glyph bounds.
- **No verbose text clutter (self-sufficient, concise UI copy):** Feature names, buttons, menu items, and toggles must be strictly concise and explain their intent on their own. Longer wording is only acceptable when it directly removes ambiguity. Avoid explanatory subtitles under checkboxes/toggles, prose descriptions, and gratuitous hover text (`.help(...)`) on labeled controls — they create visual noise that degrades interface readability. Use standard macOS nouns over verbs ("Offline Mode", "Network"). Standard, concise tooltips remain appropriate only for icon-only controls where meaning is not self-evident.
- **Deep system unification (component coherence):** Ensure components operate collectively through shared sources of truth. Architectural and visual improvements must apply across all related screens at the shared-entity level, rather than being patched ad-hoc in isolated views. Fragmented logic, duplicate components, and divergent user flows are unacceptable.
- **Typography & Font Hierarchy in Track Rows & Applets:**
  - In track rows (`QueueTrackRow`, `CompactSongRow`, `SongRow`, popover lists), Title and Subtitle share equal base font size (`.callout` or 12pt). Visual hierarchy MUST be expressed through font weight (Title: `.medium` or `.semibold` vs Subtitle: `.regular`) and color contrast (`.primary` vs `AMColor.secondaryText`), NEVER by shrinking the subtitle to miniature `.caption` or `.caption2`.
  - **Header Action Buttons (Play / Shuffle pills)**: Action buttons in Album/Playlist detail headers must strictly use `AMFont.actionPill` (14pt, `.semibold`) and icon `AMFont.actionPillIcon` (13pt). Never shrink action button labels to miniature body or caption sizes.
  - **Tile & Count Metadata**: Subtitles displaying item counts (e.g. "%d albums", "%d songs") in Artists and Genres tiles must strictly use `AMFont.rowSubtitle` with `AMColor.secondaryText`. Arbitrary hardcoded point sizes (`9pt`, `10.5pt`) are forbidden.
  - All typography styles must reference semantic styles (`AMFont`) or standard dynamic type scales rather than arbitrary hardcoded point sizes.
- **Consistent Active Track & Hover Presentation:**
  - Active playing track state must be uniform across all row components:
    1. Title text tinted with `AMColor.accent`.
    2. Artwork shows speaker/playing badge overlay.
    3. Row selection / hover uses neutral translucent highlight (`Color.primary.opacity(0.08)` or `AMColor.sidebarSelection`), NEVER a solid full-row colored accent fill that clashes with surrounding rows.
    4. Subtitle remains neutral secondary text (`AMColor.secondaryText`).
- **Card Container & Skeleton Unification:**
  - Standard media cards (Album, Playlist, Smart Playlist) must use the shared card container: 6pt continuous corner radius, 1:1 aspect ratio artwork, 2-line title limit with line reservation, and secondary owner/artist line.
  - Skeletons and loading states must exclusively use `SkeletonKit` (`SkeletonSongList`, `SkeletonCardShelf`, `SkeletonCardGrid`, `SkeletonCompactSongColumn`, `SkeletonPillCard`). Private placeholder structs with static non-shimmer rectangles are forbidden.
- **Low Power Mode & Energy Conservation**:
  - Disable infinite decorative animations (such as continuous shimmer sweeps in `DesignSystem/Shimmer.swift` and `DesignSystem/Components.swift`) when `ProcessInfo.processInfo.isLowPowerModeEnabled`.
  - In Low Power Mode, cap cover art loading resolution to `.low` (240px) to prevent memory and GPU spikes during rapid scrolling.
- **Lint gate**: `./scripts/lint.sh` runs `swiftlint lint --strict` (warnings fail): file 500 lines, type body 300, function body 50, cyclomatic complexity 10, 5 parameters. Near a limit, extract into an extension file in the same folder rather than raising thresholds.

## Localization & Branding
- Every user-visible string MUST be localized (`Localizable.strings` in `en.lproj` and `ru.lproj`). Flag hard-coded strings.
- **English canonical keys only**: All localization keys in Swift code MUST be in English (e.g. `"Show".localized`, `"Quick Access".localized`). Never write Russian string literals as localization keys in Swift source files (e.g. forbidden: `"Показать".localized`).
- **1:1 key parity**: `en.lproj/Localizable.strings` and `ru.lproj/Localizable.strings` must maintain exact 1:1 key parity. `en.lproj` must never contain Cyrillic keys.
- Do not use the app brand name in locale strings. Use generic wording ("Кэш приложения" / "Application cache", not "Кэш Klopydrome"), or parameterize via `L10n.format("About %@", appName)`.
- **Keep third-party & audio technical terms untranslated**: Do NOT localize verbatim field names from untranslated external portals or standard audio/codec terms (e.g., `"Discord Application ID"`, `"ReplayGain"`, `"Lossless"`, `"Opus"`, `"FLAC"`, `"MP3"`, `"M4A (AAC)"`) — translating them makes external settings harder to locate.
- **Reuse canonical strings & semantic unification**: Avoid adding bespoke, one-off localization keys for single narrow occasions or edge-case errors. Prioritize reusing existing canonical strings (`"Playback Error"`, `"Unavailable"`, `"Connection Failed"`, `"Cancel"`). When introducing new localization keys, formulate them as reusable, generalized phrases that can serve multiple related contexts and screens across the app.

## Deterministic & headless-CI testing
- Tests must pass on headless CI (GitHub Actions `macos-26`) regardless of system language, region, display, or audio hardware:
  - Never call `orderFront` / `orderFrontRegardless` / `makeKeyAndOrderFront` / `runModal(` / `NSApp.activate` / `SecItemAdd`, initialize `libmpv`/CoreAudio hardware, make real network calls, or hardcode `/Users/...` paths in tests (enforced by `ArchitectureFitnessTests`).
  - **Never assert on localized UI string literals**: assert underlying domain state, enums, or numeric values instead of formatted strings (e.g. `player.isCrossfading == true` rather than `"Crossfade · 3 s"`), or match against `L10n.format(...)`.

## Mandatory pre-commit verification
1. `./scripts/lint.sh` — 0 violations (`swiftlint lint --strict`).
2. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` — all tests green (including `ArchitectureFitnessTests` and `LocalizationIntegrityTests`).
3. `./scripts/build-app.sh --no-test` when changing UI or project structure.
4. Clean `git status` — commit all work cleanly (do not push unless explicitly asked).
