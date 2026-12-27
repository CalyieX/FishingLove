--[[
Fishing <3: Classic only, log only. For each line in the icon log: where the
camera looks, where you and your bobber are, the bobber's GUID from the combat
log and, on MoP, which nameplates there are. It changes nothing in the game. A
function that is missing, fails or answers with a secret value is written down
as not available.
]]

local ADDON_NAME, ns = ...

local Probe = {}
ns.Probe = Probe

local UNKNOWN = "nicht verfuegbar"
local COMBAT_LOG = "COMBAT_LOG_EVENT_UNFILTERED"
local NEAR_SECONDS = 0.5     -- the bobber is named by now
local NO_LINE_SECONDS = 2    -- a cast that has not started a line by now never will
local KEEP_PLATES = 10

-- `sent`: the cast on its way; `out`: the cast whose line is out. The combat
-- log may name the bobber before the line is out, or after.
local sent, out
local listening, registering = false, false
local frame = CreateFrame("Frame")

local function Readable(value)
    if value == nil or ns.IsSecret(value) then return nil end
    return value
end

-- The first four answers of a game function; nothing if it is missing or fails.
local function Ask(call, ...)
    if type(call) ~= "function" then return end
    local ok, a, b, c, d = pcall(call, ...)
    if ok then return Readable(a), Readable(b), Readable(c), Readable(d) end
end

local function Number(value, form)
    return type(value) == "number" and string.format(form, value) or UNKNOWN
end

local function Place(unit)
    local y, x = Ask(UnitPosition, unit)
    if type(y) == "number" and type(x) == "number" then
        return string.format("%.1f,%.1f", y, x), y, x
    end
    return UNKNOWN
end

local function Nameplates()
    local plates = C_NamePlate and C_NamePlate.GetNamePlates
    if type(plates) ~= "function" then return UNKNOWN end
    local ok, said = pcall(function()
        local list = {}
        for _, plate in ipairs(plates()) do
            if #list == KEEP_PLATES then break end
            local unit = Readable(plate.namePlateUnitToken)
            if unit then
                -- kind and entry of the GUID, never a name
                local guid = Ask(UnitGUID, unit)
                local kind = type(guid) == "string" and guid:match("^(%a+)")
                local entry = kind and guid:match("%-(%d+)%-[^%-]+$")
                list[#list + 1] = unit .. ":" .. (kind and (kind .. (entry and "-" .. entry or "")) or UNKNOWN)
            end
        end
        return #list > 0 and table.concat(list, ",") or "keine"
    end)
    return ok and said or UNKNOWN
end

-- What is only there once the bobber is in the water.
local function LookNear(cast)
    if cast.near then return end
    local soft, y, x = Place("softinteract")
    local distance = UNKNOWN
    if y and cast.y then distance = string.format("%.1f", math.sqrt((y - cast.y) ^ 2 + (x - cast.x) ^ 2)) end
    local token = cast.guid and Ask(UnitTokenFromGUID, cast.guid)
    local target = Ask(UnitGUID, "softinteract")
    cast.near = string.format("softinteract=%s distance=%s target=%s token=%s", soft, distance,
        type(target) == "string" and target or UNKNOWN, type(token) == "string" and token or UNKNOWN)
    if ns.IsMists() then cast.near = cast.near .. " nameplates=" .. Nameplates() end
end

local function StopListening()
    if not listening then return end
    listening = false
    pcall(frame.UnregisterEvent, frame, COMBAT_LOG)
end

local function Interface()
    return GetBuildInfo and select(4, GetBuildInfo())
end

-- A client that forbids addons the combat log shows its "action forbidden"
-- window instead of raising an error: ask first, and after one refusal never
-- again on this client version.
local function Listen()
    if listening or not ns.db or ns.db.combatLogForbidden == Interface() then return end
    local restricted = C_CombatLog and C_CombatLog.IsCombatLogRestricted
    if restricted then
        local ok, answer = pcall(restricted)
        if not ok or ns.IsSecret(answer) or answer then return end
    end
    registering = true
    local ok = pcall(frame.RegisterEvent, frame, COMBAT_LOG)
    registering = false
    listening = ok and ns.db.combatLogForbidden ~= Interface()
end

ns.On("ADDON_ACTION_FORBIDDEN", function(addon)
    if registering and addon == ADDON_NAME and ns.db then ns.db.combatLogForbidden = Interface() end
end)

frame:SetScript("OnEvent", function()
    local cast = sent or out
    if not cast or cast.bobber then return end
    local read = C_CombatLog and C_CombatLog.GetCurrentEventInfo or CombatLogGetCurrentEventInfo
    if type(read) ~= "function" then return end
    local ok, _, event, _, source, _, _, _, guid, _, _, _, spellID, spellName = pcall(read)
    if not ok or ns.IsSecret(event) or (event ~= "SPELL_CREATE" and event ~= "SPELL_SUMMON") then return end
    local me = Ask(UnitGUID, "player")
    source, guid = Readable(source), Readable(guid)
    if not me or source ~= me or type(guid) ~= "string" then return end
    -- Classic Era leaves the spell ID at 0: the name counts there.
    local named = Readable(spellName)
    local fishing = named ~= nil and named == ns.fishingSpellName
    if not fishing then
        local asked, is = pcall(ns.IsFishingSpell, spellID)
        fishing = asked and is
    end
    if fishing then cast.guid, cast.bobber = guid, event .. " " .. guid end
end)

ns.On("UNIT_SPELLCAST_SENT", function(_, _, _, spellID)
    if not (ns.IsClassicClient() and ns.IsFishingSpell(spellID)) then return end
    local mine = {}
    sent = mine
    Listen()
    C_Timer.After(NO_LINE_SECONDS, function()
        if sent ~= mine then return end
        sent = nil
        if not out then StopListening() end
    end)
end, "player")

ns.On("FISHINGLOVE_CAST_START", function()
    if not ns.IsClassicClient() then return end
    local cast = sent or {}
    sent, out = nil, cast
    local zoom = Number((Ask(GetCameraZoom)), "%.1f")
    local facing = Number((Ask(GetPlayerFacing)), "%.2f")
    local player, y, x = Place("player")
    cast.y, cast.x = y, x
    local limit = Number(tonumber((Ask(C_CVar.GetCVar, "cameraDistanceMaxZoomFactor"))), "%.1f")
    cast.far = string.format("maxzoom=%s zoom=%s facing=%s player=%s", limit, zoom, facing, player)
    C_Timer.After(NEAR_SECONDS, function()
        if out == cast then LookNear(cast) end
    end)
end)

-- The log line of the cast that just ended: what was seen, and the bobber's
-- GUID. Nothing on other clients.
function Probe.Finish()
    local cast = out
    if not cast then return end
    out = nil
    LookNear(cast)
    if not sent then StopListening() end
    return cast.far .. " " .. cast.near, cast.bobber or UNKNOWN
end
