# Dead as Disco Game API Index (`docs/STAR_THRESHOLDS_DUMP.md`)

`CL-29008` sweep summary (1,040L / 83.5KB). Read line slices from `STAR_THRESHOLDS_DUMP.md` ONLY when needed.

## 1. Key Classes & Methods
- **`PagodaMusicSubsystem`** (`L909-920`): `GetBPM`, `GetCurrentSong`, `GetTimelinePosition`, `GetCachedTimelinePosition`, `GetSongLengthSeconds`, `IsSongPlaying`, `IsSongPaused`, `GetCurrentRootKey`, `HandleSongTransition`.
- **`PagodaSong`** (`L969-999`): `GetImportedSongUniqueID`, `SongName`, `PerformedBy` (`TArray`), `bImportedSong`, `SongLengthSec`.
- **`PagodaSongCatalogSubsystem`** (`L1000-1006`): `GetAllSongs`, `GetNumSongs`, `GetSongInCatalogFromName`, `SongAssets` (`TArray`).
- **`PagodaPlayerStateScoreComponent`** (`L921-943`): `GetCombatScore`, `GetMaxComboCount`, `ScoreBreakdown` (`PagodaPlayerScoreBreakdown`).
- **`PagodaPlaythroughPlayerData`** (`L944-958`): `GetStars`, `GetCredits`, `GetStoryDifficulty`, `GetInfiniteDiscoDifficulty`.
- **`BP_PagodaPlayerState_C`** (`L728-838`): `PlayerOnlyAttributeSet` (`MusicSyncMeter`, `MaxMusicSyncMeter`, `CombatScoreGainMult`), `PlaythroughData`.
- **`PagodaGameState` / `InfiniteDisco_C`** (`L419-563`): `Get`, `GetPagodaPlayerState`, `GetPhaseComponent`, `OnStartLevelEndFlow`.
- **`PagodaChallengeData` / `LevelFunctionLib`** (`L10-23,49-61,293-307,878-908`): `DefaultIncursionProfile`, `GetAllActorsOfClassAllGameWorlds`, `IsWorldTearingDown`.

## 2. Structs, DataTables & Stars
- **Structs (`L240-288`)**: `PagodaPlayerScoreBreakdown` (`CombatActionScores`/`LevelBonusScores` `TMap`s); `SongCrafterData` (`Tempo`, offsets, tracks).
- **Save Keys (`L1017-1023`, `PagodaSaveData_PlayerPlaythrough`)**: `Progression.Counter.Song.{SuccessCount,HighestStarRating}`.
- **DataTables (`L1024-1035`, `dt:ForEachRow` only)**: `/Game/MusicSystem/MusicParams`, `/Game/Pagoda/Levels/Test/DT_{SongChallenges_IncursionPresets,IncursionPresets,IncursionDefs,IncursionProfiles_InfiniteDisco,IncursionProfiles_InfiniteDisco_NewPlayer}`.
- **Fallback Stars (`L1036-1040`)**: 1★ `40k` | 2★ `80k` | 3★ `120k` | 4★ `240k` | 5★ `480k`.
- **Line Directory**: `L7-237` Methods | `L240-288` Structs | `L293-563` Challenge/Mode/State | `L564-858` PC/PS/GI | `L859-1006` Subsystems/Song | `L1009-1040` Tables/Stars.
