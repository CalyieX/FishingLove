--[[
Fishing <3: the pointer finds your bobber (Classic Era, TBC and MoP).

Those clients give the bobber no nameplate, so nothing can be anchored to it.
But with the pointer resting on the bobber the game's tooltip says its name,
and the pointer's place is the bobber's place on the screen. Hook and light go
there (Casting.lua). The hook stays there until the next cast; the light goes
out when the camera moves. Nothing here takes the mouse, presses a key or clicks.

The tooltip does not say whose bobber it is.
]]

local _, ns = ...

local Anchor = {}
ns.Anchor = Anchor

-- Game object 35591, "Fishing Bobber", per game language. Questie v11.37.0
-- (Localization/lookups/MoP/lookupObjects; zhTW also in Classic and TBC);
-- enUS and ptBR from shkm/HideFishingBobberTooltip, core.lua. deDE is also what
-- TBC Anniversary showed on 23.12. The client's own name is learned on top
-- (FishingLoveDB.bobberNames).
local START_NAMES = {
    enUS = "Fishing Bobber",
    enGB = "Fishing Bobber",
    deDE = "Schwimmer",
    frFR = "Flotteur",
    esES = "Corcho de pesca",
    esMX = "Corcho de pesca",
    ptBR = "Flutador para Pesca",
    ruRU = "\208\159\208\190\208\191\208\187\208\176\208\178\208\190\208\186",
    koKR = "\235\130\154\236\139\156\236\176\140",
    zhCN = "\233\177\188\230\188\130",
    zhTW = "\230\181\174\230\168\153",
}

local STALE_SECONDS = 1.5 -- a tooltip of the last cast fades within this
local HELD_SECONDS = 0.25 -- a button held longer turns the camera
local ZOOM_STEP, FACING_STEP = 0.1, 0.02

local anchored -- the pointer found the bobber, and the camera has not moved since
local castAt, wasNamed, stale, held = 0, false, false, 0
local zoom, facing

local function Locale()
    return GetLocale and GetLocale() or "enUS"
end

local function IsBobberName(text)
    if text == "" then
        return false
    end
    local learned = ns.db and ns.db.bobberNames
    return text == START_NAMES[Locale()] or (learned ~= nil and text == learned[Locale()])
end

function Anchor.KnowsBobberName()
    local learned = ns.db and ns.db.bobberNames
    return START_NAMES[Locale()] ~= nil or (learned ~= nil and learned[Locale()] ~= nil)
end

function Anchor.PointerOnBobber()
    return IsBobberName(ns.PointerTip())
end

-- The name the client itself gives the bobber it selects.
local function LearnName()
    if not (ns.db and UnitName and ns.Casting.IsBobberUnit("softinteract")) then
        return
    end
    local ok, name = pcall(UnitName, "softinteract")
    if ok and not ns.IsSecret(name) and type(name) == "string" and name ~= "" and name ~= UNKNOWNOBJECT then
        ns.db.bobberNames = ns.db.bobberNames or {}
        ns.db.bobberNames[Locale()] = name
    end
end

local function ButtonDown()
    return IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton")
end

local function Zoom()
    return GetCameraZoom and GetCameraZoom() or 0
end

local function Facing()
    local value = GetPlayerFacing and GetPlayerFacing()
    return not ns.IsSecret(value) and value or 0
end

local function CameraMoved(elapsed)
    local down = ButtonDown()
    held = down and held + elapsed or 0
    if held > HELD_SECONDS or math.abs(Zoom() - zoom) > ZOOM_STEP then
        return true
    end
    -- A click on the bobber: the right button mouselooks at once and turns you
    -- to the camera. Only holding it moves the camera.
    if down then
        facing = Facing()
        return false
    end
    return (IsMouselooking and IsMouselooking() and true) or math.abs(Facing() - facing) > FACING_STEP
end

local function PointerInWorld()
    local frames = GetMouseFoci and GetMouseFoci()
    local top = frames and frames[1]
    return top == nil or top == WorldFrame
end

local function Set()
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    anchored, held, zoom, facing = true, 0, Zoom(), Facing()
    ns.Fire("FISHINGLOVE_ANCHOR", x / scale, y / scale)
end

function Anchor.IsSet()
    return anchored == true
end

-- What the pointer found no longer stands there (the camera moves): only a
-- tooltip that comes up anew may anchor again.
function Anchor.Drop()
    if anchored then
        anchored, wasNamed, stale = false, true, false
        ns.Fire("FISHINGLOVE_ANCHOR_LOST")
    end
end

local watch = CreateFrame("Frame")
ns.anchorWatch = watch
watch:SetScript("OnUpdate", function(_, elapsed)
    if not (ns.IsClassicClient() and ns.Casting.IsLineOut()) then
        return
    end
    LearnName()
    if anchored then
        if CameraMoved(elapsed) then
            Anchor.Drop()
        end
        return
    end
    if not IsBobberName(ns.PointerTip()) then
        wasNamed, stale = false, false
        return
    end
    if wasNamed and not (stale and GetTime() - castAt >= STALE_SECONDS) then
        return
    end
    if ButtonDown() or not PointerInWorld() then
        return -- looked at again once the pointer is free
    end
    wasNamed, stale = true, false
    Set()
end)

ns.On("PLAYER_SOFT_INTERACT_CHANGED", function()
    if ns.IsClassicClient() then
        LearnName()
    end
end)

ns.On("FISHINGLOVE_CAST_START", function()
    anchored, held, castAt = false, 0, GetTime()
    wasNamed = ns.IsClassicClient() and IsBobberName(ns.PointerTip())
    stale = wasNamed
end)

ns.On("FISHINGLOVE_CAST_STOP", function()
    anchored = false
end)
