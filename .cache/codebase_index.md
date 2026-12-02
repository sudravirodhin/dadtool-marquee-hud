# Marquee Codebase Index (Auto-Generated)

Updated: 2026-12-02 08:51 UTC | 25 `.lua` files | 7,461L / 244,122B (~61,030 tok) | Refresh: `python disco-tracker/tools/refresh_cache.py`

## 1. Module Inventory (`disco-tracker/src/`)

| Module | L | Deps | Exports (`fn:Line`) |
|---|---:|---|---|
|`combat/combat_stats.lua`|327|log,config,game_handles,hud_utils,perf|Poll:69,SyncFraction:104,Accumulate:113,AvgSync:179,ReadMoveScores:217,ReadMaxCombo:256,ReadStars:265,CaptureFinal:274,Reset:302,ClearCache:317,RecordHit:321|
|`config.lua`|93|-|-|
|`handlers/history_handler.lua`|192|json,log,perf|LoadHistory:67,SaveHistory:88,GetPB:132,UpdateBestRun:144|
|`handlers/hud_handler.lua`|195|config,combat_stats,in_game_progress_hud,results_hud,status_indicator_hud,hud_utils,game_handles,perf|IsHubWorld:25,IsNonGameplayWorld:30,ClearCache:60,EnsureUI:65,HideResultsUI:77,SetState:84,SyncPreGame:117,SyncInGame:147,Sync:169,UpdateModStatus:177,RefreshLevel:185|
|`handlers/progression_handler.lua`|1763|game_handles,hud_utils,lyrics_resolver,perf,log|HasBuiltinSongs:314,SetBuiltinSongs:373,RecordCompletion:381,InvalidateCache:876,IsDiscoveryActive:883,NeedsRefresh:887,StepDiscovery:1448,EnsureWatchers:1541,PollToasts:1560,Snapshot:1652|
|`imgui/in_game_progress_hud.lua`|184|config,hud_utils,umg_factory,perf|Create:25,Update:104,Destroy:138,SetVisibility:150,Toggle:158,IsAlive:169,IsValid:175|
|`imgui/progress_hud.lua`|359|umg_factory,hud_utils,progression_handler|Show:294,Hide:331,IsShowing:340,Toggle:346|
|`imgui/results_hud.lua`|242|umg_factory,hud_utils,log,config,perf|Show:193,Hide:232|
|`imgui/stats_hud.lua`|149|umg_factory,hud_utils,history_handler|Show:55,Hide:132,IsShowing:139,Toggle:145|
|`imgui/status_indicator_hud.lua`|143|umg_factory,hud_utils,config|Create:9,SetVisibility:82,Destroy:90,SetLevel:104,SetStatus:116,IsAlive:126,IsValid:132|
|`imgui/toast_hud.lua`|218|umg_factory,hud_utils,perf|Hide:151,Destroy:155,OnWorldChanged:169,Push:176,Tick:183|
|`leveling/leveling.lua`|186|json,log,config,hud_utils,perf,history_handler|Title:35,LevelColor:41,LevelForXp:50,Progress:59,SeedFromHistory:110,Get:126,XpForRun:143,AwardForRun:150|
|`lyrics/lrc.lua`|60|-|parse:20|
|`lyrics/lyrics_engine.lua`|126|hud_utils|AttachTranslations:15,Load:78,Clear:85,HasLyrics:89,At:96|
|`lyrics/lyrics_handler.lua`|582|log,config,lyrics_resolver,lyrics_store,lrc,lyrics_engine,lyrics_hud,hud_handler,hud_utils,game_handles,perf|ClearCache:110,EnsureUI:116,OnSongStart:144,OnSongEnd:247,OnWorldChanged:263,Tick:283,CycleTranslationMode:405,NudgeOffset:427,ResetOffset:438,DumpCatalogManifest:517,Toggle:575|
|`lyrics/lyrics_hud.lua`|287|umg_factory,hud_utils,config,perf|Create:61,SetVisibility:145,Hide:153,Destroy:162,SetActive:177,Update:212,SetOpacity:243,ShowNotice:261,IsAlive:272,IsValid:278|
|`lyrics/lyrics_resolver.lua`|84|-|ParseArtistTitle:13,IsPlaceholderSong:45,Resolve:59|
|`lyrics/lyrics_store.lua`|132|log,json|LoadLrc:35,LoadTranslationLrc:59,HasMiss:82,HasLrc:88,LoadOffset:94,SaveOffset:100,WriteCatalog:111|
|`main.lua`|502|log,config,perf,game_handles,history_handler,hud_handler,combat_stats,hud_utils|-|
|`utils/game_handles.lua`|381|UEHelpers,hud_utils,config,log,perf|IsValidObj:56,IsIndexable:62,ClearAll:91,GetPlayerController:112,GetWorld:158,RefreshWorldIfChanged:189,GetMapId:260,IsHubWorld:267,IsNonGameplayWorld:274,GetGameMode:281,GetMusicSubsystem:288,GetScoreComponent:321,GetPlayerState:340,GetAttributeSet:361|
|`utils/hud_utils.lua`|163|-|FLinearColor:24,FSlateColor:27,Commafy:32,SyncColor:39,Abbrev:52,Clip:66,ClipWords:91,is_indexable:130,GetFirstTArrayElement:143|
|`utils/json.lua`|355|-|encode:132,decode:342|
|`utils/log.lua`|96|config|-|
|`utils/perf.lua`|430|config|Reset:114,SetEnabled:118,Toggle:134,Count:152,Begin:164,End:169,BeginTick:195,SetTickState:213,EndTick:218,DumpReport:333|
|`utils/umg_factory.lua`|212|UEHelpers,hud_utils,perf|CreateHUD:83,CreateCanvas:98,CreateVerticalBox:104,CreateHorizontalBox:112,CreateTextBlock:120,CreateBorder:175,ApplyAlignment:195,ToFText:207|

## 2. Architecture
- `_G.__SessionAggAccuracy` (`main.lua:31-52`): score/combo/sync/move-scores/stars/song-meta/PB/HUD/hook flags.
- State machine: `PRE_GAME(1)`->`IN_GAME(2)`->`RESULTS(3)` (`IsHubWorld` badge vs `IsNonGameplayWorld` gate).
- Lyrics: `resolver`->`store`->`lrc`->`engine`->`lyrics_hud`. `deploy.ps1` syncs `src/*` (`log.lua opens=-3` block-check FP).

## 3. Extracted Hooks, Timers, Keybinds & Hot-Path Calls
- **Hooks**: `main.lua:208` PlayerController:ReceiveEndPlay", `main.lua:215` GameMode:ResetPlayerAttributesForRespawn", `main.lua:227` LevelEnd:Construct", `main.lua:231` HighScores:Construct", `main.lua:235` LevelEnd:Destruct", `main.lua:250` "/Script/Engine.PlayerController:ClientRestart"
- **Timers**: `main.lua:265` LoopInGameThreadWithDelay(intervalMs), `main.lua:267` LoopAsync(intervalMs), `main.lua:287` StartGameThreadLoop(TICK_MS)
- **Keybinds (`main.lua`)**: none
- **Lookups**: `progression_handler.lua`[FindAllOf:325,694,929,954,982,1003]; `lyrics_handler.lua`[FindAllOf:526]; `game_handles.lua`[UEH.GetGameInstance:122,289, FindAllOf:309]; `umg_factory.lua`[StaticFindObject:35,142, UEH.GetGameInstance:85]
- **Disk I/O**: `history_handler.lua`[rb:56, wb:100,116,120]; `leveling.lua`[rb:70, wb:95,103]; `lyrics_handler.lua`[wb:33]; `lyrics_store.lua`[rb:18,26, wb:102,124]; `log.lua`[ab:83]; `perf.lua`[wb:415]
- **UI Boundaries**: `hud_handler.lua`[SetVisibility:101,103,140,142]; `in_game_progress_hud.lua`[SetVisibility:77,165, IsInViewport:81, ToFText:92]; `status_indicator_hud.lua`[SetVisibility:69, IsInViewport:71, ToFText:73]; `toast_hud.lua`[IsInViewport:42, SetVisibility:44, ToFText:135,140]; `lyrics_hud.lua`[SetVisibility:32,157,186,220,239,255,269, IsInViewport:142, ToFText:185,194,205,254]; `umg_factory.lua`[ToFText:58,163,207,209, FText:67, Conv_StringToText:69]
