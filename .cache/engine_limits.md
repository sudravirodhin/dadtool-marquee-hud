# UE4SS & UE 5.8 Limits, Threading & Crash Matrix
Sources: `RE-UE4SS` (`69732ea2`, 0 local patches), `Unreal` (`d4c0e0b2`), `LuaRaw` (5.4.7), `LuaMadeSimple`, `UE4SS-settings.ini`, `UE4SS.log`.

## 1. Runtime Baseline (`UE4SS-settings.ini`)
- **Build**: UE 5.8.4 (`CL-37485`, `buildid 27436973`; prior `CL-37209`, `27311835`) | Lua 5.4.7 (`LUA_COMPILE_AS_CPP=OFF`, `LuaRaw/CMakeLists.txt:7`) -> C `longjmp` (`ldo.c:72`) skips C++ dtors on `luaL_error`.
- **Local C++ Patches (`0`)**: Both `"ByteProperty"` `VerifyFNameConstructor` (`Signatures.cpp`) and `DoScan` retry sleep (`UnrealInitializer.cpp`) are upstream in `69732ea2` / `d4c0e0b2`.
- **`bUseUObjectArrayCache=false` (MUST KEEP FALSE)**: `true` enables unlocked `GlobalObjectCache` (`ClassListener.cpp:15-98`) -> GC delete vs lookup AV.
- **INI / Boot**: `GuiConsoleEnabled=0`, `GraphicsAPI=dx11`, `ConsoleEnabled=1`, `HookAActorTick=0`, `HookGameViewportClientTick=0`, `HookEngineTick=1`, `HookUObjectProcessEvent=1`, `MaxMemoryUsageDuringAssetLoading=80`, `DefaultExecuteInGameThreadMethod=EngineTick`, `RenderMode=ExternalThread`, `EnableHotReloadSystem=0`, `SecondsToScanBeforeGivingUp=30`, `MajorVersion=5`, `MinorVersion=8`. All Phase 2 PS scans pass on attempt #1 (`~536ms`); `HashTables` (`Murmur64`) self-test passes (`8,893` classes).
- **Lua Signature Override (`1`)**: `UE4SS_Signatures/ProcessLocalScriptFunction.lua` (`RVA 0x16D9260` = `ProcessInternal + 0xF0`) bypasses `UnrealInitializer.cpp:1387`'s `CallCount == 3` heuristic, which misses UE 5.8.4's MSVC tail-call `JMP` from `ProcessInternal` and otherwise hooks `UFunction::GetReturnProperty` (`RVA 0x15E5570`), causing an immediate `LoadMap` AV (`0xC0000005`).

## 2. Hard Limits
|Domain|Low / Floor|High / Cap|C++ Ref|
|---|---|---|---|
|Lua Int/Num|`-2^63` / `double`|`2^63-1`; float int exact `±2^53`|`luaconf.h:118,473,551`|
|Lua VM/GC|`45` stack (`MIN=20`), `8KB` step|Stack `1M`, `CCALLS=200`, `UPVAL=255`, tbl `2^31`/`2^30`, str `<=40B`; **`GCSenteratomic` STW**|`lstate.h:145`;`llimits.h:255`;`ltable.c:46`;`lgc.c:1606`|
|`UFunction`|`0B` / `0` out|**`0x200` (512B) UNCHECKED buf**; `255` args (exact); **10 out UNCHECKED** + leaks ref|`LuaUFunction.hpp:18,31`;`LuaUFunction.cpp:15`;`LuaUObject.cpp:139-219`|
|Keys/Queues|`5ms` sleep (**`0ms` spin** paused)|Keys `0..255`; `ModifierKey[19]` **UNCHECKED**; `UE4SSProgram` `5`/5ms; GT queues uncapped; `UnregHook<=INT32_MAX`; ID `2^45`|`KeyDef.hpp:13,304`;`UE4SSProgram.cpp:1098-1160`;`LuaMod.cpp:1574,1765,3690,7071`|
|Pools/UE5.8|Chunk `65,536`|`uestringpool`/`lua_functions` permanent; `FName` `1023B` (`8192×65536`, `FName(idx)` u32); `TArray`/`TMap`/`FString` `INT32_MAX`; `LockGUObjectArray` NO-OP|`UObjectArray.hpp:72`;`UObjectArray.cpp:313`;`NameTypes.hpp:154-175`;`String.hpp:598`|

## 3. Threading & Locking (Single Shared `G(L)` Per Mod)
`m_lua`, `MainThread` (`m_main_lua`), `AsyncThread` (`m_async_lua`), lazy `m_hook_lua` share ONE `global_State*` (`LuaMod.cpp:690,753-836`; `LuaMadeSimple.cpp:1004`). Global `lua_lock` uses ONE static `CRITICAL_SECTION` (`luauser.c:4-40`), deleted on ANY `lua_close`; `lua_gettop/type/to*` omit `lua_lock`.

|API|Thread / State|Lock in Callback|Hazard|
|---|---|---|---|
|`LoopAsync`/`ExecuteWithDelay`|`m_async_thread` (5ms)/`m_async_lua`|**None** (`:7086-7122`)|Races `G(L)` vs GT/keys; leaks ref + non-bool slot (`:7109`)|
|`ExecuteInGameThread*`/`Loop*`|**GT** (`EngineTick`/`ProcessEvent`)/`m_hook_lua`|Dropped (`:3706,3907`)|Uncapped drain; `delayed` linear scan; `AfterFrames<=0` immediate|
|`RegisterHook` (Native/BP)|Caller (~GT)/`m_hook_lua`|Native:**None** (`GHookedScriptFunctions` unlocked); BP:**holds GT mutex** (`:6159`)|Unreg 1st native unrefs `m_hook_lua` (`:254`); BP unreg leaks (`:1798`)|
|`RegisterKeyBind`/`*Async`|**`UE4SS-UpdateThread`** (NOT GT)|Sync holds GT mutex (`:1636`); `*Async` **None**|**Stack UAF** (`&lua`,`&lambda`:`1545,1664`); UI/I/O blocks GT/races|
|`NotifyOnNewObject`|Caller(GT) or GT queue/`m_hook_lua`|**Holds GT mutex on EVERY `StaticConstructObject`** (`:6476`)|GT leaks slot (`:6511`); cancel 1st unrefs `m_hook_lua` (`:3815,6517`)|

## 4. Crash, `abort()` & Broken Bindings
- **`std::abort()` (un-pcallable)**: `FText:ToString()` when `!Data` (`FText.cpp:54`); `luaL_error` w/ `errorJmp==NULL` (`LuaMod.cpp:3704,3905,6181,6509`->`ldo.c:127`); `GUI::on_update` throw (`GUI.cpp:356`). **SEH disabled**: `SEH_TRY`=`Code` (`ExceptionHandling.hpp:18`).
- **Native AV / Leaks**:
  - `TArray[i]` calls `AddZeroed` on read if `i>#arr` or `#arr==0`; `num==0&&i>1` allocs `1`->**heap overflow** (`LuaTArray.cpp:244`). **Use `:ForEach`.**
  - `TMap:ForEach` vs GT rehash->AV (`LuaTMap.cpp:122`); `Find(miss)` throws & leaks key buf (`:197`).
  - `UObject:GetFName/GetClass/GetOuter/GetWorld/IsAnyClass/IsClass` & `GetProperty("Missing"):...` lack null checks (`LuaUObject.hpp:556-638`); `obj.Missing`=`UObject(nullptr)`. `prepare_to_handle` (`LuaUObject.hpp:793`) only checks `object != nullptr` (NOT `:IsValid()`), so calling ANY method (e.g. `:RemoveFromParent()`) on a GC-freed UObject without `:IsValid()` triggers an un-pcallable `0xC0000005` AV in `FField::GetClass`!
  - `TFieldIterator` (`UnrealType.hpp:2879`) crashes on stale `UStruct*`; `UStruct::FindProperty` (`UStruct.cpp:155`) unlocked `PropertyCache` never evicts. `UFunctionScriptHook` (`UFunctionStructs.cpp:166`) reads `Code[-8]` before checking `Code()`.
  - `UFunction` buf skips `DestroyValue` (**leaks `FString`/`FText`/`TArray`/`TMap`**, `LuaUObject.cpp:132,310`); returning `TArray`/`TMap` dangles stack ptrs (`:792`); passing `FText` / returning `FString` via `KismetTextLibrary:Conv_TextToString` triggers UE5 `FMallocBinned2` fatal assert (`0x00004000`) on parms stack buf. `FText("...")` leaks `ITextData` (`FText.cpp:23`).
  - `UObject:IsValid()` TOCTOU (`LuaUObject.hpp:754`); `FWeakObjectPtr:IsValid()` & `LocalUnrealParam:IsValid()` return **hardcoded `true`** (`:199`->use `weak:Get():IsValid()`).
  - `luaL_error` `longjmp` leaks mutexes; `GetPlainNameString` 4× overflow (`NameTypes.cpp:146`); `FindObject(...,InOuter)` AVs on `UPackage` (`UObjectGlobals.cpp:296`).
- **Broken APIs**: `widget:GetVisibility()` throws pre-fix 5.7 & rebuilds `_G["Enum_*"]` every read (`LuaUObject.cpp:1500`); `dt.RowMap:ForEach()`=`UObject(nullptr)` (use `dt:ForEachRow`); `FName("")`->`None_0`; `FName(idx)`->`Number=1`; `FName==`/`Equals` & `FText==` return `nil`; `FBoolProperty` mask ignored on returns.

## 5. Boundary Costs & Safe Rules
- **`GUObjectArray` Scans (`bUseUObjectArrayCache=false`)**: `FindAllOf` `O(N*D)` (`Chunks*65,536`); `FindFirstOf` **BUGGED `O(N*D)` returning LAST match** on supers (`UObjectGlobals.cpp:370`); `StaticFindObject` `O(N)`. **`UEHelpers.GetPlayerController()` & `GetWorld()` are UNCACHED**; `GetEngine()`/`GetGameInstance()` ARE cached.
- **`obj:Func(...)` (`LuaUObject.cpp:2143,79`)**: `ensure_str_const` lock + `FName_Find` + **uncached `FindProperty` miss** + **uncached `GetFunctionByNameInChain`** + mutex + 5-uv userdata + param walk + `ProcessEvent` + leak. `obj.Text=ft`=`2× ProcessEvent` (`:1675`). `TArray/TMap:ForEach`=`1N/2N` userdata + `N` `lua_pcall`.
- **Rules**: (1) No `LoopAsync`/unwrapped `RegisterKeyBind` for UI/state/I/O; (2) No `FindAllOf`/`GetPlayerController`/`GetWorld` in ticks/hit hooks (cache/clear on `ReceiveEndPlay`); (3) Dirty-check `SetText(ToFText(...))` & color; (4) No closures/tables in `60ms`/`100ms` ticks; (5) `:ForEach`, `:ForEachRow`, cached visibility, `pcall(static_fn, obj)`, `bUseUObjectArrayCache=false`.
