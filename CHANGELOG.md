# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.0] - 2026-12-15

### Unreal Engine 5.8.4 Support & Lyric Line Auto-Expiry
- **Unreal Engine 5.8.4 Support (`buildid 27311835` / `CL-37209`)**: Bundled fresh upstream `RE-UE4SS` `69732ea2` (`UEPseudo` `d4c0e0b2`, `0` local C++ patches — both `"ByteProperty"` `FName` verification and `DoScan` retry sleep are now upstream), tuned `UE4SS-settings.ini` (`MajorVersion = 5`, `MinorVersion = 8`, `bUseUObjectArrayCache = false`, `HashTables` `Murmur64`), and added `UE4SS_Signatures/ProcessLocalScriptFunction.lua` (`RVA 0x16D9260`) to override UE4SS's `CallCount == 3` heuristic broken by UE `5.8.4`'s MSVC tail-call `JMP` from `ProcessInternal`.
- **Verified Live on UE 5.8.4**: Verified end-to-end across Startup, Main Menu, The Encore hub, Infinite Disco gameplay, synced lyrics, Results HUD, PB/XP leveling, and `F4`/`F6` overlays (**0 crashes**, **0 Lua errors**, **0.17ms** avg tick across `4,270` ticks, **0** slow events across hot `lyrics_tick`/`hud_draw`/`combat_poll`/`lyrics_draw` stages, **321 songs** cataloged including **45** playable built-in tracks with *Jingle Bells*).
- **Lyric Line Auto-Expiry (`config.lua`, `lyrics/lyrics_engine.lua`, `lyrics/lyrics_handler.lua`)**: Added `LYRICS_MAX_LINE_SEC = 8` (`0` = unlimited) so active lyric lines and translations automatically clear after `8` seconds with no newer line, hiding the lyrics pill (`Visibility.HIDDEN`) on trailing song outros and long instrumental breaks with zero per-tick allocations.
- **Clean-Install Upgrade Note (from `v0.4.x` / UE `5.7.4`)**: Remove old `dwmapi.dll` and `ue4ss/` (preserving `ue4ss/Mods/Marquee/Scripts/data/` if keeping PB history, XP profile, and local `.lrc`/`.offset` files) before extracting `Marquee-v0.5.0.zip` so stale `MinorVersion = 7` configs and UE `5.7.4` signatures do not remain.

## [0.4.47] - 2026-12-02

### Translation Readability & Combat Comfort
- **Strict 2-line height budget (`config.lua`, `lyrics/lyrics_handler.lua`)**: Added `LYRICS_HIDE_NEXT_ON_TRANS = true` so default `"sub"` mode shows `Original (20pt white)` + `English (16pt upright warm cream-gold)` on translated cues while collapsing `Next`, eliminating 2↔3 row height jumping across bilingual tracks.
- **Live mode hotkey (`main.lua`, `lyrics/lyrics_handler.lua`)**: Bound **`Shift + F2`** (`BindGameThreadModifiedKey` using exact modifier-key equality so bare `F2` is never triggered) to cycle `"sub"` → `"en_top"` (hero English on top + muted original below) → `"replace"` → `"off"` mid-song with a non-blocking status readout and lazy `.en.lrc` attachment (`lyrics_engine.AttachTranslations`).
- **Combat typography, backdrop & visibility cache (`lyrics/lyrics_hud.lua`, `config.lua`)**: Styled `Lyrics_Trans` as upright `16pt` (`skew = 0`) warm cream-gold `(1.0, 0.94, 0.74, 0.96)` with `2px` black outline and `Top = 3` row padding over a darker `LYRICS_BG_ALPHA = 0.52` backdrop pill; added Lua visibility caching (`M._nextVis`) for `Lyrics_Next` to skip empty `ToFText("")` allocations.
- **Load-time outlier guardrails (`utils/hud_utils.lua`, `lyrics/lyrics_engine.lua`, `config.lua`)**: Added UTF-8 word-boundary truncation `hud_utils.ClipWords(s, n)` (`LYRICS_TRANS_MAX_CHARS = 64`) plus a secondary-subtitle flash filter (`LYRICS_TRANS_MIN_DUR_SEC = 0.75`, `LYRICS_TRANS_MAX_CPS = 40`) in `"sub"`/`"en_top"` while keeping full clamped lines for `"replace"`.
- **Diagnostics & Docs (`main.lua`, `README.md`)**: Added `trans` and `transMode` fields to `F5` diagnostics and documented `Shift + F2` and all comfort settings in `README.md`.

## [0.4.46] - 2026-12-02

### Changed

- **Cached Playthrough `F4` Progression Snapshot & Staggered Boot Scans (`handlers/progression_handler.lua`, `main.lua`, `lyrics/lyrics_handler.lua`, `imgui/progress_hud.lua`)**:
  - Cached resolved Playthrough `UObject*` handles (`PagodaProgressionScope`, `AbilityCounter`, `SongCompletion`, `Collection`, `Value`) and immutable `Definition.StateDefs` requirement specs per scope so repeated `F4` opens validate pointers via static `pcall(call_is_valid, obj)` and read live state directly with zero `FindAllOf` scans and zero inline closures.
  - Unconditionally invalidated scope/handle caches on `M._watchedScopeObj` address changes, `ReceiveEndPlay`, `ResetPlayerAttributesForRespawn`, and world transitions (while keeping `bUseUObjectArrayCache = false`).
  - Staggered boot/hub progression discovery (`progression_handler.StepDiscovery()`) to at most one `FindAllOf` per `PRE_GAME` tick, prevented same-tick co-scheduling with `DumpCatalogManifest()`, and populated `progression_handler.SetBuiltinSongs()` from the catalog scan independently of `LYRICS_ENABLED` to eliminate duplicate `PagodaSongCatalogSubsystem` scans.
- **Hidden/Paused Tracker HUD `ToFText` Skip (`handlers/hud_handler.lua`)**: Evaluated tracker visibility (`IsTrackerVisible and not isSongPaused()`) before calling `in_game_progress_hud.Update()` in `SyncInGame()` and refreshed immediately when `F3` toggles the tracker back ON in `UpdateModStatus()`, eliminating idle `ToFText`/`SetText` calls while keeping `combat_stats.Poll()`/`Accumulate()` running unconditionally.
- **Zero-Allocation `20 Hz` Lyrics Metadata Check (`lyrics/lyrics_handler.lua`)**: Replaced `make_meta_sig()` pipe-delimited string concatenation in `Tick()` with direct scalar field comparisons (`SongUniqueID`, `AssetPath`, `SongName`, `GetGameMode()`), preserving mode-override and asset-swap detection with zero per-tick string allocations.

## [0.4.45] - 2026-11-30

### New Features — Optional English Translation Subtitles (`<stem>.en.lrc`)

- **Bilingual / non-English `.en.lrc` sidecar support (`config.lua`, `lyrics/lyrics_store.lua`, `lyrics/lyrics_engine.lua`, `lyrics/lyrics_hud.lua`, `lyrics/lyrics_handler.lua`)**:
  - Added `LYRICS_TRANSLATION_MODE` (`"sub"` = original/romanized + English subtitle below; `"replace"` = replace active/upcoming lines when a translation exists; `"off"` = ignore `.en.lrc`) and `LYRICS_TRANS_FONT_SIZE = 14`.
  - Added binary (`"rb"`) `lyrics_store.LoadTranslationLrc(loadedStem, key)` checking `<loadedStem>.en.lrc` first and falling back to `<key>.en.lrc` when a mode override lacks its own sidecar.
  - Added an `O(N)` two-pointer timestamp merge (`<= 0.08s`) in `lyrics_engine.Load()` (skipping blank cues and case-insensitive identical lines) and zero-allocation `cur, nxt, cursor, trans, nextTrans` returns from `lyrics_engine.At()`.
  - Added `Lyrics_Trans` between `Lyrics_Current` and `Lyrics_Next` in `lyrics_hud` with dirty-checked `SetText(ToFText(...))` and cached visibility (`COLLAPSED` when blank so English-only songs/lines take zero vertical space).

### Bug Fixes & Polish

- **UTF-8-safe `F6` Career Stats truncation (`utils/hud_utils.lua`, `imgui/stats_hud.lua`, `imgui/progress_hud.lua`, `main.lua`)**: Added shared UTF-8-aware `hud_utils.Clip(s, n)` preventing mid-codepoint slicing on Japanese/CJK song titles (verified in-game), plus `log.warn` error logging on `F4`/`F6` toggles.
- **`F4` Page 2 unlock classification (`handlers/progression_handler.lua`, `imgui/progress_hud.lua`)**: Enforced exact primary UClass filtering (`PagodaProgressionChallenge`, `PagodaProgressionCosmeticItem`, `PagodaProgressionMemorabilia`, `PagodaProgressionPlayerUpgradeItem`, `PagodaProgressionJukeBoxSong`, `PagodaProgressionUnlockable`) so inner `PagodaProgressionCounter` sub-objects never spoof locked Challenge rows or toasts; skipped defaults with empty `StateDefs`; added single-tag condition hints, `Challenges: C/T` summary counts, and the `UNLOCK PROGRESS` heading.
- **Boss health bar clearance (`config.lua`)**: Lowered `LYRICS_POS_Y` from `60` to `112` so top-center lyrics sit cleanly below Story Mode boss health bars at 1080p (verified in-game on Dahlia).
- **`F3` HUD toggle logging (`main.lua`)**: Added `[F3] tracker HUD ON/OFF` logging to `UE4SS.log`.

### Documentation

- Expanded `README.md` with a 6-image in-game screenshot gallery, `F3`/`F4`/`F6` notes, and translation config docs, and added §3a to `docs/IMPORTER_LRC_SPEC.md` specifying `<stem>.en.lrc`.

## [0.4.44] - 2026-11-29

> **Verified In-Game**: Tested on the November 2026 Steam build (`PagodaSteam-Win64-Shipping.exe`, UE 5.7.4) across a 356-second / 5,293-tick session with **0 crashes**, **0.103ms average tick cost**, **0 post-boot slow Marquee ticks**, and **319 songs** cataloged (`55/55` built-in tracks exporting `fmodEvent`), including synced playback on _La Pantera (Radio Edit)_ and _Faith_ plus `F4` progression tracking.

### New Features — Progress & Unlocks Panel (`F4`) & Live Toasts

- **3-page spoiler-free Progress & Unlocks panel (`handlers/progression_handler.lua`, `imgui/progress_hud.lua`, `main.lua`, `README.md`)**:
  - **Page 1 (`BUILT-IN SONGS`)**: Tracks completions across all 44 playable built-in tracks (`UIVisibility ~= 2`, combining Infinite Disco save scopes, `PagodaProgressionSongCompletion`, and live in-session clears) with `[ ]` remaining / `[x]` cleared checkmarks, play counts, and best star ratings while masking hidden Jukebox tracks (`JukeBoxSongState == 0`).
  - **Page 2 (`UNLOCKS & MILESTONES`)**: Surfaces visible locked unlock requirements (`cur / target` resolved from `AutoSetTrigger.Condition` trees, strictly hiding `Hidden = 0` and `LockNoInfo = 1` items as well as non-progress achievements) alongside 10 all-time career summary counters.
  - **Page 3 (`ABILITY & ENEMY COUNTERS`)**: Displays all 8 core combat moves, spoiler-free unlocked/used boss & special abilities (`Windmill`, `Block`, `Bass Invader`, `Chain Lightning`, `Singularity`, `Vermillion Dance`, `Vermillion Retaliate`), and encountered boss/enemy defeats with a clear `Activations | Perfects (tracked independently)` legend.
- **Zero-hitch live progression toasts (`imgui/toast_hud.lua`, `handlers/progression_handler.lua`, `config.lua`)**: Added `PROGRESS_TOASTS_ENABLED = true` and a reusable queued top-right toast banner driven by cached `UObject*` pointers (`0` `FindAllOf` scans during gameplay; `1 Hz` / `0.5 Hz` checks plus `OnResults`) alerting on first-time built-in song clears, newly unlocked achievements/cosmetics/memorabilia/upgrades/challenges, visible `25/50/75/90%` unlock thresholds, and ability/defeat round milestones.

### Lyrics Alignment & Multi-Mode Support

- **O(1) cached game-mode classification (`utils/game_handles.lua`)**: Classifies maps once per transition into `"infinite"`, `"challenge"`, `"story"`, or `nil` via `game_handles.GetGameMode()`.
- **Optional scenario-override `.lrc` & `.offset` lookup (`lyrics/lyrics_store.lua`, `lyrics/lyrics_handler.lua`)**: Checks `<key>.<mode>.lrc` first at song start before falling back to `<key>.lrc`, and binds `F9`/`F10`/`F11` offsets to `<loadedStem>.offset`.
- **Catalog `fmodEvent` export (`lyrics/lyrics_handler.lua`, `lyrics/lyrics_store.lua`, `docs/IMPORTER_LRC_SPEC.md`)**: Exports each song's short `FMODEvent` name in `_catalog.jsonl` (`55/55` built-in tracks) so `dadtool-importer` maps FMOD `.bank` timelines directly.
- **Instrumental/loop preview clamping (`config.lua`, `lyrics/lyrics_engine.lua`, `lyrics/lyrics_handler.lua`)**: Added `LYRICS_NEXT_PREVIEW_MAX_SEC = 10` to suppress upcoming lyric previews during long instrumentals, dialogue sections, or Story/boss loops.
- **Song-change & sync diagnostics (`main.lua`, `lyrics/lyrics_handler.lua`)**: Also triggers metadata reloads when `AssetPath` changes, logs `mode` + loaded `.lrc` stem on load, and adds `Mode`, `LyricsKey`, `lrc`, `offset`, and live `TimelinePos` to the `F5` status dump.

### Documentation

- Recorded the `KismetTextLibrary:Conv_TextToString` `FMallocBinned2` fatal assert hazard (`0x00004000`) in `.cache/engine_limits.md`.

## [0.4.43] - 2026-11-28

> **Verified In-Game**: Tested on the November 2026 Steam build (`PagodaSteam-Win64-Shipping.exe`, UE 5.7.4) across a 12-minute / 10,869-tick session including a Japanese UTF-8 imported track (_Omoi - スノウドライヴ(01.23)_) with **0 crashes**, **0.103ms average tick cost**, only **2 total boot-only `FindAllOf` scans**, and **0 slow Marquee ticks after startup**.

### Performance & Polish

- **Eliminated `FindAllOf("PagodaMusicSubsystem")` transition spikes (`utils/game_handles.lua`)**: `PagodaMusicSubsystem` is `GameInstance`-scoped and persists across map/song transitions; added `_musicGiAddr` validation and stopped clearing `_music` in `RefreshWorldIfChanged()` and `ClearAll()` unless `includeGameInstance == true` or the handle becomes invalid (with a `1.5s` fallback cooldown). Reduced subsystem discovery scans from ~23×/session (`11–17ms` each) to once at boot, dropping `on_song_start` average cost from `11.4ms` to `0.25ms` (`0` slows).
- **Silenced `"No Song"` / `PS_BlandMilcho_150` placeholder reload spam (`lyrics/lyrics_resolver.lua`, `lyrics/lyrics_handler.lua`)**: added `IsPlaceholderSong(state)` filtering empty/`"No Song"`/`"Unknown"` titles and `PagodaMusicSubsystem.SilentSongAsset` (`PS_BlandMilcho_150`), guarded `Resolve()`, `OnSongStart()`, and `Tick()` cleanly (ending active lyrics if returning to placeholder), and updated the catalog boot log to reference `dadtool-importer`.
- **Standalone repository & README refresh (`README.md`)**: detached from the upstream fork network while retaining MIT attribution to hort / DiscoTracker, updated Steam binary paths (`PagodaSteam-Win64-Shipping.exe`) and `_catalog.jsonl` documentation, expanded config/diagnostics references, and moved the AI disclosure to the bottom section.

## [0.4.42] - 2026-11-28

> **Verified In-Game**: Tested across a 47-minute / 12-song session (Startup, Main Menu, The Encore hub, and Infinite Disco) with **0 crashes**, **0.101ms average tick cost** across 42,169 ticks, and **319 songs** dumped to `_catalog.jsonl`.

### Performance & Stability

- Added **`utils/game_handles.lua`**: O(1) cached `LocalPlayers[1].PlayerController` lookup, cached `World:GetAddress()` transition detection with precomputed map flags, cached `ScoreComponent`/`PlayerState`/`PlayerOnlyAttributeSet`/`PagodaMusicSubsystem`, and throttled `FindAllOf` fallbacks — eliminating steady-state `GUObjectArray` full-object scans.
- Consolidated 5 separate `LoopAsync` / `LoopInGameThreadWithDelay` timers into a **single unified GameThread scheduler** (`TICK_INTERVAL_MS = 50`) in `main.lua`, sharing playhead timeline reads between lyrics and combat stats, deferring catalog dumps out of active songs, and marshaling all keybinds (`F2`/`F3`/`F5`–`F11`) cleanly onto `ExecuteInGameThread`.
- Eliminated per-tick `ToFText`/`FText` engine leaks and closure allocations across `umg_factory.lua`, `in_game_progress_hud.lua`, `status_indicator_hud.lua`, `lyrics_hud.lua`, and `combat_stats.lua` via pre-allocated colors, cached font assets, dirty checks on text/color/visibility/opacity, static `pcall` helpers, `noAutoAdd` border parenting, and `IsAlive()` fast checks.
- Replaced `O(L^2)` byte-by-byte JSON string decoding in `utils/json.lua` with pattern slice concatenation, added RAM PB caching with immutable snapshot copies in `history_handler.lua` (preserving `"NEW HIGH SCORE!"` checks on PB runs), fixed double `OnResults()` execution (`__resultsHandled` guard) and peak `Multiplier` tracking, removed the hot-path `HandleComboCountChanged` hook, removed the unsafe `arr[i]` catalog fallback, switched remaining file writes (`leveling.lua`, `lyrics_handler.lua`, `log.lua`) to binary mode, and defaulted `LOG_LEVEL` to `"info"`.
- Fixed a `0xC0000005` (`FField::GetClass`) Use-After-Free crash on GC-destroyed UMG widgets across world transitions by guarding `RemoveFromParent` / notice TextBlock calls with `:IsValid()` (`lyrics_hud.lua`, `in_game_progress_hud.lua`) and clearing `lyrics_hud` cleanly via `lyrics_handler.OnWorldChanged()` when the world changes, plus polished boot `print()` newlines and deduplicated `[hud] current map` logs across `ClientRestart`.
- Applied 2 targeted local C++ patches to `RE-UE4SS`: changed `FName::FName` verification in `UE4SS/src/Signatures.cpp` from `"bCanBeDamaged"` to `"ByteProperty"` (eliminating ~943 retry scans / ~18s startup log spam) and added a 200ms sleep between `DoScan` retries in `Unreal/src/UnrealInitializer.cpp`.
- Tightened `UE4SS_Signatures/StaticConstructObject.lua` to uniquely match `StaticConstructObject_Internal` (`MainExe+0x15F9A70`), preventing the 8-thread AOB scanner from matching an unrelated prologue (`MainExe+0x2A58F50`) and crashing during engine init (`0xC0000005`).
- Fixed `lyrics_handler.DumpCatalogManifest()` to read `PagodaSongCatalogSubsystem.SongAssets` directly before falling back to `GetAllSongs()` (restoring `_catalog.jsonl` generation), short-circuited `"No Song"`/`"Unknown"` placeholder lyric loads in `OnSongStart`, replaced `ResultsHUD`'s outlined font spacer with a zero-glyph `Border` spacer to reduce Slate font atlas flushes, and switched boot/hook log dashes to ASCII `--`.

### Diagnostics (Hitch Autopsy)

- Added **`utils/perf.lua`**: enabled by default (`PERF_DEBUG = true` in quiet mode `PERF_VERBOSE = false`; zero overhead when disabled via **F7**), live toggle via **F7**, instant report dump via **F8** (and auto-dump on song end when enabled) to `data/_hitch_autopsy.log` with per-stage timing stats, operation counters (`findAllOf`, `staticFind`, `setText`, `toFText`, `diskRead`, `diskWrite`), Lua GC memory delta attribution, and a 64-slot hitch ring buffer distinguishing `MARQUEE(...)` spikes, `LUA_GC`, and `ENGINE_OR_UE_GC` main-thread stalls.

## [0.4.41] - 2026-11-12

### Changed

- **November 12 Steam Game Hotfix Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the November 12, 2026 Steam game hotfix (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.40] - 2026-11-09

### Changed

- **November 9 Steam Game Hotfix Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the November 9, 2026 Steam game hotfix (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.39] - 2026-11-04

### Changed

- **November 4 Steam Game Hotfix Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the November 4, 2026 Steam game hotfix (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.38] - 2026-11-03

### Changed

- **November 3 Steam Game Update Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the November 3, 2026 Steam game update (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.37] - 2026-10-14

### Changed

- **October 14 Steam Game Update Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the October 14, 2026 Steam game update (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.36] - 2026-10-08

### Changed

- **October 8 Steam Game Hotfix Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the October 8, 2026 Steam game hotfix (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.35] - 2026-10-01

### Changed

- **October 1 Steam Game Hotfix Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the October 1, 2026 Steam game hotfix (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.34] - 2026-09-29

### Changed

- **September 29 Steam Game Update Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the September 29, 2026 Steam game update (`PagodaSteam-Win64-Shipping.exe`). Verified binary integrity, debug symbols, and mod deployment (marked as untested pending in-game verification).

## [0.4.33] - 2026-08-25

### Changed

- **August 25 Steam Game Update Compatibility**: Recompiled custom UE4SS loader binaries (`UE4SS.dll` and `dwmapi.dll`) from source against the August 25, 2026 Steam game update (`PagodaSteam-Win64-Shipping.exe`). Verified stable gameplay, level transitions, and lyrics synchronization with zero crashes.

## [0.4.32] - 2026-08-21

### Fixed

- **Main Menu Background Music State Transition Crash**: Fixed a native crash (`0xc0000005` in `UnrealType.hpp:L2879` `TFieldIterator`) when returning to the Main Menu. The crash occurred because the menu background music (`DeadOrAlive`) was triggering in-game HUD and lyrics initialization inside `Level_MainMenu`. Separated hub status badge map detection (`IsHubWorld`) from general non-gameplay map detection (`IsNonGameplayWorld`), preventing menu maps from ever transitioning into the in-game tracking state.

## [0.4.31] - 2026-08-09

### Fixed

- **Challenge Level Property Reflection Crash**: Fixed a native crash (`0xc0000005` in `UnrealType.hpp:L2879` `TFieldIterator`) when loading challenges. The crash was caused by unsafe reflection property lookups on `PagodaChallengeGameStateComponent` during level load. Removed the unsafe component reflection check from `lyrics_handler.lua` in favor of safe map-name pattern matching.

## [0.4.30] - 2026-08-09

## [0.4.29] - 2026-08-09

### Fixed

- **Premature Startup Intro Map Transition Crash**: Fixed a native crash (`0xc0000005` in `FField.cpp:L634`) caused by prematurely triggering gameplay initialization while the game was still loading the intro credits movie (`L_Startup`). Expanded `HUB_NAMES` in `hud_handler.lua` to include all non-gameplay intro/menu/hub levels (`startup`, `main_menu`, `levelselect`, `divebar`, `encore`), and double-guarded the auto-transition check to only run when a valid, non-"Unknown"/"No Song" track is active.
- **Self-Healing Gameplay State & Lyrics Resolution**: Fixed an issue where lyrics and live HUD stats failed to display during gameplay because the session state remained stuck in `PRE_GAME`. Removed an invalid `:get()` call and overly strict `InPlaythrough` check on `ResetPlayerAttributesForRespawn`, and added a self-healing auto-transition to `IN_GAME` in `hud_handler.Sync()` whenever the player enters a non-hub gameplay map.

## [0.4.28] - 2026-07-04

### Fixed

- **Native Access Violation on UGC Challenge Check**: Fixed a critical native game crash (Access Violation `0xc0000005` in `FField::GetClass()`) when loading into Infinite Disco/Challenges with `LYRICS_DISABLE_ON_CHALLENGES` enabled. The crash was caused by unsafe `GetOuter()` and `GetClass()` calls on a stale/destructed `CurrentChallenge` object. Simplified the check to match by `CurrentChallenge:GetFName():ToString()` only, and resolved a configuration migration bug by defaulting the condition check to `== true` instead of `~= false`.

## [0.4.27] - 2026-07-04

### Removed

- **Stale Fever/Combo/Multiplier HUD Duplicate Widgets**: Removed the Fever, Multiplier, and Combo readouts from the live in-game progress HUD because they duplicate native game indicators. The live HUD now focuses purely on **BPM, PB, and Delta**—valuable new indicators not natively present during gameplay. Additionally, removed Fever from the post-song Results screen to treat it strictly as a spendable combat resource, rather than a grading score.

## [0.4.26] - 2026-07-04

## [0.4.25] - 2026-07-04

### Added

- **Configurable Perfect Streak Threshold & Out-of-Combat Gating**: Added `STREAK_THRESHOLD` to `config.lua` (defaulting to 0.90) so players can customize the precision required to build and maintain the Perfect Streak. Gated the streak reset logic to ignore movement and navigation hits (which have 0 sync) between combat arenas, preventing dashes/jumps out-of-combat from breaking active streaks.

## [0.4.24] - 2026-07-04

### Fixed

- **UE4SS FName Argument Overload Crash**: Fixed a critical crash where parameterless `FName()` constructor calls failed due to lack of a 0-argument constructor overload in this UE4SS release (resulting in `No overload found for function 'FName'`). Implemented `genUniqueName(prefix)` which generates unique string-based FNames dynamically using an auto-incremented counter, preventing construct errors and restoring HUD drawing.

## [0.4.23] - 2026-07-04

### Fixed

- **UMG Object Name Collision HUD Freeze**: Fixed a bug where playing a second song in the same level session without a map load (such as playing Remedy after another song) failed to create or update the in-game HUD. Replaced hardcoded FName constructor arguments with anonymous `FName()` calls, letting Unreal Engine assign unique object names and preventing GameInstance namespace collisions for resident widgets.

## [0.4.22] - 2026-07-04

### Optimized

- **Zero-Allocation Heartbeat & Lyrics Tickers**: Replaced inline closures inside the high-frequency tickers (`in_game_progress_hud` and `lyrics_hud` tick paths) with static, pre-allocated function delegates. This completely eliminates garbage collection memory churn during gameplay, resolving micro-stuttering and visual drag.

## [0.4.21] - 2026-07-01

### Added

- **Live Hit-Driven Perfect Streaks**: Refactored the Perfect Streak tracking to be driven directly by the game's `WBP_CombatScore:HandleComboCountChanged` event hook. The streak now increments by exactly 1 on every on-beat perfect hit (sync >= 95%) and immediately resets to 0 on a miss, replacing the timer-based tick count.

### Optimized

- **Instant Event-Based HUD Updates**: Configured the HUD to update instantly upon combo changes (hits or misses), providing immediate, zero-delay visual feedback for perfect hits and combo breaks.

## [0.4.20] - 2026-07-01

### Fixed

- **Subsystem Cache Stale Delays (Instant Transitions)**: Added a cache-clearing listener on song starts and level end-plays. When maps transition, stale `PagodaMusicSubsystem` handles are immediately dropped and re-fetched on the next tick, removing the 30-60 second lag/delay where the HUD waited for UE4's garbage collector to destroy the old map's subsystem instance.

## [0.4.19] - 2026-07-01

### Fixed

- **Indexability Check Crash**: Fixed a critical crash where resolving `obj.IsValid` inside the optimized `is_indexable` check threw an error outside of `pcall` if `obj` was a stale or null userdata wrapper. Replaced with a safe, static helper function passed directly to `pcall` to ensure all stale objects are caught gracefully without crashing the loops.

## [0.4.18] - 2026-07-01

### Fixed

- **HUD/Lyrics Crash (Reverted PlayerTick Hook)**: Reverted the experimental `APlayerController:PlayerTick` engine hook back to the standard thread-safe `StartGameThreadLoop` architecture. `PlayerTick` is a virtual C++ engine function and not a `UFunction`, meaning UE4SS could not hook it, causing the entire HUD and lyrics update ticks to silently fail to run.
- **Fixed Lag and Kept 100ms Response**: Maintained the optimized cache validation, local subsystem caching, and closure allocation savings, which completely resolves the original lag/delay issue when running on the standard `StartGameThreadLoop`.

## [0.4.17] - 2026-07-01

### Optimized

- **Removed LoopAsync Scheduling Lag (Zero Delay Ticks)**: Replaced the asynchronous worker thread `LoopAsync` loop driver with a direct engine-driven hook on `APlayerController:PlayerTick`. This runs both HUD syncs and lyrics playhead ticks directly on the game thread with zero OS scheduling latency, preventing the UI from freezing or lagging behind until key presses wake up the VM.

## [0.4.16] - 2026-07-01

### Added

- **Score Comparison in Performance Report**: Added a `Score` display line at the top of the Results screen's left column showing the final score alongside the cached personal best (PB) score for side-by-side comparison (e.g. `Score: 124,530 (PB: 120,400)`).

### Optimized

- **Instant HUD Response (100ms Update Rate)**: Lowered the HUD update interval (`HUD_UPDATE_INTERVAL_MS`) from 400ms to 100ms. Since the subsystem resolution and indexability checks are now cached and allocation-free, this provides real-time, lag-free HUD metric updates with zero impact on game performance.

## [0.4.15] - 2026-07-01

### Changed

- **Progress HUD Reordering**: Moved `Hype` row directly above `PB` and `Delta` for better metric groups.
- **Streak Value Format**: Updated sync streak text format from `X / Y` to `X (max Y)` to make it clear that Y is a personal best peak value rather than a target total.

### Optimized

- **Reduced Lua VM Allocations**: Replaced local wrapper closure creation inside `is_indexable()`/`is_valid()` with direct `pcall(obj.IsValid, obj)` calls, saving memory allocation churn and preventing garbage collection frame-hiccups.

## [0.4.14] - 2026-07-01

### Fixed

- **Framerate Chugging / Performance Optimization**: Replaced heavy world-matching subsystem checks (which ran expensive FindAllOf loops and userdata comparisons on high-frequency ticks, e.g. every 60ms) with lightweight cached checks.
- **HUD Pause Check Optimization**: Cached the subsystem reference inside `isSongPaused()` to completely avoid `FindAllOf` calls on the 400ms HUD loop heartbeat.

## [0.4.13] - 2026-07-01

### Fixed

- **Stale Music Subsystem References**: Resolved a bug where transitioning maps or loading new songs could cause the mod to read from stale, inactive `PagodaMusicSubsystem` instances. The subsystem queries are now world-aware and dynamically matching the active world.
- **HUD/Lyrics Missing or Invisible**: Fixed a bug where both the stats panel and the lyrics bar would fail to show up or update after certain transitions (such as playing songs with special UTF-8 names).
- **Text Library Crashes**: Added dynamic validation of the cached KismetTextLibrary CDO pointer to prevent stale pointer exceptions.
- **Clean Widget Re-creations**: Ensured that the three main HUD modules (`in_game_progress_hud`, `lyrics_hud`, and `status_indicator_hud`) call `Destroy` before creation to prevent UObject leaks and `FName` collision conflicts.
- **Robust UTF-8 File I/O**: Upgraded file operations in `history_handler.lua` and `lyrics_store.lua` to binary modes (`rb`/`wb`) to safeguard against encoding translation or Ctrl-Z EOF truncation on Windows.

## [0.4.12] - 2026-06-19

### Fixed

- **HUD Sync/Streak Freeze**: Fixed an issue where the live progress HUD (Sync and Streak rows) would stop updating or freeze on screen across song transitions. This was caused by caching local references to the game's `PlayerState` and `ScoreComponent`, which could point to stale C++ objects. The mod now queries these dynamically from the active `PlayerController` on each tick.

## [0.4.11] - 2026-06-19

### Added

- **Perfect Streak Live HUD Display**: Added a live `Streak` row to the in-game progress HUD showing the player's current sync streak (consecutive on-beat ticks >= 95% sync) against their peak sync streak for the run (e.g. `12 / 85`). Reuses already-polled sync fraction metrics for zero per-tick polling cost.
- **Dynamic Streak Success Feedback**: The Streak values dynamically turn green when the player is active and currently setting a new peak streak for the song, providing satisfying live visual feedback.
- **Live Song BPM Tracker**: Added a `BPM` row to the in-game progress HUD showing the song's tempo in beats per minute, queried once on song change (zero per-tick polling cost).

### Removed

- **Projected Star Rating (`Proj`)**: Reverted and removed all star rating projection and DataTable-querying logic from combat stats and the HUD, as dynamic star structures and UGC/custom song variances made projection unreliable and prone to thread freezes.
- **Heavy DataTable Memory Sweeps**: Removed the resource-heavy DataTable property iterations from the debug `F5` keybind to eliminate main game thread locking. The F5 keybind is now a lightweight, thread-safe status logger that prints active variables only.

## [0.4.10] - 2026-06-18

### Fixed

- **HUD Personal Best (PB) Render**: Resolved an issue where the HUD Personal Best (`PB`) readout would show `nil` or fail to display when transitioning to a new song. Re-fetching the cached PB is now dynamically triggered inside the metadata loop tick immediately upon identifying a song change.

## [0.4.9] - 2026-06-18

### Added

- **Dynamic Star Thresholds**: Implemented dynamic star score rating thresholds lookup from game memory. Matches active song keys and names fuzzy/case-insensitively, then queries loaded DataTables (`MusicParams.MusicParams` and challenge presets) dynamically to resolve actual thresholds, eliminating static guess fallbacks.

### Changed

- **F5 Keybind Simplification**: Reverted the slow, resource-heavy memory sweep on F5 to a lightweight status printer that logs active song metadata, resolved star thresholds, and live scores.

## [0.4.8] - 2026-06-17

### Changed

- Mod Stability Optimization: Completely removed the experimental graphical input overlay feature and its high-frequency background loops. Because standard Lua in UE4SS lacks thread safety, high-frequency asynchronous ticks (`LoopAsync`) caused memory races in the Lua virtual machine, leading to `ltable.c` access violations and crashes. Disabling and removing these loops guarantees 100% mod and game stability.

### Fixed

- Synced Lyrics on Challenges: Fixed the issue where synced lyrics loaded and ran out of sync on challenge maps. Changed map-name gate to a dual-mode check that performs a deep inspection of `PagodaChallengeGameStateComponent`'s `CurrentChallenge` object to distinguish a real challenge run (premade or UGC) from standard Infinite Disco play (Free Play). This allows lyrics to run on normal Infinite Disco play while skipping them during challenge runs.
- HUD Sync Loop Scoping Crash: Fixed a Lua runtime error (`attempt to call a nil value (global 'discoverStarThresholds')` in `combat_stats.lua` at line 157) that completely terminated the HUD sync loop on the first gameplay tick. Relocated `discoverStarThresholds` above `M.Accumulate` so it is in lexical scope, restoring the live projected stars calculation, PB ghost delta, and Hype updates.
- Hype Status Emoji Render: Removed the fire emoji (🔥) from `"ON FIRE"` to prevent rendering issues where standard/default game fonts would display it as a white square or a `?` inside a diamond.
- F5 Boot Loop Reversion: Reverted and removed the virtual C++ `APlayerController:PlayerTick` hook attempt which previously caused mod boot failures.

## [0.4.7] - 2026-06-17

### Added

- Live Input Overlay: Introduced an on-screen visual input overlay (`imgui/input_overlay_hud.lua`) that displays keyboard (`W`/`A`/`S`/`D` + `Space` + Mouse clicks) and controller action button presses in real time. Features a separate, lightweight high-frequency sync loop (30ms / ~33fps) that queries the player controller's key states. Completely toggleable via configuration (`cfg.INPUT_OVERLAY_ENABLED = false`), which completely disables all loops and widgets when off.

## [0.4.6] - 2026-06-17

### Fixed

- Star Rating Projection Build-up: Resolved the issue where the live projected star rating `Proj` showed `—` throughout gameplay on low or normal-scoring tracks. Added standard default milestones for passing 1-star (`40k`) and 2-star (`80k`) thresholds so the rating updates progressively from the start of the song. Also implemented an asynchronous retry counter inside `Accumulate` to attempt star threshold metadata discovery up to 5 times (over 2 seconds) to handle game playthrough data initialization delays.

## [0.4.5] - 2026-06-17

### Fixed

- Missing Move Data at Results: Fixed the issue where no move data was displayed on the results screen. Because mid-combat polling was disabled, and the game clears `CombatActionScores` immediately upon song completion before the UI constructs, the results screen hooks were reading an empty map. Restored move data capturing by polling `ReadMoveScores` safely during the song's ending window (the last 3 seconds of the track). During this window, combat has ceased, making it safe from concurrent mutation crashes, while the score component and map are still fully intact before the level transitions.

## [0.4.4] - 2026-06-17

### Fixed

- Mid-combat Counter Crash: Fixed native game crash (`0xc0000005` in `UE4SS.dll` during `luaH_getint` lookup) occurring mid-combat when countering. This was caused by iterating over the game's `CombatActionScores` `TMap` using `ForEach` in the background loop while the game thread concurrently mutated the map's C++ memory layout. Introduced a configuration toggle `cfg.POLL_MOVE_SCORES_IN_GAME` defaulting to `false` to disable mid-combat move polling, and registered a hook on `WBP_LevelEndScreen:Construct` to safely capture final scores exactly once when combat has ceased but before the score component is cleared. Added `state.__capturedFinal` flag and value guards to prevent redundant calculations and nil overwrites.

## [0.4.3] - 2026-06-17

### Added

- Default Layout Adjustments: Moved the in-game progress HUD to the bottom-left corner by default (`cfg.HUD_MAIN_ALLIGNMENT = "bottomleft"`) to prevent it from overlapping or bleeding over the game's native top-right score interface.

### Fixed

- HUD Pause State Visibility: Fixed the issue where the live stats panel would not hide when pausing the game. The script was calling the native `widget:GetVisibility()` method, which is known to throw a native exception on UE4SS v4.0.0 and abort the visibility update logic. Replaced it with a robust local Lua visibility state cache, identical to the pattern used in the lyrics HUD.

## [0.4.2] - 2026-06-17

### Fixed

- Missing Move Data on Results Screen: Restored the move breakdown on the post-song results screen. The previous version's userdata validation check was too strict and marked internal `LocalUnrealParam` wrappers (used to pass move name keys and score values during TMap iteration) as invalid because calling `:IsValid()` on polymorphic base types in Lua throws an error. Upgraded the validation helper to treat any userdata that throws an error when calling `IsValid` as valid/indexable (such as local parameters), only filtering out wrappers that explicitly return `false` (meaning nullptr).

## [0.4.1] - 2026-06-17

### Fixed

- Built-in Song Crash: Fixed native game crash (`0xc0000005` in `UE4SS.dll` during table lookup) on built-in songs (like "Remedy") by upgrading `is_indexable` to verify userdata validity via `IsValid()`. This prevents crashes when indexing non-existent metadata properties (like `StarThresholds` which only exist on imported songs).
- HUD Sync Loop Error: Resolved a repeating `attempt to call a nil value (global 'GetMusicSubsystem')` error by placing the definition of `GetMusicSubsystem` above its usage in the file.

## [0.4.0] - 2026-06-17

### Added

- Projected Star Rating: Live star projection calculation (3★, 4★, or 5★) based on current score trajectory and level thresholds.
- PB Ghost Tracker: Live score delta (+/-) showing comparison to the personal best linear score trajectory at the current timeline playhead position.
- "On Fire" Status: Dynamic Hype status indicating if average sync accuracy over the last 10 seconds is 90%+. Flared border overlay turns glowing gold/orange when "On Fire".
- Automatic Star Score Threshold Discovery: Runtime reflection lookup of star score milestones from song asset metadata and playthrough records.

## [0.3.0] - 2026-06-17

### Added

- Staged custom-compiled, stable `UE4SS` binaries inside the release package to bypass upstream loader crashes on game build `CL-29008`.
- Safe `GetFirstTArrayElement` utility in `hud_utils.lua` to fetch and unwrap `PerformedBy` elements safely via native `ForEach` iteration.

### Fixed

- Garbage Collection crash: Fixed UMG layout GC crash (`0xc0000409` in `ucrtbase.dll`) by ensuring a strict, single-parent widget layout hierarchy across all 5 HUD definition files.
- Subsystem / UObject transition crash: Added `is_indexable(obj)` verification checks to guard against property reads on nullptr/light userdata handles (`0xc0000005` in `UE4SS.dll`) during world/level transitions.
- Catalog Manifest numeric fallback: Wrapped fallback `arr[i]` TArray indexing in `pcall` blocks to protect against out-of-bounds exceptions.

## [0.2.0] - 2026-06-16 — Marquee fork

Fork of DiscoTracker, re-architected (see README). Re-versioned for the rebrand.

### Added

- Synced karaoke lyrics (display-only; produced by the companion **dadtool** importer — none bundled here).
- Session leveling: sync-weighted XP, levels, and titles.
- Career Stats panel (F6): most-played tracks, top scores, level.
- One-time catalog sweep that queues every song lacking lyrics for the importer.

### Changed

- **Combat tracking pivoted** from invented hit-accuracy (per-move hooking) to _reading the game's own tallies_ (Score / Combo / Sync meter / Stars) — truer to the game's model and a lighter touch.
- Results report rebuilt around score-share % and a level-up hero.
- Rebranded DiscoTracker → **Marquee**.

> Verified on game build `CL-28108`; pending re-test on the June 16 2026 `CL-29008` update.

* * *

_DiscoTracker upstream history below._

## [1.2.1] - 2026-06-02

### Fixed

- **In-game HUD:** Fix a bug where was showing wrong PB if didn't found.

## [1.2.0] - 2026-06-02

### Added

- **Windmill:** New Hook.

### Modified

- **Final Result HUD:** Position on screen now is fixed on top.

### Fixed

- **Dodge**: Fixed an issue detecting perfect when there wasn't enemies.
- **History:**: Fixed SAVE_PATH dir.

## [1.1.6] - 2026-06-02

### Added

- **Results Badge:** Stylized high-score indicator on the end-of-song screen.
- **Atomic History:** New JSON-based persistence system with atomic writes to prevent data corruption.
- **Combat Pipeline:** Granular tracking for Perfect vs. Normal hits across all player abilities.
- **Mocking Tool:** Developer shortcut (F6) to test results UI without full playthroughs.
- **Dynamic UI:** Real-time accuracy and combo tracking HUD during gameplay.

### Fixed

- **Invisible Widget Bug:** Resolved UI hierarchy issues where borders wouldn't render correctly.
- **Data Race Conditions:** Fixed PB comparisons failing due to late score polling.
- **Zero-score Glitch:** Fixed an issue where dying mid-song would wipe historical data.

## [1.0.0] - 2026-06-01

### Initial Release

- Performance tracking engine for Dead as Disco.
- Accuracy and Combo monitoring.
- HighScore persistence.

[unreleased]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.46...HEAD
[0.4.46]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.30...v0.4.46
[0.4.30]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.29...v0.4.30
[0.4.29]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.28...v0.4.29
[0.4.28]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.27...v0.4.28
[0.4.27]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.26...v0.4.27
[0.4.26]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.25...v0.4.26
[0.4.25]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.24...v0.4.25
[0.4.24]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.23...v0.4.24
[0.4.23]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.22...v0.4.23
[0.4.22]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.21...v0.4.22
[0.4.21]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.20...v0.4.21
[0.4.20]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.19...v0.4.20
[0.4.19]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.18...v0.4.19
[0.4.18]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.17...v0.4.18
[0.4.17]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.16...v0.4.17
[0.4.16]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.15...v0.4.16
[0.4.15]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.14...v0.4.15
[0.4.14]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.13...v0.4.14
[0.4.13]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.12...v0.4.13
[0.4.12]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.11...v0.4.12
[0.4.11]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.10...v0.4.11
[0.4.10]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.9...v0.4.10
[0.4.9]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.8...v0.4.9
[0.4.8]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.7...v0.4.8
[0.4.7]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.6...v0.4.7
[0.4.6]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.5...v0.4.6
[0.4.5]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.4...v0.4.5
[0.4.4]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.3...v0.4.4
[0.4.3]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.2...v0.4.3
[0.4.2]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.1...v0.4.2
[0.4.1]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v1.2.1...v0.2.0
[1.2.1]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/v1.1.6...v1.2.0
[1.1.6]: https://github.com/sudravirodhin/dadtool-marquee-hud/compare/44851ca618e13dcdcbf15e37ade571940b69e559...v1.1.6
