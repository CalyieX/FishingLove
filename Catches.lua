--[[
Catch tracking and fishing auto-loot.

A catch is the loot window that opens after you hook a fish. Fishing <3 counts:

* casts: each time the line goes out,
* catches: each fishing loot window, with every item in it,
* escapes: "Your fish got away." (your skill is low for the water),
* early hooks: "No fish are hooked." (you hooked before the bite).

It keeps those counts in three scopes, which are the window's tabs:

* Session: since you logged in, or since a break of 30 minutes or more.
* Zone: everything this character caught in the zone you're in.
* All time: everything this character caught with Fishing <3.

Fish per hour uses only time spent fishing: the time between casts counts,
but a gap of more than two minutes between casts is a break and doesn't.
]]

local _, ns = ...

local Catches = {}
ns.Catches = Catches

local NEW_SESSION_AFTER_IDLE_SECONDS = 30 * 60
local MAX_GAP_COUNTED_AS_FISHING_SECONDS = 2 * 60

local ITEM_LOOT_SLOT_TYPE = (Enum.LootSlotType and Enum.LootSlotType.Item) or LOOT_SLOT_ITEM or 1

-- The current session's tally, plus the extra fields only a session has.
local session

-- Set when the line goes out; the next fishing loot window is its catch.
-- (The loot window can report itself more than once.)
local isWaitingForCatch = false

-------------------------------------------------------------------------------
-- Sessions
-------------------------------------------------------------------------------

function Catches.StartNewSession()
    session = ns.NewTally()
    session.startedAt = GetTime()
    session.fishingSeconds = 0   -- time between casts, breaks left out
    session.lastCastAt = nil
    session.startingSkill = nil  -- fishing skill when the session began
    ns.Fire("FISHINGLOVE_STATS_CHANGED")
end

-------------------------------------------------------------------------------
-- Zones
-------------------------------------------------------------------------------

function Catches.GetZoneName()
    local zoneName = GetRealZoneText()
    if not zoneName or zoneName == "" or ns.IsSecret(zoneName) then
        return "Unknown zone"
    end
    return zoneName
end

local function GetZoneTally(zoneName)
    local zones = ns.charDB.zones
    if not zones[zoneName] then
        zones[zoneName] = ns.NewTally()
    end
    return zones[zoneName]
end

-- Every tally an event counts toward: session, this zone, and lifetime.
local function GetTalliesToCount()
    return { session, GetZoneTally(Catches.GetZoneName()), ns.charDB.lifetime }
end

-------------------------------------------------------------------------------
-- Scopes for the window
-------------------------------------------------------------------------------

-- `scopeKey` is "session", "zone", or "lifetime".
function Catches.GetTally(scopeKey)
    if scopeKey == "zone" then
        return ns.charDB.zones[Catches.GetZoneName()] or ns.NewTally()
    elseif scopeKey == "lifetime" then
        return ns.charDB.lifetime
    end
    return session
end

-- The tally's items as a list sorted by count, most caught first. Each
-- entry has: itemID, count, share (of all items in the tally, 0 to 1),
-- name, icon, quality.
function Catches.GetSortedItems(tally)
    local entries = {}
    local totalCount = 0
    for itemID, count in pairs(tally.items) do
        totalCount = totalCount + count
        local info = ns.db.itemInfo[itemID] or {}
        entries[#entries + 1] = {
            itemID = itemID,
            count = count,
            name = info.name or ("item " .. itemID),
            icon = info.icon,
            quality = info.quality or 1,
        }
    end
    for _, entry in ipairs(entries) do
        entry.share = totalCount > 0 and entry.count / totalCount or 0
    end
    table.sort(entries, function(first, second)
        if first.count ~= second.count then
            return first.count > second.count
        end
        return first.name < second.name
    end)
    return entries
end

-- Seconds spent fishing this session, including the cast in progress.
function Catches.GetSessionFishingSeconds()
    local seconds = session.fishingSeconds
    if session.lastCastAt then
        seconds = seconds + math.min(GetTime() - session.lastCastAt, MAX_GAP_COUNTED_AS_FISHING_SECONDS)
    end
    return seconds
end

-- Catches per hour this session, or nil until there's a minute of fishing.
function Catches.GetSessionCatchesPerHour()
    local seconds = Catches.GetSessionFishingSeconds()
    if seconds < 60 then
        return nil
    end
    return session.catches / seconds * 3600
end

-------------------------------------------------------------------------------
-- Fishing skill
-------------------------------------------------------------------------------

-- Returns skill, maximum skill, and bonus (from the pole and lure), or nil
-- if the character doesn't know Fishing.
-- Classic Era and TBC know no professions list: Fishing is one of the skill lines, named
-- like the spell. A folded header hides it.
local function SkillFromSkillLines()
    if not (GetNumSkillLines and GetSkillLineInfo and ns.fishingSpellName) then
        return nil
    end
    for index = 1, GetNumSkillLines() do
        local name, isHeader, _, rank, _, modifier, maxRank = GetSkillLineInfo(index)
        if not ns.IsSecret(name) and name == ns.fishingSpellName and not isHeader
            and rank and not ns.IsSecret(rank) then
            return rank, maxRank, modifier or 0
        end
    end
    return nil
end

function Catches.GetFishingSkill()
    if ns.IsEraOrTBC() then
        return SkillFromSkillLines()
    end
    if not (GetProfessions and GetProfessionInfo) then
        return nil
    end
    local _, _, _, fishingProfessionIndex = GetProfessions()
    if not fishingProfessionIndex then
        return nil
    end
    local _, _, skill, maxSkill, _, _, _, bonus = GetProfessionInfo(fishingProfessionIndex)
    if skill == nil or ns.IsSecret(skill) then
        return nil
    end
    return skill, maxSkill, bonus or 0
end

-- Skill points gained this session.
function Catches.GetSessionSkillGain()
    local skill = Catches.GetFishingSkill()
    if not skill then
        return 0
    end
    if not session.startingSkill then
        session.startingSkill = skill
    end
    return skill - session.startingSkill
end

-------------------------------------------------------------------------------
-- Counting
-------------------------------------------------------------------------------

local function OnLineOut()
    local now = GetTime()
    if session.lastCastAt and now - session.lastCastAt > NEW_SESSION_AFTER_IDLE_SECONDS then
        Catches.StartNewSession()
    end
    if session.lastCastAt then
        local gapSeconds = now - session.lastCastAt
        if gapSeconds <= MAX_GAP_COUNTED_AS_FISHING_SECONDS then
            session.fishingSeconds = session.fishingSeconds + gapSeconds
        end
    end
    session.lastCastAt = now
    Catches.GetSessionSkillGain()  -- records the starting skill on the first cast

    for _, tally in ipairs(GetTalliesToCount()) do
        tally.casts = tally.casts + 1
    end
    isWaitingForCatch = true
    ns.Fire("FISHINGLOVE_STATS_CHANGED")
end

-- Remember an item's name, icon, and quality so the window can show it
-- without asking the game again.
local function RememberItemInfo(itemID, name, icon, quality)
    if ns.IsSecret(name) or ns.IsSecret(icon) or ns.IsSecret(quality) then
        return
    end
    ns.db.itemInfo[itemID] = { name = name, icon = icon, quality = quality }
end

local function GetLootSlotItemID(lootSlotIndex)
    local itemLink = GetLootSlotLink(lootSlotIndex)
    if not itemLink or ns.IsSecret(itemLink) then
        return nil
    end
    return (C_Item.GetItemInfoInstant(itemLink))
end

local function RecordCatch()
    isWaitingForCatch = false
    local loot = {}
    local tallies = GetTalliesToCount()
    for lootSlotIndex = 1, GetNumLootItems() do
        if GetLootSlotType(lootSlotIndex) == ITEM_LOOT_SLOT_TYPE then
            local icon, name, quantity, _, quality = GetLootSlotInfo(lootSlotIndex)
            local itemID = GetLootSlotItemID(lootSlotIndex)
            if itemID then
                RememberItemInfo(itemID, name, icon, quality)
                local caughtCount = (quantity and not ns.IsSecret(quantity) and quantity > 0) and quantity or 1
                loot[#loot + 1] = { icon = icon, name = name, quality = quality, itemID = itemID, count = caughtCount }
                for _, tally in ipairs(tallies) do
                    tally.items[itemID] = (tally.items[itemID] or 0) + caughtCount
                end
            end
        end
    end
    for _, tally in ipairs(tallies) do
        tally.catches = tally.catches + 1
    end
    ns.Fire("FISHINGLOVE_STATS_CHANGED")
    ns.Fire("FISHINGLOVE_CAUGHT", loot)
end

-- Take every item, last slot first so the slot numbers don't shift.
local function LootEverything()
    for lootSlotIndex = GetNumLootItems(), 1, -1 do
        if LootSlotHasItem(lootSlotIndex) then
            LootSlot(lootSlotIndex)
        end
    end
end

-- The icon already shows the catch, so the game's loot window only lies on
-- top of it. It is shrunk out of sight, not closed: closing would give up
-- items that don't fit into the bags.
local hiddenLootScale
local lootHide = 0 -- counts hides, so an old timer leaves a newer one alone

-- LootFrame is an Edit Mode frame: its SetScale is the manager's own, which
-- addon code must not call. SetScaleBase is the plain one.
local function SetLootScale(scale)
    local set = LootFrame.SetScaleBase or LootFrame.SetScale
    set(LootFrame, scale)
end

local function ShowLootWindowAgain()
    if hiddenLootScale then
        SetLootScale(hiddenLootScale)
        hiddenLootScale = nil
    end
end

local function HideLootWindow()
    if not LootFrame then
        return
    end
    hiddenLootScale = hiddenLootScale or LootFrame:GetScale()
    SetLootScale(0.001)
    lootHide = lootHide + 1
    local mine = lootHide
    -- By then the window is gone. If it isn't, something could not be taken,
    -- so it has to be seen. Restoring at LOOT_CLOSED would show it fading out.
    C_Timer.After(1.5, function()
        if lootHide == mine then
            ShowLootWindowAgain()
        end
    end)
end

-- What you caught appears where the hook was, the game's own item icon with its
-- name for each thing, one below the other, fish or not. Then the icon hops into
-- the backpack button while the name fades where it stood. It starts from the
-- loot itself, so it needs no word from the bags. Nothing here touches a button
-- of the game: the backpack is only measured.
local FLIGHT_SECONDS, FLASH_SECONDS = 0.8, 0.4
local HOLD_SECONDS = 1 -- the catch and its name stay this long, then set off
local NEXT_SECONDS = 0.15 -- the next thing follows this much later
local NAME_FADE_SECONDS = 0.4
local ROW_STEP, NAME_GAP = 56, 2
local FADE_IN_SECONDS = 0.15
local ARC_HEIGHT, HOP_HEIGHT, HOPS = 80, 30, 3
local SIZE_AT_HOOK, SIZE_AT_BAG = 36, 22
local flyers = {}
Catches.flyers = flyers

local function CentreOf(frame)
    if not (frame and frame:IsVisible()) then
        return
    end
    local x, y = frame:GetCenter()
    if x then
        local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
        return x * scale, y * scale
    end
end

-- The backpack button of the game's bar; hidden or gone: the bottom right.
local function BackpackSpot()
    local ok, x, y = pcall(CentreOf, MainMenuBarBackpackButton)
    if ok and x then
        return x, y
    end
    return UIParent:GetWidth() - 40, 40
end

local function Fly(self, elapsed)
    self.time = self.time + elapsed
    local t = math.max(0, math.min(1, self.time / FLIGHT_SECONDS))
    local eased = t * t * (3 - 2 * t)
    local x = self.fromX + (self.toX - self.fromX) * eased
    -- one big toss with small hops on it that die away towards the bag
    local lift = math.sin(t * math.pi) * ARC_HEIGHT
        + math.abs(math.sin(t * math.pi * HOPS)) * HOP_HEIGHT * (1 - t)
    local y = self.fromY + (self.toY - self.fromY) * eased + lift
    local size = SIZE_AT_HOOK + (SIZE_AT_BAG - SIZE_AT_HOOK) * eased
    -- On the plate it holds still. The way from there to the bag cannot be
    -- measured, so the hop starts at the substitute spot and fades in there.
    if self.pinned and self.time > 0 then
        self.pinned, self.wasPinned = false, true
    end
    if not self.pinned then
        self:ClearAllPoints()
        self:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
    end
    self:SetAlpha(self.wasPinned and self.time > 0 and math.min(1, self.time / FADE_IN_SECONDS) or 1)
    self:SetSize(size, size)
    self.lootName:SetAlpha(math.max(0, math.min(1, 1 - self.time / NAME_FADE_SECONDS)))
    -- arrived: the thing is gone into the bag, which lights up for a moment
    self.icon:SetAlpha(t < 1 and 1 or 0)
    self.flash:SetSize(size * 1.8, size * 1.8)
    self.flash:SetAlpha(t < 1 and 0 or math.max(0, 1 - (self.time - FLIGHT_SECONDS) / FLASH_SECONDS))
    if self.time >= FLIGHT_SECONDS + FLASH_SECONDS then
        self:Hide()
    end
end

local function NewFlyer()
    local flyer = CreateFrame("Frame", nil, UIParent)
    flyer:Hide()
    flyer:SetFrameStrata("MEDIUM") -- under the game's options and menus
    flyer:SetFrameLevel(500) -- but over the window and the bag buttons
    flyer.icon = flyer:CreateTexture(nil, "ARTWORK")
    flyer.icon:SetAllPoints()
    flyer.flash = flyer:CreateTexture(nil, "OVERLAY")
    flyer.flash:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    flyer.flash:SetBlendMode("ADD")
    flyer.flash:SetPoint("CENTER")
    flyer.lootName = flyer:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    flyer:SetScript("OnUpdate", Fly)
    flyers[#flyers + 1] = flyer
    return flyer
end

local function IdleFlyer()
    for _, flyer in ipairs(flyers) do
        if not flyer:IsShown() then
            return flyer
        end
    end
    return NewFlyer()
end

-- The icon and the name at their places on the screen, for a hook that is not
-- on a plate (or no longer).
local function PlaceName(flyer)
    flyer.lootName:ClearAllPoints()
    flyer.lootName:SetPoint("TOP", UIParent, "BOTTOMLEFT", flyer.fromX, flyer.fromY - SIZE_AT_HOOK / 2 - NAME_GAP)
end

local function PlaceIcon(flyer)
    flyer:ClearAllPoints()
    flyer:SetPoint("CENTER", UIParent, "BOTTOMLEFT", flyer.fromX, flyer.fromY)
end

ns.On("FISHINGLOVE_PLATE_TAKEN", function()
    for _, flyer in ipairs(flyers) do
        if flyer:IsShown() then
            PlaceName(flyer)
            if flyer.pinned then
                flyer.pinned = false
                PlaceIcon(flyer)
            end
        end
    end
end)

local function NameOf(thing)
    if ns.IsSecret(thing.name) then
        return ""
    end
    return thing.name or ""
end

ns.On("FISHINGLOVE_CAUGHT", function(loot)
    local fromX, fromY = ns.HookSpot()
    if not fromX then
        return -- there was never a hook to hop from
    end
    local toX, toY = BackpackSpot()
    local row = 0
    for _, thing in ipairs(loot) do
        if thing.icon then
            local flyer = IdleFlyer()
            local y = fromY - row * ROW_STEP
            flyer.fromX, flyer.fromY, flyer.toX, flyer.toY = fromX, y, toX, toY
            flyer.time = -HOLD_SECONDS - row * NEXT_SECONDS
            flyer.icon:SetTexture(thing.icon)
            flyer.icon:SetAlpha(1)
            flyer:SetSize(SIZE_AT_HOOK, SIZE_AT_HOOK)
            flyer:ClearAllPoints()
            flyer.lootName:ClearAllPoints()
            flyer.wasPinned = false
            flyer.pinned = ns.PinToHook(flyer, "CENTER", 0, -row * ROW_STEP)
                and ns.PinToHook(flyer.lootName, "TOP", 0, -row * ROW_STEP - SIZE_AT_HOOK / 2 - NAME_GAP)
            if not flyer.pinned then
                PlaceIcon(flyer)
                PlaceName(flyer)
            end
            flyer.lootName:SetText(NameOf(thing))
            local colour = ITEM_QUALITY_COLORS and thing.quality and ITEM_QUALITY_COLORS[thing.quality]
            if colour then
                flyer.lootName:SetTextColor(colour.r, colour.g, colour.b)
            else
                flyer.lootName:SetTextColor(1, 0.82, 0)
            end
            flyer.lootName:SetAlpha(1)
            flyer.flash:SetAlpha(0)
            flyer:SetAlpha(1)
            flyer:Show()
            row = row + 1
        end
    end
end)

-- A fishing catch's loot window opens beside the hook. The game places it anew
-- every time it opens (its Edit Mode place, or under the mouse), so other loot
-- and the saved place need nothing from us. It is an Edit Mode frame: its
-- SetPoint tells the manager, which addon code must not do; SetPointBase is the
-- plain one. It hangs on a spot of our own, so its scale does not matter here.
local BESIDE, ABOVE = 30, 20
local lootSpot

local function LootWindowBesideHook()
    local x, y = ns.HookSpot()
    if not (x and LootFrame and LootFrame:IsShown()) or LootFrame.isInEditMode then
        return
    end
    local scale = hiddenLootScale or LootFrame:GetScale()
    local width, height = LootFrame:GetWidth() * scale, LootFrame:GetHeight() * scale
    local left = x + BESIDE
    if left + width > UIParent:GetWidth() then
        left = x - BESIDE - width
    end
    left = math.max(0, left)
    local top = math.max(height, math.min(UIParent:GetHeight(), y + ABOVE))
    if not lootSpot then
        lootSpot = CreateFrame("Frame", nil, UIParent)
        lootSpot:SetSize(1, 1)
    end
    lootSpot:ClearAllPoints()
    lootSpot:SetPoint("CENTER", UIParent, "BOTTOMLEFT", left, top)
    local clear = LootFrame.ClearAllPointsBase or LootFrame.ClearAllPoints
    local set = LootFrame.SetPointBase or LootFrame.SetPoint
    clear(LootFrame)
    set(LootFrame, "TOPLEFT", lootSpot, "CENTER", 0, 0)
end

ns.On("LOOT_OPENED", function()
    if not IsFishingLoot() then
        return
    end
    -- at once, and a frame later for whoever places it after us
    pcall(LootWindowBesideHook)
    C_Timer.After(0, function() pcall(LootWindowBesideHook) end)
end)

-- `isGameAutoLooting` is true when the game's own auto loot will take the
-- items, in which case Fishing <3 leaves the looting to it.
ns.On("LOOT_READY", function(isGameAutoLooting)
    if not IsFishingLoot() then
        ShowLootWindowAgain() -- any other loot: at once
        return
    end
    if isWaitingForCatch then
        RecordCatch()
    end
    if ns.settings.autoLootFish or isGameAutoLooting then
        HideLootWindow()
    end
    if ns.settings.autoLootFish and not isGameAutoLooting then
        LootEverything()
    end
end)

local function CountForAllTallies(fieldName)
    for _, tally in ipairs(GetTalliesToCount()) do
        tally[fieldName] = tally[fieldName] + 1
    end
    ns.Fire("FISHINGLOVE_STATS_CHANGED")
end

ns.On("UI_ERROR_MESSAGE", function(_, message)
    if message == nil or ns.IsSecret(message) then
        return
    end
    if ERR_FISH_ESCAPED and message == ERR_FISH_ESCAPED then
        CountForAllTallies("escapes")
    elseif ERR_FISH_NOT_HOOKED and message == ERR_FISH_NOT_HOOKED then
        CountForAllTallies("earlyHooks")
    end
end)

ns.On("FISHINGLOVE_CAST_START", OnLineOut)

ns.On("FISHINGLOVE_DATA_READY", Catches.StartNewSession)

local function OnSkillOrZoneChanged()
    ns.Fire("FISHINGLOVE_STATS_CHANGED")
end

ns.On("SKILL_LINES_CHANGED", OnSkillOrZoneChanged)
ns.On("ZONE_CHANGED_NEW_AREA", OnSkillOrZoneChanged)
