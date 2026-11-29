-- Shared O(1) cached UE5 handle resolver for Marquee.
-- Eliminates hot-tick FindAllOf() scans (UEHelpers.GetPlayerController / GetWorld)
-- and precomputes per-map flags once per world transition.

local UEHelpers = require("UEHelpers")
local hud_utils = require("utils.hud_utils")
local cfg = require("config")
local log = require("utils.log")
local perf = require("utils.perf")

local M = {}

local HUB_NAMES = cfg.HUB_MAP_NAMES or { "divebar", "encore" }
local NON_GAMEPLAY_NAMES = cfg.NON_GAMEPLAY_MAP_NAMES or { "divebar", "encore", "main_menu", "mainmenu", "startup", "levelselect", "menu" }
local INFINITE_NAMES = cfg.INFINITE_MAP_NAMES or { "infinitedisco", "infinite_disco" }
local CHALLENGE_NAMES = cfg.CHALLENGE_MAP_NAMES or { "challenge" }

local FALLBACK_COOLDOWN_SEC = 0.45
local MUSIC_FALLBACK_COOLDOWN_SEC = 1.5

-- Static pcall wrappers (zero closure allocation per call)
local function call_is_valid(o) return o:IsValid() end
local function call_get_addr(o) return o:GetAddress() end
local function call_get_world(pc) return pc:GetWorld() end
local function call_get_full_name(w) return w:GetFullName() end
local function call_get_score_comp(pc) return pc:GetScoreComponent() end
local function call_get_player_state(pc) return pc.PlayerState end
local function call_get_attr_set(ps) return ps.PlayerOnlyAttributeSet end
local function call_get_lp_pc(lp) return lp.PlayerController end
local function call_get_local_players(gi) return gi.LocalPlayers end

local _pc = nil
local _pcAddr = nil

local _world = nil
local _worldAddr = nil
local _mapId = nil
local _lastLoggedMapId = nil
local _isHub = false
local _isNonGameplay = true
local _gameMode = nil

local _music = nil
local _musicGiAddr = nil
local _scoreComp = nil
local _scoreCompPcAddr = nil
local _playerState = nil
local _playerStatePcAddr = nil
local _attrSet = nil
local _attrSetPsAddr = nil

local _lastPcFallbackSec = -10
local _lastWorldFallbackSec = -10
local _lastMusicSearchSec = -10

function M.IsValidObj(obj)
  if not obj then return false end
  local ok, valid = pcall(call_is_valid, obj)
  return ok and valid == true
end

function M.IsIndexable(obj)
  return hud_utils.is_indexable(obj)
end

local function get_addr(obj)
  if not obj then return nil end
  local ok, addr = pcall(call_get_addr, obj)
  if ok then return addr end
  return nil
end

local function match_any_frag(low, list)
  for i = 1, #list do
    if low:find(list[i], 1, true) then
      return true
    end
  end
  return false
end

local function invalidate_pc_dependents()
  _scoreComp = nil
  _scoreCompPcAddr = nil
  _playerState = nil
  _playerStatePcAddr = nil
  _attrSet = nil
  _attrSetPsAddr = nil
end

function M.ClearAll(includeGameInstance)
  _pc = nil
  _pcAddr = nil
  _world = nil
  _worldAddr = nil
  _mapId = nil
  _isHub = false
  _isNonGameplay = true
  _gameMode = nil
  if includeGameInstance == true or not M.IsValidObj(_music) then
    _music = nil
    _musicGiAddr = nil
    _lastMusicSearchSec = -10
  end
  invalidate_pc_dependents()
  _lastPcFallbackSec = -10
  _lastWorldFallbackSec = -10
end

--- Resolves APlayerController in O(1) via cached UEHelpers.GetGameInstance().LocalPlayers[1].PlayerController.
--- Falls back to throttled UEHelpers.GetPlayerController() (FindAllOf) only during startup/transitions.
function M.GetPlayerController()
  if M.IsValidObj(_pc) then
    return _pc
  end

  _pc = nil
  _pcAddr = nil
  invalidate_pc_dependents()

  -- O(1) fast path through cached GameInstance -> LocalPlayers -> PlayerController
  local gi = UEHelpers.GetGameInstance()
  if M.IsValidObj(gi) then
    local okArr, lpArr = pcall(call_get_local_players, gi)
    if okArr and lpArr then
      local lp = hud_utils.GetFirstTArrayElement(lpArr)
      if lp and M.IsIndexable(lp) then
        local okPc, pc = pcall(call_get_lp_pc, lp)
        if okPc and M.IsValidObj(pc) then
          _pc = pc
          _pcAddr = get_addr(pc)
          return _pc
        end
      end
    end
  end

  -- Throttled fallback (scans GUObjectArray via FindAllOf)
  local now = os.clock()
  if (now - _lastPcFallbackSec) < FALLBACK_COOLDOWN_SEC then
    return nil
  end
  _lastPcFallbackSec = now

  local t0 = perf.Begin()
  perf.Count("findAllOf", 1)
  local okFb, pc = pcall(UEHelpers.GetPlayerController)
  perf.End("findPC_fallback", t0)

  if okFb and M.IsValidObj(pc) then
    _pc = pc
    _pcAddr = get_addr(pc)
    return _pc
  end
  return nil
end

function M.GetWorld()
  if M.IsValidObj(_world) then
    return _world
  end

  local pc = M.GetPlayerController()
  if pc then
    local okW, w = pcall(call_get_world, pc)
    if okW and M.IsValidObj(w) then
      return w
    end
  end

  local now = os.clock()
  if (now - _lastWorldFallbackSec) < FALLBACK_COOLDOWN_SEC then
    return nil
  end
  _lastWorldFallbackSec = now

  local t0 = perf.Begin()
  perf.Count("findAllOf", 1)
  local okW, w = pcall(UEHelpers.GetWorld)
  perf.End("findWorld_fallback", t0)
  if okW and M.IsValidObj(w) then
    return w
  end
  return nil
end

--- O(1) check whether UWorld pointer changed; only computes GetFullName() + map flags on transition.
--- Returns: changed (boolean), mapId (string|nil)
function M.RefreshWorldIfChanged()
  -- Fast path: if _pc and _world are still valid and _pc:GetWorld() still has _worldAddr, nothing changed.
  local pc = M.IsValidObj(_pc) and _pc or M.GetPlayerController()
  local curWorld = nil
  if pc then
    local okW, w = pcall(call_get_world, pc)
    if okW and M.IsValidObj(w) then
      curWorld = w
    end
  end
  if not curWorld then
    curWorld = M.GetWorld()
  end

  if not curWorld then
    if _world ~= nil or _worldAddr ~= nil then
      _world = nil
      _worldAddr = nil
      _mapId = nil
      _isHub = false
      _isNonGameplay = true
      _gameMode = nil
      return true, nil
    end
    return false, _mapId
  end

  local addr = get_addr(curWorld)
  if addr ~= nil and _worldAddr == addr and M.IsValidObj(_world) then
    return false, _mapId
  end

  -- World transitioned!
  _world = curWorld
  _worldAddr = addr
  -- Clear world/PC-bound handles (PagodaMusicSubsystem is GameInstance-scoped and persists)
  invalidate_pc_dependents()

  local okN, id = pcall(call_get_full_name, curWorld)
  if not okN or type(id) ~= "string" then
    id = nil
  end

  if id ~= _lastLoggedMapId then
    _lastLoggedMapId = id
    log.info("[hud] current map = " .. tostring(id))
  end
  _mapId = id

  if not id or id == "" then
    _isHub = false
    _isNonGameplay = true
    _gameMode = nil
  else
    local low = id:lower()
    _isHub = match_any_frag(low, HUB_NAMES)
    _isNonGameplay = match_any_frag(low, NON_GAMEPLAY_NAMES)
    if _isNonGameplay then
      _gameMode = nil
    elseif match_any_frag(low, CHALLENGE_NAMES) then
      _gameMode = "challenge"
    elseif match_any_frag(low, INFINITE_NAMES) then
      _gameMode = "infinite"
    else
      _gameMode = "story"
    end
  end

  return true, _mapId
end

function M.GetMapId()
  if not M.IsValidObj(_world) then
    M.RefreshWorldIfChanged()
  end
  return _mapId
end

function M.IsHubWorld()
  if not M.IsValidObj(_world) then
    M.RefreshWorldIfChanged()
  end
  return _isHub
end

function M.IsNonGameplayWorld()
  if not M.IsValidObj(_world) then
    M.RefreshWorldIfChanged()
  end
  return _isNonGameplay
end

function M.GetGameMode()
  if not M.IsValidObj(_world) then
    M.RefreshWorldIfChanged()
  end
  return _gameMode
end

function M.GetMusicSubsystem()
  local gi = UEHelpers.GetGameInstance()
  local giAddr = M.IsValidObj(gi) and get_addr(gi) or nil

  if M.IsValidObj(_music) and (giAddr == nil or _musicGiAddr == nil or _musicGiAddr == giAddr) then
    if _musicGiAddr == nil and giAddr ~= nil then
      _musicGiAddr = giAddr
    end
    return _music
  end
  _music = nil
  _musicGiAddr = nil

  local now = os.clock()
  if (now - _lastMusicSearchSec) < MUSIC_FALLBACK_COOLDOWN_SEC then
    return nil
  end
  _lastMusicSearchSec = now

  local t0 = perf.Begin()
  perf.Count("findAllOf", 1)
  local insts = FindAllOf("PagodaMusicSubsystem")
  local candidate = (insts and insts[1]) or nil
  perf.End("findMusicSubsys", t0)

  if M.IsValidObj(candidate) then
    _music = candidate
    _musicGiAddr = giAddr
    return _music
  end
  return nil
end

function M.GetScoreComponent()
  local pc = M.GetPlayerController()
  if not pc then return nil end

  if _scoreCompPcAddr ~= nil and _scoreCompPcAddr == _pcAddr and M.IsValidObj(_scoreComp) then
    return _scoreComp
  end

  local ok, sc = pcall(call_get_score_comp, pc)
  if ok and M.IsValidObj(sc) then
    _scoreComp = sc
    _scoreCompPcAddr = _pcAddr
    return _scoreComp
  end
  _scoreComp = nil
  _scoreCompPcAddr = nil
  return nil
end

function M.GetPlayerState()
  local pc = M.GetPlayerController()
  if not pc then return nil end

  if _playerStatePcAddr ~= nil and _playerStatePcAddr == _pcAddr and M.IsValidObj(_playerState) then
    return _playerState
  end

  local ok, ps = pcall(call_get_player_state, pc)
  if ok and M.IsValidObj(ps) then
    _playerState = ps
    _playerStatePcAddr = _pcAddr
    return _playerState
  end
  _playerState = nil
  _playerStatePcAddr = nil
  _attrSet = nil
  _attrSetPsAddr = nil
  return nil
end

function M.GetAttributeSet()
  local ps = M.GetPlayerState()
  if not ps then return nil end

  local psAddr = get_addr(ps)
  if _attrSetPsAddr ~= nil and _attrSetPsAddr == psAddr and M.IsValidObj(_attrSet) then
    return _attrSet
  end

  local ok, attrSet = pcall(call_get_attr_set, ps)
  if ok and M.IsValidObj(attrSet) then
    _attrSet = attrSet
    _attrSetPsAddr = psAddr
    return _attrSet
  end
  _attrSet = nil
  _attrSetPsAddr = nil
  return nil
end

return M
