--[[
"Zoom out while fishing" (on by default): at the cast the camera
zooms out as far as it can, and once no line has been out for a few seconds it
goes back to where you had it. The game's zoom limit is borrowed for that
(lease "zoom", see CVarLease.lua). Zoom only, the camera is never turned.

If you zoom yourself while fishing, the camera is yours until you stop: nothing
is zoomed again and nothing is pulled back.
]]

local _, ns = ...

local LIMIT = { cameraDistanceMaxZoomFactor = 4 } -- the most Classic allows; unproven on Forever
local RETAIL_LIMIT = { cameraDistanceMaxZoomFactor = 2.6 } -- retail's maximum
local AS_FAR_AS_IT_GOES = 50                      -- yards, the game's own end
local YARDS_PER_FACTOR = 15
local BACK_SECONDS = 6   -- this long without a line: looting and recasting fit in
local SETTLE_SECONDS = 3 -- the camera glides; it is measured once it has arrived

local state  -- { before = your zoom, out, at, yours } while the camera is ours
local turn = 0 -- a newer cast or end makes older timers void
local ownCall = false

local function Enabled()
    return ns.settings.zoomOut and true or false
end

local function Distance()
    if type(GetCameraZoom) ~= "function" then return nil end
    local ok, yards = pcall(GetCameraZoom)
    return ok and not ns.IsSecret(yards) and type(yards) == "number" and yards or nil
end

local function Move(zoom, yards)
    ownCall = true
    pcall(zoom, yards)
    ownCall = false
end

local function Later(seconds, action)
    local mine = turn
    C_Timer.After(seconds, function()
        if mine == turn then action() end
    end)
end

-- Hand the zoom limit back. Where you zoomed farther than your own limit, that
-- would pull the camera in: it waits for the next time, logout or loading.
local function ReturnLimit()
    local held = ns.db.cvarBackup.zoom
    local own = held and tonumber(held.cameraDistanceMaxZoomFactor)
    local now = Distance()
    if not (state and state.yours and own and now and now > own * YARDS_PER_FACTOR + 0.5) then
        ns.CVarLease.Release("zoom")
    end
    ns.charDB.zoomBefore = nil
    state = nil
end

local function GoBack()
    turn = turn + 1
    if not state or ns.Casting.IsLineOut() and Enabled() and not state.leaving then return end
    if state.yours then return ReturnLimit() end
    if state.out then
        local wait = state.at + SETTLE_SECONDS - GetTime()
        if wait > 0 then return Later(wait, GoBack) end
        local now = Distance()
        if now and now > state.before then
            Move(CameraZoomIn, now - state.before)
        elseif now and now < state.before then
            Move(CameraZoomOut, state.before - now)
        end
        state.out, state.at = false, GetTime()
    end
    Later(math.max(0, state.at + SETTLE_SECONDS - GetTime()), ReturnLimit)
end

-- As early as the game tells of the cast: Classic names a bobber within a tenth
-- of a second after it lands.
local function GoOut()
    if not Enabled() or InCombatLockdown() then return end
    if type(CameraZoomIn) ~= "function" or type(CameraZoomOut) ~= "function" then return end
    -- A secret distance or limit: nothing to come back to, so nothing moves.
    local here = Distance()
    if not here or ns.IsSecret(C_CVar.GetCVar("cameraDistanceMaxZoomFactor")) then return end
    turn = turn + 1
    state = state or { before = here }
    state.leaving = nil
    if not (state.yours or state.out) then
        ns.CVarLease.Acquire("zoom", ns.IsRetail() and RETAIL_LIMIT or LIMIT)
        state.out, state.at = true, GetTime()
        ns.charDB.zoomBefore = state.before -- for a reload or logout in between
        Move(CameraZoomOut, AS_FAR_AS_IT_GOES)
    end
    Later(BACK_SECONDS, GoBack) -- in case the cast never starts
end

-- The mouse wheel and the zoom keys end up in these two.
local function Yours()
    if state and not ownCall then
        state.yours, ns.charDB.zoomBefore = true, nil
    end
end
if CameraZoomIn and CameraZoomOut then
    hooksecurefunc("CameraZoomIn", Yours)
    hooksecurefunc("CameraZoomOut", Yours)
end

-- A reload or logout while the camera was out: it is still out. It glides back
-- once the game has set it up.
ns.On("FISHINGLOVE_DATA_READY", function()
    local before = ns.charDB.zoomBefore
    if type(before) ~= "number" then return end
    state = { before = before, out = true, at = GetTime(), leaving = true }
    Later(SETTLE_SECONDS, GoBack)
end)

ns.On("UNIT_SPELLCAST_SENT", function(_, _, _, spellID)
    if ns.IsFishingSpell(spellID) then GoOut() end
end, "player")
ns.On("FISHINGLOVE_CAST_START", GoOut)
ns.On("FISHINGLOVE_CAST_STOP", function()
    if not state then return end
    turn = turn + 1
    Later(state.leaving and 0.1 or BACK_SECONDS, GoBack)
end)

-- A fight or a step ends the line a moment later: do not wait for that.
local function AtOnce()
    if not state then return end
    state.leaving = true
    GoBack()
end
ns.On("PLAYER_REGEN_DISABLED", AtOnce)
ns.On("PLAYER_STARTED_MOVING", AtOnce)
ns.On("FISHINGLOVE_SETTINGS_CHANGED", function()
    if not Enabled() then AtOnce() end
end)
