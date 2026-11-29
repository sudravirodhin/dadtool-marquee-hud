# Marquee Codebase Index (Auto-Generated)

Updated: 2026-11-29 04:46 UTC | 22 `.lua` files | 4,522L / 145,274B (~36,318 tok) | Refresh: `python disco-tracker/tools/refresh_cache.py`

## 1. Module Inventory (`disco-tracker/src/`)

| Module | L | Deps | Exports (`fn:Line`) |
|---|---:|---|---|
|`combat/combat_stats.lua`|327|log,config,game_handles,hud_utils,perf|Poll:69,SyncFraction:104,Accumulate:113,AvgSync:179,ReadMoveScores:217,ReadMaxCombo:256,ReadStars:265,CaptureFinal:274,Reset:302,ClearCache:317,RecordHit:321|
|`config.lua`|80|-|-|
|`handlers/history_handler.lua`|192|json,log,perf|LoadHistory:67,SaveHistory:88,GetPB:132,UpdateBestRun:144|
|`handlers/hud_handler.lua`|196|config,combat_stats,in_game_progress_hud,results_hud,status_indicator_hud,hud_utils,game_handles,perf|IsHubWorld:25,IsNonGameplayWorld:30,ClearCache:60,EnsureUI:65,HideResultsUI:77,SetState:84,SyncPreGame:117,SyncInGame:138,Sync:166,UpdateModStatus:174,RefreshLevel:186|
|`imgui/in_game_progress_hud.lua`|184|config,hud_utils,umg_factory,perf|Create:25,Update:104,Destroy:138,SetVisibility:150,Toggle:158,IsAlive:169,IsValid:175|
|`imgui/results_hud.lua`|242|umg_factory,hud_utils,log,config,perf|Show:193,Hide:232|
|`imgui/stats_hud.lua`|153|umg_factory,hud_utils,history_handler|Show:62,Hide:136,IsShowing:143,Toggle:149|
|`imgui/status_indicator_hud.lua`|143|umg_factory,hud_utils,config|Create:9,SetVisibility:82,Destroy:90,SetLevel:104,SetStatus:116,IsAlive:126,IsValid:132|
|`leveling/leveling.lua`|186|json,log,config,hud_utils,perf,history_handler|Title:35,LevelColor:41,LevelForXp:50,Progress:59,SeedFromHistory:110,Get:126,XpForRun:143,AwardForRun:150|
|`lyrics/lrc.lua`|60|-|parse:20|
|`lyrics/lyrics_engine.lua`|44|-|Load:11,Clear:17,HasLyrics:21,At:26|
|`lyrics/lyrics_handler.lua`|377|log,config,lyrics_resolver,lyrics_store,lrc,lyrics_engine,lyrics_hud,hud_handler,hud_utils,game_handles,perf|ClearCache:56,EnsureUI:62,OnSongStart:72,OnSongEnd:167,OnWorldChanged:176,Tick:186,NudgeOffset:284,ResetOffset:292,DumpCatalogManifest:331,Toggle:370|
|`lyrics/lyrics_hud.lua`|218|umg_factory,hud_utils,config,perf|Create:28,SetVisibility:94,Hide:102,Destroy:108,SetActive:120,Update:141,SetOpacity:167,ShowNotice:193,IsAlive:203,IsValid:209|
|`lyrics/lyrics_resolver.lua`|84|-|ParseArtistTitle:13,IsPlaceholderSong:45,Resolve:59|
|`lyrics/lyrics_store.lua`|91|log,json|LoadLrc:32,HasMiss:41,HasLrc:47,LoadOffset:53,SaveOffset:59,WriteCatalog:70|
|`main.lua`|385|log,config,perf,game_handles,history_handler,hud_handler,combat_stats,hud_utils|-|
|`utils/game_handles.lua`|359|UEHelpers,hud_utils,config,log,perf|IsValidObj:53,IsIndexable:59,ClearAll:88,GetPlayerController:108,GetWorld:154,RefreshWorldIfChanged:185,GetMapId:245,IsHubWorld:252,IsNonGameplayWorld:259,GetMusicSubsystem:266,GetScoreComponent:299,GetPlayerState:318,GetAttributeSet:339|
|`utils/hud_utils.lua`|108|-|FLinearColor:24,FSlateColor:27,Commafy:32,SyncColor:39,Abbrev:52,is_indexable:75,GetFirstTArrayElement:88|
|`utils/json.lua`|355|-|encode:132,decode:342|
|`utils/log.lua`|96|config|-|
|`utils/perf.lua`|430|config|Reset:114,SetEnabled:118,Toggle:134,Count:152,Begin:164,End:169,BeginTick:195,SetTickState:213,EndTick:218,DumpReport:333|
|`utils/umg_factory.lua`|212|UEHelpers,hud_utils,perf|CreateHUD:83,CreateCanvas:98,CreateVerticalBox:104,CreateHorizontalBox:112,CreateTextBlock:120,CreateBorder:175,ApplyAlignment:195,ToFText:207|

## 2. Architecture
- `_G.__SessionAggAccuracy` (`main.lua:31-52`): score/combo/sync/move-scores/stars/song-meta/PB/HUD/hook flags.
- State machine: `PRE_GAME(1)`->`IN_GAME(2)`->`RESULTS(3)` (`IsHubWorld` badge vs `IsNonGameplayWorld` gate).
- Lyrics: `resolver`->`store`->`lrc`->`engine`->`lyrics_hud`. `deploy.ps1` syncs `src/*` (`log.lua opens=-3` block-check FP).

## 3. Extracted Hooks, Timers, Keybinds & Hot-Path Calls
- **Hooks**: `main.lua:178` PlayerController:ReceiveEndPlay", `main.lua:185` GameMode:ResetPlayerAttributesForRespawn", `main.lua:195` LevelEnd:Construct", `main.lua:199` HighScores:Construct", `main.lua:203` LevelEnd:Destruct", `main.lua:218` "/Script/Engine.PlayerController:ClientRestart"
- **Timers**: `main.lua:233` LoopInGameThreadWithDelay(intervalMs), `main.lua:235` LoopAsync(intervalMs), `main.lua:254` StartGameThreadLoop(TICK_MS)
- **Keybinds (`main.lua`)**: none
- **Lookups**: `lyrics_handler.lua`[FindAllOf:335]; `game_handles.lua`[UEH.GetGameInstance:118,267, FindAllOf:287]; `umg_factory.lua`[StaticFindObject:35,142, UEH.GetGameInstance:85]
- **Disk I/O**: `history_handler.lua`[rb:56, wb:100,116,120]; `leveling.lua`[rb:70, wb:95,103]; `lyrics_handler.lua`[wb:28]; `lyrics_store.lua`[rb:18,26, wb:61,83]; `log.lua`[ab:83]; `perf.lua`[wb:415]
- **UI Boundaries**: `hud_handler.lua`[SetVisibility:101,103,157,159,179,181]; `in_game_progress_hud.lua`[SetVisibility:77,165, IsInViewport:81, ToFText:92]; `status_indicator_hud.lua`[SetVisibility:69, IsInViewport:71, ToFText:73]; `lyrics_hud.lua`[SetVisibility:73,103,129,137,149,163,179,187,200, IsInViewport:91, ToFText:128,136,178,186]; `umg_factory.lua`[ToFText:58,163,207,209, FText:67, Conv_StringToText:69]
