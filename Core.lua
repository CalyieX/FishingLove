--[[
Fishing <3: a fishing helper for World of Warcraft: Forever.

Core.lua loads first and sets up the pieces every other file uses:

* The shared addon table, `ns`. The game passes the same table to every
  file of an addon as the second value of `...`, so Fishing <3's files share
  functions and state through it: ns.Casting, ns.Gear, ns.Catches, and so on.
* A small event bus. ns.On() listens and ns.Fire() sends. Game events are
  registered with the game automatically. Events whose names start with
  "FISHINGLOVE_" are Fishing <3's own and only travel between Fishing <3's files.
* The saved variables (FishingLoveDB for the account, FishingLoveCharDB for each
  character) and their default values.
* Helpers: chat output, the Fishing spell, fishing pole checks, and running
  work after combat ends.
* The /bobber slash command and the key binding labels.

Fishing <3's own events:

  FISHINGLOVE_DATA_READY        saved variables are loaded and filled with defaults
  FISHINGLOVE_SETTINGS_CHANGED  an option changed; the first argument is its key
  FISHINGLOVE_CAST_START        the Fishing channel started (the line is out)
  FISHINGLOVE_CAST_STOP         the Fishing channel ended (the line came in)
  FISHINGLOVE_GEAR_CHANGED      the pole or weapon slots changed
  FISHINGLOVE_LURE_CHANGED      a lure went on, failed, or what the next press does changed
  FISHINGLOVE_STATS_CHANGED     a cast, catch, or getaway was counted
  FISHINGLOVE_MODE_CHANGED      retail only: the window opened or closed, or the line came in
]]

local ADDON_NAME, ns = ...

ns.ADDON_NAME = ADDON_NAME
ns.debugEnabled = false

ns.MAIN_HAND_SLOT = INVSLOT_MAINHAND or 16
ns.OFF_HAND_SLOT = INVSLOT_OFFHAND or 17

-- How the right mouse button hooks the bobber while the line is out.

-- When game sound keeps playing while WoW isn't the active window.
ns.BACKGROUND_SOUND_OFF = 0
ns.BACKGROUND_SOUND_WITH_POLE = 1
ns.BACKGROUND_SOUND_ALWAYS = 2

-------------------------------------------------------------------------------
-- Chat output
-------------------------------------------------------------------------------

local CHAT_PREFIX = "|cff4fc3f7Fishing <3|r: "

function ns.Print(message)
    DEFAULT_CHAT_FRAME:AddMessage(CHAT_PREFIX .. message)
end

-- Debug lines show only after "/fishing debug".
function ns.Debug(message)
    if ns.debugEnabled then
        ns.Print("|cff888888" .. message .. "|r")
    end
end

-------------------------------------------------------------------------------
-- Event bus
-------------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
local listenersByEventName = {}

local function IsOwnEvent(eventName)
    return eventName:sub(1, 12) == "FISHINGLOVE_"
end

-- Listen for an event. `unit` is optional: pass "player" for unit events
-- such as UNIT_SPELLCAST_CHANNEL_START to hear only about your character.
function ns.On(eventName, callback, unit)
    local listeners = listenersByEventName[eventName]
    if not listeners then
        listeners = {}
        listenersByEventName[eventName] = listeners
        if not IsOwnEvent(eventName) then
            -- RegisterEvent raises an error for an event this client doesn't
            -- have, so register inside pcall and carry on without it.
            local registered
            if unit then
                registered = pcall(eventFrame.RegisterUnitEvent, eventFrame, eventName, unit)
            else
                registered = pcall(eventFrame.RegisterEvent, eventFrame, eventName)
            end
            if not registered then
                ns.Debug("this client has no event " .. eventName)
            end
        end
    end
    listeners[#listeners + 1] = callback
end

-- Send an event to every listener, in the order they started listening.
function ns.Fire(eventName, ...)
    local listeners = listenersByEventName[eventName]
    if not listeners then
        return
    end
    for index = 1, #listeners do
        -- One failing listener must not stop the rest, so report its error
        -- through the game's error handler and keep going.
        local succeeded, errorMessage = pcall(listeners[index], ...)
        if not succeeded then
            geterrorhandler()(errorMessage)
        end
    end
end

eventFrame:SetScript("OnEvent", function(_, eventName, ...)
    ns.Fire(eventName, ...)
end)

-------------------------------------------------------------------------------
-- Saved variables
-------------------------------------------------------------------------------

-- Option defaults. These are the values a new install starts with; the
-- options panel (Options.lua) shows and edits the same keys.
ns.DEFAULT_SETTINGS = {
    extendBobberReach = true,      -- widen soft targeting so the bobber is always in reach
    autoLootFish = true,           -- take everything from fishing loot windows
    enhanceSounds = true,          -- louder splash while a pole is equipped
    louderBite = true,             -- and louder still, without dialog, while the line is out
    fishingVolume = 1,             -- the effects level of louder bite, 0.01 to 1
    backgroundSoundMode = ns.BACKGROUND_SOUND_WITH_POLE,  -- sound while WoW isn't the active window
    weaponsOnCombat = true,        -- put weapons back the moment combat starts
    showWindowWithPole = true,
    hideWindowWithoutPole = true,
    notices = true,                -- bags full, lure gone, first catch
    bobberGlow = true,             -- your bobber glows while the line is out
    retailEffects = false,         -- Forever and Classic: retail's bite effect and frame lights
    recastFar = true,              -- Classic: the reel press casts again with no bobber named
    zoomOut = true,                -- camera out while fishing
    farSound = true,               -- Classic: a tone when no bobber is named
    windowLocked = false,
    windowTheme = "harbor",
    windowOpacity = 0.9,           -- background opacity, 0 (clear) to 1 (solid)
}

-- A tally counts one scope of fishing: a session, a zone, or a lifetime.
function ns.NewTally()
    return {
        casts = 0,
        catches = 0,
        escapes = 0,     -- "Your fish got away."
        earlyHooks = 0,  -- "No fish are hooked." (hooked before the bite)
        items = {},      -- [itemID] = number caught
    }
end

local DEFAULT_ACCOUNT_DATA = {
    settings = {},
    window = {
        point = "CENTER",
        relativePoint = "CENTER",
        x = 320,
        y = 0,
        scale = 1,
        collapsed = false,
        scope = "session",
    },
    cvarBackup = {},  -- CVarLease.lua: original CVar values while a lease is held
    itemInfo = {},    -- [itemID] = { name, icon, quality } for caught items
}

local DEFAULT_CHARACTER_DATA = {
    gear = {
        chosen = {},      -- items you dragged onto a slot: pole, mainHand, offHand
        remembered = {},  -- items Fishing <3 noticed you using
    },
    zones = {},           -- [zone name] = tally
    lifetime = ns.NewTally(),
}

-- Fill in every key that `target` is missing, recursing into tables, so new
-- defaults reach existing installs without overwriting what's saved.
local function CopyMissingDefaults(target, defaults)
    for key, defaultValue in pairs(defaults) do
        if target[key] == nil then
            if type(defaultValue) == "table" then
                target[key] = CopyMissingDefaults({}, defaultValue)
            else
                target[key] = defaultValue
            end
        elseif type(defaultValue) == "table" and type(target[key]) == "table" then
            CopyMissingDefaults(target[key], defaultValue)
        end
    end
    return target
end

-- Carry settings saved by older versions over to their current form.
local function MigrateOldSettings(settings)
    -- 0.4.0 had an on/off "backgroundSound" that applied all the time. Off
    -- stays off; on becomes the new default, while a pole is equipped.
    if settings.backgroundSound ~= nil then
        if settings.backgroundSound == false then
            settings.backgroundSoundMode = ns.BACKGROUND_SOUND_OFF
        end
        settings.backgroundSound = nil
    end
end

ns.On("ADDON_LOADED", function(loadedAddonName)
    if loadedAddonName ~= ADDON_NAME then
        return
    end
    FishingLoveDB = CopyMissingDefaults(FishingLoveDB or {}, DEFAULT_ACCOUNT_DATA)
    FishingLoveCharDB = CopyMissingDefaults(FishingLoveCharDB or {}, DEFAULT_CHARACTER_DATA)
    MigrateOldSettings(FishingLoveDB.settings)
    CopyMissingDefaults(FishingLoveDB.settings, ns.DEFAULT_SETTINGS)

    ns.db = FishingLoveDB
    ns.charDB = FishingLoveCharDB
    ns.settings = FishingLoveDB.settings

    ns.Fire("FISHINGLOVE_DATA_READY")
end)

-------------------------------------------------------------------------------
-- Secret values
-------------------------------------------------------------------------------

-- WoW: Forever uses the Midnight addon API, where some values are "secret":
-- addon code may display them but can't compare or inspect them (doing so is
-- an error). Check with ns.IsSecret() before comparing anything that comes
-- from the game and might be one.
function ns.IsSecret(value)
    return issecretvalue ~= nil and issecretvalue(value) == true
end

-- Which client this is, asked here and nowhere else.
local function InterfaceBetween(first, last)
    local interface = GetBuildInfo and select(4, GetBuildInfo())
    return type(interface) == "number" and interface >= first and interface <= last
end

-- MoP Classic.
function ns.IsMists()
    return InterfaceBetween(50000, 59999)
end

-- Classic Era 1.15.x. Narrow on purpose: Forever is 16001.
function ns.IsEra()
    return InterfaceBetween(11500, 11599)
end

-- TBC Classic Anniversary 2.5.x.
function ns.IsTBC()
    return InterfaceBetween(20500, 20599)
end

-- Classic Era or TBC: the Fishing skill is a skill line there.
function ns.IsEraOrTBC()
    return ns.IsEra() or ns.IsTBC()
end

-- Retail (Midnight, 12.x): no pole is needed to fish, the rod sits in the
-- profession slot and never in the main hand. Forever (16001) is not retail.
function ns.IsRetail()
    return InterfaceBetween(100000, 999999)
end

-- Any of the three: they hear the bite and show the hook differently from
-- Forever.
function ns.IsClassicClient()
    return ns.IsMists() or ns.IsEraOrTBC()
end

-------------------------------------------------------------------------------
-- The Fishing spell
-------------------------------------------------------------------------------

-- Fishing has had many spell IDs across versions of the game. Any of these
-- starting a channel means the line is out.
local KNOWN_FISHING_SPELL_IDS = {
    [7620] = true, [7731] = true, [7732] = true, [18248] = true,
    [33095] = true, [51294] = true, [88868] = true, [110410] = true,
    [131474] = true, [131476] = true, [131490] = true, [158743] = true,
    [377895] = true, [1224771] = true,
    -- retail up to Midnight: AngleurRetail_FishingSpellTable (Angleur, init.lua)
    [139505] = true, [219847] = true, [227511] = true, [249045] = true,
    [262860] = true, [295727] = true, [301092] = true, [361269] = true,
    [377831] = true, [398703] = true, [405274] = true, [437890] = true,
    [438491] = true, [463743] = true, [1239033] = true, [1239040] = true,
    [1239227] = true, [1241356] = true, [1252746] = true, [1282907] = true,
    [1286703] = true, [1294463] = true, [1303612] = true, [1303761] = true,
}

-- Spells whose name gives the client's own (translated) name for Fishing.
local SPELL_IDS_FOR_FISHING_NAME = { 7620, 131474 }

-- The cast button casts by name, so this is what it casts.
ns.fishingSpellName = nil

function ns.RefreshFishingSpellName()
    for _, spellID in ipairs(SPELL_IDS_FOR_FISHING_NAME) do
        local spellName = C_Spell.GetSpellName(spellID)
        if spellName and not ns.IsSecret(spellName) then
            ns.fishingSpellName = spellName
            return spellName
        end
    end
    return nil
end

function ns.IsFishingSpell(spellID)
    if spellID == nil or ns.IsSecret(spellID) then
        return false
    end
    if KNOWN_FISHING_SPELL_IDS[spellID] then
        return true
    end
    local spellName = C_Spell.GetSpellName(spellID)
    return spellName ~= nil and not ns.IsSecret(spellName) and spellName == ns.fishingSpellName
end

-- True while your character is channeling Fishing.
function ns.IsChannelingFishing()
    local spellID = select(8, UnitChannelInfo("player"))
    return ns.IsFishingSpell(spellID)
end

-- When the Fishing channel started and when it ends, in GetTime() seconds.
-- Nil when you aren't channeling Fishing, or when the game keeps the times
-- secret.
function ns.GetFishingChannelTimes()
    local _, _, _, startMilliseconds, endMilliseconds, _, _, spellID = UnitChannelInfo("player")
    if not ns.IsFishingSpell(spellID) or ns.IsSecret(startMilliseconds) or ns.IsSecret(endMilliseconds) then
        return nil
    end
    if not startMilliseconds or not endMilliseconds or endMilliseconds <= startMilliseconds then
        return nil
    end
    return startMilliseconds / 1000, endMilliseconds / 1000
end

-------------------------------------------------------------------------------
-- Fishing poles
-------------------------------------------------------------------------------

-- `item` can be an item ID, an item link, or nil.
function ns.IsFishingPole(item)
    if not item then
        return false
    end
    local _, _, _, _, _, classID, subclassID = C_Item.GetItemInfoInstant(item)
    return classID == Enum.ItemClass.Weapon and subclassID == Enum.ItemWeaponSubclass.Fishingpole
end

function ns.IsPoleEquipped()
    return ns.IsFishingPole(GetInventoryItemID("player", ns.MAIN_HAND_SLOT))
end

-- True while you are out to fish: what Cozy borrows and watches goes by this.
-- With a pole in hand; on retail, where none is needed, while the window is open
-- (or a line is out). Retail's own rod is no sign: it is always equipped.
function ns.IsFishingMode()
    if ns.IsRetail() then
        return ns.Window.IsOpen() or ns.Casting.IsLineOut()
    end
    return ns.IsPoleEquipped()
end

-------------------------------------------------------------------------------
-- Combat lockdown
-------------------------------------------------------------------------------

-- During combat the game locks key bindings and secure buttons, so work that
-- changes them has to wait. RunOutOfCombat runs `task` now if it can, or
-- once combat ends. A task waiting already isn't queued twice.
local tasksWaitingForCombatEnd = {}

function ns.RunOutOfCombat(task)
    if not InCombatLockdown() then
        task()
        return
    end
    tasksWaitingForCombatEnd[task] = true
end

ns.On("PLAYER_REGEN_ENABLED", function()
    local tasks = tasksWaitingForCombatEnd
    tasksWaitingForCombatEnd = {}
    for task in pairs(tasks) do
        task()
    end
end)

-------------------------------------------------------------------------------
-- Key binding labels (Options > Keybindings > AddOns > Fishing <3)
-------------------------------------------------------------------------------

BINDING_HEADER_FISHINGLOVE = "Fishing <3"
-- Bindings.xml is one for all clients: retail swaps nothing, the names say so.
local UNUSED = ns.IsRetail() and " (not needed on retail)" or ""
_G["BINDING_NAME_CLICK FishingLoveEquipPoleButton:LeftButton"] = "Equip fishing pole" .. UNUSED
_G["BINDING_NAME_CLICK FishingLoveEquipWeaponsButton:LeftButton"] = "Equip weapons" .. UNUSED
BINDING_NAME_FISHINGLOVE_TOGGLE_WINDOW = "Show or hide the Fishing <3 window"

-------------------------------------------------------------------------------
-- Slash command
-------------------------------------------------------------------------------

local SLASH_COMMAND_HELP = {
    "/fishing - show or hide the window",
    "/fishing options - open the options",
    "/fishing lock | unlock - lock or unlock the window",
    "/fishing reset - move the window back to the middle of the screen",
    "/fishing newsession - start a new fishing session",
    "/fishing debug - toggle debug messages",
}

local slashCommandHandlers = {
    [""] = function() ns.Window.Toggle() end,
    options = function() ns.Options.Open() end,
    config = function() ns.Options.Open() end,
    lock = function() ns.Window.SetLocked(true) end,
    unlock = function() ns.Window.SetLocked(false) end,
    reset = function() ns.Window.ResetPosition() end,
    newsession = function()
        ns.Catches.StartNewSession()
        ns.Print("started a new fishing session.")
    end,
    debug = function()
        ns.debugEnabled = not ns.debugEnabled
        ns.Print("debug messages " .. (ns.debugEnabled and "on" or "off") .. ".")
    end,
    help = function()
        for _, line in ipairs(SLASH_COMMAND_HELP) do
            ns.Print(line)
        end
    end,
}

-- Not "/cozyfishing": that one belongs to the addon "Cozy Fishing" by Mortivux.
SLASH_FISHINGLOVE1 = "/fishing3"
SLASH_FISHINGLOVE2 = "/fishing"
SLASH_FISHINGLOVE3 = "/wacfish"
SlashCmdList.FISHINGLOVE = function(message)
    local command = (message or ""):lower():match("^%s*(%S*)")
    local handler = slashCommandHandlers[command] or slashCommandHandlers.help
    handler()
end
