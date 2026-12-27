-- Short messages around fishing: bags almost full, the lure ran out, a fish
-- caught for the first time, and the session on closing the window.
-- Nothing here acts for the player.

local ADDON_NAME, ns = ...

local FEW_SLOTS = 2
local LAST_BAG = 4 -- backpack and four bags; a reagent bag takes no fish

local warnedSlots -- the count last warned about, so it is said once
local hadLure = false

-- `sound`: the name of a game sound, or a function that plays its own.
local function Say(text, sound)
    UIErrorsFrame:AddMessage(text, 1, 0.82, 0)
    print("|cff66ccffFishing <3:|r " .. text)
    if type(sound) == "function" then
        sound()
    elseif PlaySound and SOUNDKIT and SOUNDKIT[sound] then
        PlaySound(SOUNDKIT[sound])
    end
end

-- A short "ponk" of our own for the bags. Should the client refuse the file (a
-- new file needs a restart of the game, a reload is not enough), the map ping
-- plays instead.
local PONK = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\ponk.ogg"
local MAP_PING = 3175

local function PlayPonk()
    local ok, willPlay = false, nil
    if PlaySoundFile then
        ok, willPlay = pcall(PlaySoundFile, PONK, "Master")
    end
    if ok and willPlay then
        return
    end
    if not ns.db.toneNote then -- noted once
        ns.db.toneNote = "the game did not play Media\\ponk.ogg: map ping instead"
        ns.Debug(ns.db.toneNote)
    end
    if PlaySound then
        PlaySound(SOUNDKIT and SOUNDKIT.MAP_PING or MAP_PING, "Master")
    end
end

-- Free slots in ordinary bags, or nil where the game does not say.
local function FreeSlots()
    if not (C_Container and C_Container.GetContainerNumFreeSlots) then
        return nil
    end
    local free = 0
    for bag = 0, LAST_BAG do
        local slots, bagType = C_Container.GetContainerNumFreeSlots(bag)
        if ns.IsSecret(slots) then
            return nil
        end
        if (bagType or 0) == 0 then
            free = free + (slots or 0)
        end
    end
    return free
end

local function CheckBags()
    local free = FreeSlots()
    if not free or free > FEW_SLOTS then
        warnedSlots = nil
    elseif free ~= warnedSlots then
        warnedSlots = free
        Say(free == 0 and "Your bags are full." or "Bags almost full: " .. free .. " free.", PlayPonk)
    end
end

local function CheckLure()
    local hasLure = GetWeaponEnchantInfo()
    if ns.IsSecret(hasLure) then
        return
    end
    if hadLure and not hasLure then
        Say("Your lure has run out.", "RAID_WARNING")
    end
    hadLure = hasLure and true or false
end

ns.On("FISHINGLOVE_CAST_START", function()
    if not ns.settings.notices then
        return
    end
    CheckBags()
    if ns.IsPoleEquipped() then
        CheckLure()
    end
end)

-- Closing the window ends Fishing mode: say what the session brought, once.
local summedTally, summedCatches
ns.On("FISHINGLOVE_WINDOW_CLOSED", function()
    if not ns.settings.notices then
        return
    end
    local tally = ns.Catches.GetTally("session")
    if tally.catches == 0 or (tally == summedTally and tally.catches == summedCatches) then
        return
    end
    summedTally, summedCatches = tally, tally.catches
    local parts = { tally.catches .. " caught in " .. tally.casts .. " casts",
        math.max(1, math.floor(ns.Catches.GetSessionFishingSeconds() / 60 + 0.5)) .. " min" }
    local gain = ns.Catches.GetSessionSkillGain()
    if gain > 0 then
        parts[#parts + 1] = "Fishing +" .. gain
    end
    print("|cff66ccffFishing <3:|r This session: " .. table.concat(parts, ", ") .. ".")
end)

-- Classic only: the client does not name a far bobber, so it cannot be
-- tracked. The line stays on screen until the next cast or the line comes in.
-- A frame of its own: the game's error text fades. It takes no mouse, so the
-- click beneath it still reaches the game.
local farFrame, farText

local function HideFar()
    if farFrame then
        farFrame:Hide()
    end
end

local function ShowFar(text)
    if not farFrame then
        farFrame = CreateFrame("Frame", nil, UIParent)
        farFrame:SetSize(1, 1)
        farText = farFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        farText:SetPoint("BOTTOM")
        ns.farNotice = farFrame
    end
    -- just above the waiting icon, also with its bite size
    farFrame:ClearAllPoints()
    farFrame:SetPoint("BOTTOM", UIParent, "TOP", 0, 36 - UIParent:GetHeight() * ns.HOME_DOWN)
    farText:SetText(text)
    farFrame:Show()
    print("|cff66ccffFishing <3:|r " .. text)
end

ns.On("FISHINGLOVE_BOBBER_FAR", function(recasts, otherTarget)
    if not ns.settings.notices then
        return
    end
    ShowFar((otherTarget and "Something else has the target: can't track your bobber. "
        or "Bobber too far: can't track it. ")
        .. (recasts and "Right-click to cast again, or click the bobber." or "Click the bobber itself to reel in."))
end)

-- A right-click while the icon glows and no bobber is named: nothing is cast,
-- and only a click on the bobber brings the fish in.
ns.On("FISHINGLOVE_BITE_UNTRACKED", function()
    if ns.settings.notices then
        ShowFar("Bite! We can't track this bobber: click the bobber itself.")
    end
end)

-- A far cast sounds the raid warning. It has its own switch: it sounds with
-- the messages off too.
local RAID_WARNING = 8959

ns.On("FISHINGLOVE_BOBBER_FAR", function()
    if ns.settings.farSound then
        local ok, willPlay = false, nil
        if PlaySound then
            ok, willPlay = pcall(PlaySound, SOUNDKIT and SOUNDKIT.RAID_WARNING or RAID_WARNING)
        end
        ns.NoteCast("tone", ok and willPlay and true or false)
    end
end)

ns.On("FISHINGLOVE_CAST_START", HideFar)
ns.On("FISHINGLOVE_CAST_STOP", HideFar)

-- The catch is counted before this is told: a lifetime count equal to what
-- just came in means it was never caught before. Grey items stay quiet.
ns.On("FISHINGLOVE_CAUGHT", function(loot)
    if not ns.settings.notices then
        return
    end
    for _, item in ipairs(loot) do
        if item.itemID and (item.quality or 0) > 0
            and ns.charDB.lifetime.items[item.itemID] == item.count then
            Say("First time caught: " .. tostring(item.name), "IG_QUEST_LIST_COMPLETE")
        end
    end
end)
