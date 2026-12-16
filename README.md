<div align="center">
  <h1>Marquee</h1>
  <p><i>Synced karaoke lyrics, DaD-native performance tracking &amp; career progression for <b>Dead as Disco</b> (UE4SS Lua mod)</i></p>
  <p>
    <a href="#features">Features</a> ·
    <a href="#design-philosophy">Design</a> ·
    <a href="#install">Install</a> ·
    <a href="#keybinds">Keybinds</a> ·
    <a href="#configuration-scriptsconfiglua">Configuration</a> ·
    <a href="#leveling--titles">Leveling</a> ·
    <a href="#performance--diagnostics">Performance</a> ·
    <a href="CHANGELOG.md">Changelog</a>
  </p>
</div>

---

**Marquee** is a lightweight, read-only HUD and synced-lyrics mod for *Dead as Disco*. It adds a drift-free karaoke lyrics bar, a minimal live Personal Best / PB Delta / BPM overlay, a post-song score-share breakdown, persistent 20-level progression, a Career Stats panel, and built-in Hitch Autopsy diagnostics.

> ✅ **Status — `v0.5.0` (Latest).** Verified live on the December 2026 Steam build (`PagodaSteam-Win64-Shipping.exe`, **UE 5.8.4**, `buildid 27436973` / `CL-37485` hotfix & `buildid 27311835` / `CL-37209`) across Startup, Main Menu, The Encore hub, Story & Infinite Disco gameplay, synced lyrics + `.en.lrc` translations, Results HUD, PB/XP leveling, and `F4`/`F6` overlays (**0 crashes**, **0 Lua errors**, **0.14ms** average tick over `15,313` ticks, **323 songs** cataloged including **45 playable built-in tracks**).

## Screenshots

| Story Mode Boss Fight — Lyrics & Live PB Delta | Story Mode Boss Finisher |
|---|---|
| ![Marquee synced karaoke lyrics clearing the boss health bar alongside live BPM, PB, and PB Delta](docs/screenshots/marquee-boss-combat-lyrics.jpg) | ![Marquee synced karaoke lyrics and minimal live HUD during a Story Mode boss finisher](docs/screenshots/marquee-finisher-lyrics.jpg) |
| *Top-center lyrics bar cleanly clearing the boss HP bar + live BPM / PB / Delta* | *Top-center karaoke lyrics bar + unobtrusive bottom-left BPM / PB / Delta overlay* |
| **Infinite Disco — Live HUD & Lyrics** | **`F6` Career Stats & Hub Status Badge** |
| ![Marquee synced lyrics bar and bottom-left BPM/PB/Delta HUD during Infinite Disco gameplay](docs/screenshots/marquee-infinite-disco-lyrics.jpg) | ![Marquee F6 Career Stats overlay with UTF-8 song titles and bottom-right hub status badge](docs/screenshots/marquee-f6-career-stats.jpg) |
| *Live synced karaoke bar + minimal bottom-left telemetry in Infinite Disco* | *`F6` Career Stats with full UTF-8 title support and quiet hub status badge* |
| **`F4` Progress (Page 1) — Built-In Songs** | **`F4` Progress (Page 3) — Ability & Enemy Counters** |
| ![Marquee F4 Built-In Songs completion checklist overlay](docs/screenshots/marquee-f4-builtin-songs.jpg) | ![Marquee F4 Ability and Enemy Counters overlay in The Encore hub](docs/screenshots/marquee-f4-ability-counters.jpg) |
| *45-track spoiler-free completion checklist with play counts and star ratings* | *Core moves, spoiler-free boss & special abilities, and enemy defeat tallies* |

## Features

- **Synced lyrics** — a karaoke bar that tracks the game's live audio playhead so lines stay drift-free through pauses and restarts, with live per-song timing nudges (`F9`/`F10`/`F11`) saved to disk, optional English translation subtitles (`<stem>.en.lrc` sidecars for bilingual/non-English tracks), and automatic line expiry (`LYRICS_MAX_LINE_SEC = 8`) so trailing outro/instrumental lines clear cleanly.
- **DaD-native telemetry** — polls the game's own official combat tallies (Score, Max Combo, peak Multiplier, Stars) instead of hooking individual combat abilities or inventing hit-accuracy grades.
- **Minimal live HUD** — a compact bottom-left glance showing your **Personal Best (PB)**, live **PB Delta** trajectory (`+`/`-`), and active song **BPM** without duplicating the game's native Combo, Fever, or Multiplier readouts.
- **Post-song Performance Report** — a score-share breakdown by move category (% of run + compact totals), Stars earned, PB notifications, and a level-up hero panel.
- **Career Progression & Stats (`F6`)** — 20 persistent levels and titles with XP matched 1-to-1 to your official score, plus an in-game Career Stats panel showing top scores and most-played tracks from local history.
- **Progress & Unlocks (`F4`)** — spoiler-free built-in song completion checklist (`45` playable tracks), challenge & unlock progress, and all-time core moves, boss/special abilities, and enemy defeat counters, plus non-intrusive live toast alerts for new unlocks, milestones, and first-time song clears.
- **Hub status badge** — a quiet `"Marquee ON"` + current level indicator shown only in The Encore hub.
- **Hitch Autopsy diagnostics (`F7` / `F8`)** — quiet-by-default per-stage timing, engine-call counters, and main-thread frame-gap attribution written to `Scripts/data/_hitch_autopsy.log` at song end or on demand (zero overhead when toggled off via `F7`).

## Design Philosophy

Marquee originally started from **[DiscoTracker](https://github.com/lucashort7/dad-performance-tracker)** by *hort (`lucashort7`)* and was rebuilt around a different, standalone architecture:

- **Polling as a deliberate design choice:** Rather than hooking every combat move to compute invented hit-accuracy grades, Marquee reads the game's real combat tallies (the same numbers *Dead as Disco* uses for unlocks). That matches how the game actually scores runs and avoids fragile per-move hook overhead.
- **Zero visual clutter:** In gameplay, the live overlay shows only metrics the base game doesn't surface (PB, live PB Delta, and BPM), leaving native Combo, Fever, and Multiplier UI untouched.
- **Stability first:** All engine handles are cached (`O(1)` steady-state lookups), all ticks run on a single unified `50ms` GameThread scheduler, all keybinds marshal safely onto the GameThread, and the full release ships a custom-patched UE4SS runtime verified against the current Steam build.

## Install

Marquee runs on **UE4SS** (Unreal Engine Scripting System). Three packages are published on the **[GitHub Releases page](https://github.com/sudravirodhin/dadtool-marquee-hud/releases)**:

### Option A: Full Bundle *(Recommended)*
Includes the Marquee mod plus our UE `5.8.4`-verified UE4SS loader configured for *Dead as Disco* (`RE-UE4SS` `69732ea2`, `MinorVersion = 8`, `bUseUObjectArrayCache = false`, and `UE4SS_Signatures/ProcessLocalScriptFunction.lua` for UE `5.8.4` Shipping).

1. Download **`Marquee-vX.Y.Z.zip`** from the Releases page.
2. **Upgrading from `v0.4.x` (UE `5.7.4`)?** First remove the old `dwmapi.dll` and `ue4ss/` folder from `Dead as Disco/Pagoda/Binaries/Win64/` (back up and restore `ue4ss/Mods/Marquee/Scripts/data/` if keeping your PB history, XP profile, and local `.lrc`/`.offset` files) so stale `MinorVersion = 7` configs and UE `5.7.4` signatures do not remain.
3. Extract `Marquee-vX.Y.Z.zip` directly into `Dead as Disco/Pagoda/Binaries/Win64/` so that `dwmapi.dll` and the `ue4ss/` folder sit alongside `PagodaSteam-Win64-Shipping.exe`.
4. Launch the game.

### Option B: Mod-Only Standalone
Contains only the `Marquee` mod folder for dropping into an existing UE4SS installation.

1. Download **`Marquee-STANDALONE-vX.Y.Z.zip`**.
2. Extract the `Marquee` folder into your existing `ue4ss/Mods/` directory (it includes `enabled.txt`).
3. Launch the game.

> [!WARNING]
> **Stability is only guaranteed with the Full Bundle (Option A).** Standard `upstream-ue4ss` builds are prone to native crashes on *Dead as Disco* (UE `5.8.4`), including `UObjectArray` cache GC races and `ProcessInternal` tail-call `JMP` hooking faults inside `ProcessLocalScriptFunction`. If you use Option B with your own UE4SS install, ensure `bUseUObjectArrayCache = false` is set in `UE4SS-settings.ini` and include our `UE4SS_Signatures/ProcessLocalScriptFunction.lua` override.

### Option C: Custom UE4SS Binaries Only
Just want our crash-patched UE4SS build for *Dead as Disco* without Marquee?

1. Download **`UE4SS-custom-vX.Y.Z.zip`** from the Releases page.
2. Extract `dwmapi.dll` and `ue4ss/` into `Dead as Disco/Pagoda/Binaries/Win64/` next to `PagodaSteam-Win64-Shipping.exe`.
3. Install any UE4SS Lua mods you like under `ue4ss/Mods/`.

### Synced Lyrics *(Optional — Bring Your Own `.lrc`)*

Marquee is **display-only** for lyrics: it reads local `.lrc` files and **never fetches, generates, or bundles copyrighted lyrics**.

At boot, Marquee writes a catalog manifest of all built-in and imported songs to `ue4ss/Mods/Marquee/Scripts/data/lyrics/_catalog.jsonl`. The companion CLI **[dadtool-importer](https://github.com/sudravirodhin/dadtool-importer)** reads `_catalog.jsonl` and generates synced `<key>.lrc` files (plus optional sparse `<stem>.en.lrc` English translation sidecars) directly into `ue4ss/Mods/Marquee/Scripts/data/lyrics/` (including optional Romaji transliteration and `startSongOffset` baking). The full on-disk contract is documented in [`docs/IMPORTER_LRC_SPEC.md`](docs/IMPORTER_LRC_SPEC.md).

## Keybinds

All keybinds are marshaled onto the Unreal GameThread for thread safety.

| Key | Action |
|---|---|
| **F2** | Toggle synced lyrics on / off |
| **Shift + F2** | Cycle translation mode (`sub` → `en_top` → `replace` → `off`) |
| **F3** | Toggle the live tracker HUD on / off |
| **F4** | Cycle the Progress & Unlocks panel (Built-In Songs → Unlocks & Milestones → Ability & Enemy Counters → Close) |
| **F5** | Log current song, score, PB, and profiler debug summary |
| **F6** | Toggle the Career Stats panel |
| **F7** | Toggle Hitch Autopsy profiler ON / OFF (writes report when turned OFF) |
| **F8** | Dump Hitch Autopsy report immediately to `Scripts/data/_hitch_autopsy.log` |
| **F9 / F10** | Nudge current song's lyric timing earlier / later (`±0.1s` step, saved per song) |
| **F11** | Reset current song's saved lyric offset |

## Configuration (`Scripts/config.lua`)

| Variable | Default | Description |
|---|---|---|
| `LOG_LEVEL` | `"info"` | Console log verbosity (`"trace"`, `"debug"`, `"info"`, `"warn"`, `"error"`). |
| `TICK_INTERVAL_MS` | `50` | Unified GameThread scheduler interval in ms (`20 Hz`). |
| `HUD_MAIN_ALLIGNMENT` | `"bottomleft"` | Anchor position for the live PB / PB Delta / BPM panel. |
| `HUD_UPDATE_INTERVAL_MS` | `100` | Live HUD refresh cadence in ms. |
| `LYRICS_ENABLED` | `true` | Master lyrics toggle (also toggled live with `F2`). |
| `LYRICS_ALIGNMENT` | `"top"` | Screen anchor for the lyrics bar (`"top"`, `"bottom"`, `"center"`, etc.). |
| `LYRICS_OFFSET_SEC` | `0.0` | Global lyric timing offset in seconds (per-song nudges stack on top). |
| `LYRICS_FONT_SIZE` | `20` | Active lyric line font size (`LYRICS_NEXT_FONT_SIZE = 13` for upcoming preview). |
| `LYRICS_TRANS_FONT_SIZE` | `16` | Optional English translation subtitle font size (`.en.lrc` sidecars). |
| `LYRICS_BG_ALPHA` | `0.52` | Translucent dark backdrop opacity behind the lyrics pill (`0.0`–`1.0`). |
| `LYRICS_TRANSLATION_MODE` | `"sub"` | Translation display: `"sub"` (orig + EN), `"en_top"` (EN + orig), `"replace"` (EN only), or `"off"`. |
| `LYRICS_HIDE_NEXT_ON_TRANS` | `true` | Hide upcoming line preview while showing a translation (caps bar at 2 rows). |
| `LYRICS_TRANS_MAX_CHARS` | `64` | Word-boundary clamp for overly wide translation cues (`0` = unlimited). |
| `LYRICS_TRANS_MIN_DUR_SEC` | `0.75` | Skip secondary subtitle flashes shorter than `N` sec (`0` = off). |
| `LYRICS_TRANS_MAX_CPS` | `40` | Skip secondary subtitle flashes exceeding `N` chars/sec (`0` = off). |
| `LYRICS_NEXT_PREVIEW_MAX_SEC` | `10` | Hide upcoming lyric preview when `>N` sec away (prevents spoiling across instrumentals/loops; `0` = unlimited). |
| `LYRICS_MAX_LINE_SEC` | `8` | Hide active lyric line (and translation) after `N` sec with no newer line (clears trailing outro/instrumental lines; `0` = unlimited). |
| `LYRICS_DUMP_CATALOG` | `true` | Dump `_catalog.jsonl` at boot for `dadtool-importer` lyric generation. |
| `LYRICS_DISABLE_ON_CHALLENGES` | `false` | Skip lyrics on challenge/infinite maps if desired. |
| `POLL_SYNC_IN_GAME` | `false` | Poll live Sync attributes during gameplay (still captured at song end). |
| `LEVELING_ENABLED` | `true` | Track persistent XP, levels, and titles across sessions. |
| `PROGRESS_TOASTS_ENABLED` | `true` | Show top-right toast alerts on unlocks, milestones, and first-time built-in song clears. |
| `PERF_DEBUG` | `true` | Enable quiet Hitch Autopsy recording at boot (`F7` toggles zero-overhead off). |
| `PERF_VERBOSE` | `false` | Print real-time `[INFO]` console lines whenever a hitch is detected. |
| `PERF_DUMP_ON_SONG_END` | `true` | Auto-write `Scripts/data/_hitch_autopsy.log` at song end when `PERF_DEBUG` is on. |

## Leveling & Titles

XP is awarded 1-to-1 from each completed song's official score (so spending Fever on special moves is rewarded rather than penalized) and persists across sessions in `Scripts/data/profile.json`.

<details>
<summary><b>View all 20 levels, titles &amp; XP thresholds</b></summary>

| Level | Title | Cumulative XP | Tier |
|---|---|---|---|
| **1** | Wallflower | 0 | Sky Blue (Beginner) |
| **2** | Toe-Tapper | 50,000 | Sky Blue (Beginner) |
| **3** | Two-Stepper | 150,000 | Sky Blue (Beginner) |
| **4** | The Shuffler | 300,000 | Sky Blue (Beginner) |
| **5** | Boogie Cadet | 550,000 | Emerald (Groove) |
| **6** | Funky Footwork | 900,000 | Emerald (Groove) |
| **7** | The Bus Stop | 1,400,000 | Emerald (Groove) |
| **8** | Hustle Hopeful | 2,100,000 | Emerald (Groove) |
| **9** | Groove Rider | 3,000,000 | Emerald (Groove) |
| **10** | The Robot | 4,200,000 | Cyan (Flashy) |
| **11** | Mirrorball Mover | 5,800,000 | Cyan (Flashy) |
| **12** | Moonwalker | 7,800,000 | Cyan (Flashy) |
| **13** | Boogie Wonder | 10,400,000 | Cyan (Flashy) |
| **14** | Funk Commander | 13,500,000 | Pink (Master) |
| **15** | Saturday Night Fever | 17,500,000 | Pink (Master) |
| **16** | Nonstop Hustler | 22,500,000 | Pink (Master) |
| **17** | Discotheque Don | 29,000,000 | Pink (Master) |
| **18** | Studio 54 Royalty | 37,000,000 | Gold (Legend) |
| **19** | Disco Inferno | 47,000,000 | Gold (Legend) |
| **20** | Eternal Groovemaster | 60,000,000 | Gold (Legend) |

</details>

## Performance & Diagnostics

Marquee is engineered to stay invisible on frame times:

- **Verified telemetry (`v0.4.43`):** Sustained **`0.103ms`** average tick cost (`hud_draw` `0.004ms`, `lyrics_draw` `0.002ms`, `on_song_start` `0.25ms`), **0 crashes**, **0 slow Marquee ticks after boot**, and only **2 total `FindAllOf` scans** across an entire session (`0.00/s` steady state), building on a 47-minute / 12-song (`42,169`-tick) soak test.
- **Engine-safe Lua patterns:** `O(1)` cached engine handles (`utils/game_handles.lua`), dirty-checked `SetText`/`ToFText` and visibility caches to avoid UMG `FText` leaks, `:IsValid()`-guarded world-transition teardowns, and binary-mode one-shot disk I/O (never hot-loop writes).
- **Verify it yourself:** Press **`F8`** at any time (or finish a song with `PERF_DEBUG = true`) to inspect `Scripts/data/_hitch_autopsy.log`, which separates `MARQUEE(...)` costs, `LUA_GC`, and `ENGINE_OR_UE_GC` stalls. Press **`F7`** to toggle the profiler completely off.

---

## Development Methodology, AI Disclosure & Credits

**Credits & Lineage:**
- Originally derived from **[DiscoTracker](https://github.com/lucashort7/dad-performance-tracker)** by **hort (`lucashort7`)** — MIT License.
- Marquee architecture, synced lyrics engine, score/telemetry polling pivot, leveling, Career Stats, Hitch Autopsy profiler, and custom UE4SS patches by **Gregory Conroy** ([@sudravirodhin](https://github.com/sudravirodhin)).
- Companion song importer & offline lyrics generator: **[dadtool-importer](https://github.com/sudravirodhin/dadtool-importer)**.

**License:**
- Released under the **MIT License** — see [`LICENSE`](LICENSE).
- *Dead as Disco* and its assets belong to their respective owners. This is an unofficial, fan-made mod distributed with **no game assets and no song lyrics**.

> **Disclosure — AI-Assisted Development:**  
> AI / LLMs were used in the development of this mod. I'm a developer by trade and worked on this with an LLM in my free time alongside hours of testing and polish. Included here for transparency — the full source, changelog, and runtime diagnostics are open to inspect.
