--[[
The bite, heard by the addon itself.

The game tells addons nothing about a bite. It does tell them how loud any
playing sound is: C_Sound.GetSoundScaledVolume(soundHandle). Handles are
numbered in the order the sounds start, so a silent file played as the line
goes out tells where this cast's sounds begin. Measured on 22.12. over 12
casts: your own bobber landing (in the first moment) is 0.96 to 1.0, the bite
0.75 to 0.84, everything else after 2 seconds at most 0.57. A sound counts as
the bite when it is nearly as loud as your own landing was.

Later that night the bite came in at only 0.47 to 0.63 of the landing. So each
catch teaches: the loudest sound just before the line came in was the bite, and
the share asked for follows the quietest of your last few (never below 0.44,
never above 0.66). A sound louder than 0.9 of a landing is someone's landing.

Nothing is changed in the game, no key or click is touched: the icon glows and
shakes (with arcs of light and two jumping fish on retail, and on the others if
asked). One line per cast goes to FishingLoveDB.biteLog (the last 60).
]]

local ADDON_NAME, ns = ...

local Bite = {}
ns.Bite = Bite

local SILENCE = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\Silence.ogg"
local STEP = 0.05
local AHEAD = 80           -- so many handles past the newest sound are looked at
local LANDING_SECONDS = 0.3 -- your own bobber lands at once
local SKIP_SECONDS = 2     -- nothing this early is a bite
local SHARE = 0.66         -- of the landing: between the loudest other (0.57) and the quietest bite (0.75)
local LEAST_SHARE = 0.44   -- what is learned never goes below this: others reach 0.4 all the time
local OF_LEARNED = 0.9     -- a little under the quietest of your own recent bites
local LEARN_FROM = 4       -- catches remembered
local BITE_BEFORE_END = 3  -- seconds: the bite you caught was this shortly before the line came in
local MOST_SHARE = 0.9     -- bites reach 0.85; a splash louder than this is a bobber landing
-- On MoP Classic your bite is as loud as your landing (measured 23.12.: 0.76
-- and 0.76), so only a splash clearly louder is someone else's. Classic Era and
-- TBC are taken to be the same; not measured there. Retail too (measured on
-- bazz, 23.12.: 0.76 and 0.76).
local CLASSIC_MOST_SHARE = 1.1
local NO_LANDING = 0.5     -- below this share of the usual: a stranger's sound (up to 0.43), not your landing
local SILENT = 0.05
local KEEP_LINES = 60
-- How long a bite shows: the figure shakes, it glows and the title flashes. A
-- bite this old, with the line still out, was missed. The game does not say how
-- long a fish stays on (players report 2 to 4 s).
local BITE_SECONDS = 3
local SWING = math.rad(14)
-- MoP Classic (and maybe Classic Era and TBC) has no nameplate to hang the hook on: away from the bobber a bite
-- must catch the eye, so the hook grows a little and its outline shines twice as
-- bright. No frame picture behind it: the square one was disliked in the game.
local CLASSIC_GROWTH = 1.3
-- A right press this recent may be reeling in: not called missed yet, so the
-- title does not flash red while the line comes in.
local REEL_SECONDS = 0.5

local frame = CreateFrame("Frame")
Bite.frame = frame

local cast -- what is listened to while the line is out
local usual -- your last landing heard, per unit of the volume sliders
local bittenAt, litUntil
local missedFrom, pressedAt
local heardLast -- share of the loudest sound near the end of the last cast: learned if it caught

local function Round(value)
    return math.floor(value * 100 + 0.5) / 100
end

-- Volumes for the log: at a Fishing volume of 1 percent they are near 0.01.
local function Volume(value)
    return math.floor(value * 10000 + 0.5) / 10000
end

local function Sliders()
    local product = 1
    for _, name in ipairs({ "Sound_MasterVolume", "Sound_SFXVolume" }) do
        local ok, value = pcall(C_CVar.GetCVar, name)
        value = ok and not ns.IsSecret(value) and tonumber(value)
        product = product * (value or 1)
    end
    return product
end

-------------------------------------------------------------------------------
-- The look
-------------------------------------------------------------------------------

function Bite.IsLit()
    return litUntil ~= nil and GetTime() < litUntil
end

function Bite.IsMissed()
    local now = GetTime()
    return missedFrom ~= nil and now >= missedFrom and ns.Casting.IsLineOut()
        and not (pressedAt and now - pressedAt < REEL_SECONDS)
end

local shaking -- the figure is turned right now

local function Upright()
    if shaking then
        shaking = false
        ns.biteIcon.icon:SetRotation(0)
    end
end

local grown -- the hook is large right now

local function Grow(large)
    if large == (grown or false) then return end
    grown = large
    local size = math.floor(ns.BITE_ICON_SIZE * (large and CLASSIC_GROWTH or 1) + 0.5)
    ns.biteIcon.icon:SetSize(size, size)
    Bite.glow:SetSize(size, size)
    Bite.broad:SetSize(size, size)
    if not large then Bite.broad:Hide() end
end

-------------------------------------------------------------------------------
-- The bite effect: two arcs of light and two jumping fish
-------------------------------------------------------------------------------

-- Our own flipbooks, one cell at a time with SetTexCoord. The textures hang on
-- the button and are only anchored: over the bobber plate nothing may be
-- measured. Textures take no clicks. Sizes and places are those of the accepted
-- preview, drawn there for a hook of 56. Retail always has it, the
-- others only when asked ("Retail effects"); off, nothing is built.
local FX_SCALE = ns.BITE_ICON_SIZE / 56
local FX_FPS = 20
local ARC_INTRO, ARC_FRAMES, ARC_COLUMNS, ARC_ROWS = 8, 32, 8, 4
local FISH_FRAMES, FISH_COLUMNS, FISH_ROWS = 28, 8, 4
local FISH_JUMPS, FISH_LATER = 2, 0.2
local FADE_SECONDS = 0.3

local function CreateEffect(button)
    local function Piece(file, layer, sublevel, width, height, x, y)
        width, height, x, y = width * FX_SCALE, height * FX_SCALE, x * FX_SCALE, y * FX_SCALE
        local texture = button:CreateTexture(nil, layer, nil, sublevel)
        texture:SetTexture("Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\" .. file)
        texture.place = { width, height, x, y }
        texture:Hide()
        return texture
    end
    -- left arc, right arc (behind the hook), left fish, right fish (before it)
    Bite.fx = {
        Piece("BiteArc", "BACKGROUND", -2, 72, 144, -27, 0),
        Piece("BiteArc", "BACKGROUND", -2, 72, 144, 27, 0),
        Piece("BiteFish", "OVERLAY", 1, 150, 150, -139, 9.4),
        Piece("BiteFish", "OVERLAY", 1, 150, 150, 139, 9.4),
    }
    Bite.fx[1]:SetBlendMode("ADD")
    Bite.fx[2]:SetBlendMode("ADD")
end

local function SizeEffect()
    local factor = grown and CLASSIC_GROWTH or 1
    for _, texture in ipairs(Bite.fx) do
        local width, height, x, y = unpack(texture.place)
        texture:SetSize(width * factor, height * factor)
        texture:ClearAllPoints()
        texture:SetPoint("CENTER", ns.biteIcon, "CENTER", x * factor, y * factor)
    end
end

-- One answer for the bite effect and the lights on the window frame.
function ns.RetailEffects()
    return ns.IsRetail() or ns.settings.retailEffects
end

local function HideEffect()
    for _, texture in ipairs(Bite.fx or {}) do
        texture:Hide()
    end
end

local function ShowCell(texture, index, columns, rows, mirrored, alpha)
    local column, row = index % columns, math.floor(index / columns)
    local left, right = column / columns, (column + 1) / columns
    if mirrored then left, right = right, left end
    texture:SetTexCoord(left, right, row / rows, (row + 1) / rows)
    texture:SetAlpha(alpha)
    texture:Show()
end

local function DrawEffect(now)
    if not ns.RetailEffects() then
        HideEffect()
        return
    end
    if not Bite.fx then
        CreateEffect(ns.biteIcon)
    end
    SizeEffect()
    local seconds = now - bittenAt
    local alpha = math.min(1, (litUntil - now) / FADE_SECONDS)
    local arc = math.floor(seconds * FX_FPS + 1e-6)
    if arc >= ARC_INTRO then
        arc = ARC_INTRO + (arc - ARC_INTRO) % (ARC_FRAMES - ARC_INTRO)
    end
    for side = 0, 1 do
        local mirrored = side == 1
        ShowCell(Bite.fx[1 + side], arc, ARC_COLUMNS, ARC_ROWS, mirrored, alpha)
        local frameNumber = math.floor((seconds - side * FISH_LATER) * FX_FPS + 1e-6)
        if frameNumber >= 0 and frameNumber < FISH_JUMPS * FISH_FRAMES then
            ShowCell(Bite.fx[3 + side], frameNumber % FISH_FRAMES, FISH_COLUMNS, FISH_ROWS, mirrored, alpha)
        else
            Bite.fx[3 + side]:Hide()
        end
    end
end

local function Dark()
    litUntil = nil
    HideEffect()
    if Bite.glow then Grow(false) end
    if Bite.glow then
        Bite.glow:Hide()
        Bite.glow:SetRotation(0)
        Bite.broad:SetRotation(0)
        Upright()
        -- Still out (a sound that was no bite): the gentle swing goes
        -- on.
        if ns.Casting.IsLineOut() then
            ns.SwingHook(true)
        end
    end
end
Bite.Still = Dark

local function CreateLook(button)
    local glow = button:CreateTexture(nil, "BACKGROUND")
    glow:SetTexture(ns.BITE_GLOW)
    glow:SetPoint("CENTER", button, "CENTER")
    glow:SetSize(ns.BITE_ICON_SIZE, ns.BITE_ICON_SIZE)
    glow:Hide()
    Bite.glow = glow
    local broad = button:CreateTexture(nil, "BACKGROUND", nil, -1)
    broad:SetTexture(ns.BITE_GLOW)
    broad:SetBlendMode("ADD")
    broad:SetPoint("CENTER", button, "CENTER")
    broad:SetSize(ns.BITE_ICON_SIZE, ns.BITE_ICON_SIZE)
    broad:Hide()
    Bite.broad = broad
end

local function Draw(now)
    if not litUntil then
        return
    end
    if now >= litUntil then
        Dark()
        return
    end
    ns.SwingHook(false) -- the glow is the outline of a figure that holds still
    -- The outline shakes with the figure, as long as the bite shows.
    local angle = SWING * math.sin((now - bittenAt) * 2 * math.pi * 5)
    ns.biteIcon.icon:SetRotation(angle)
    Bite.glow:SetRotation(angle)
    Bite.broad:SetRotation(angle)
    Bite.broad:SetShown(grown == true)
    Bite.glow:SetAlpha(1)
    shaking = true
    Bite.glow:Show()
    DrawEffect(now)
end

local function LightUp()
    local button = ns.biteIcon
    if not button then
        return
    end
    if not Bite.glow then
        CreateLook(button)
    end
    local now = GetTime()
    if not Bite.IsLit() then
        bittenAt = now
    end
    litUntil = now + BITE_SECONDS
    missedFrom = litUntil
    Grow(ns.IsClassicClient() and not ns.IconOverBobber())
    Draw(now)
end

-------------------------------------------------------------------------------
-- Listening
-------------------------------------------------------------------------------

-- A call into the sound API: the value, or nil after noting what went wrong.
local function Ask(api, handle)
    local ok, value = pcall(api, handle)
    if ns.IsSecret(value) then
        cast.line.state = "secret"
        return nil
    end
    if not ok then
        cast.line.state = "error"
        return nil
    end
    return value
end

local function ChooseReference()
    local sliders = Sliders()
    local expected = (usual or 1) * sliders
    local landing = cast.landing
    if landing > cast.floor and landing >= NO_LANDING * expected then
        cast.ref, cast.line.from = landing, "landing"
        if sliders > 0 then
            usual = landing / sliders
        end
    else
        cast.ref, cast.line.from = expected, usual and "last" or "default"
    end
    cast.line.ref = Volume(cast.ref)
    -- louder than this is a landing, also when yours was heard only faintly
    cast.most = ((ns.IsClassicClient() or ns.IsRetail()) and CLASSIC_MOST_SHARE or MOST_SHARE) * math.max(cast.ref, expected)
    local share = SHARE
    local learned = ns.db.biteShares
    if learned and #learned > 0 then
        share = math.min(SHARE, math.max(LEAST_SHARE, OF_LEARNED * math.min(unpack(learned))))
    end
    cast.least = share * cast.ref
    cast.line.share = Round(share)
end

local function Judge(sound)
    if not sound.hit and sound.from >= SKIP_SECONDS and sound.volume > cast.floor
        and sound.volume >= cast.least and sound.volume <= cast.most then
        sound.hit = true
        local text = Volume(sound.volume) .. "@" .. Round(sound.from)
        cast.line.hits = cast.line.hits and (cast.line.hits .. " " .. text) or text
        LightUp()
    end
end

local function Listen(t)
    for offset = cast.low, cast.top + AHEAD do
        if not cast.dead[offset] then
            local sound = cast.sounds[offset]
            if Ask(C_Sound.IsPlaying, cast.base + offset) then
                if not sound then
                    sound = { from = t, volume = 0 }
                    cast.sounds[offset] = sound
                    cast.top = math.max(cast.top, offset)
                end
                local volume = Ask(C_Sound.GetSoundScaledVolume, cast.base + offset)
                if type(volume) == "number" then
                    sound.volume = math.max(sound.volume, volume)
                    cast.loudest = math.max(cast.loudest, volume)
                    if sound.from <= LANDING_SECONDS then
                        cast.landing = math.max(cast.landing, volume)
                    end
                end
            elseif sound or offset <= cast.top - AHEAD then
                cast.dead[offset] = true
            end
        end
    end
    while cast.dead[cast.low] do
        cast.low = cast.low + 1
    end
    if t >= SKIP_SECONDS then
        if not cast.ref then
            ChooseReference()
        end
        for _, sound in pairs(cast.sounds) do
            Judge(sound)
        end
    end
end

local function Finish()
    Dark()
    frame:SetScript("OnUpdate", nil)
    if not cast then
        return
    end
    local line = cast.line
    line.length = Round(GetTime() - cast.start)
    if line.state == "ok" and cast.loudest <= cast.floor then
        line.state = next(cast.sounds) and "silent" or "nothing heard"
    end
    -- the loudest others: how close anything came to the threshold
    local others = {}
    for _, sound in pairs(cast.sounds) do
        if sound.from >= SKIP_SECONDS and not sound.hit then
            others[#others + 1] = sound
        end
    end
    table.sort(others, function(first, second) return first.volume > second.volume end)
    local top = {}
    for index = 1, math.min(4, #others) do
        top[index] = Volume(others[index].volume) .. "@" .. Round(others[index].from)
    end
    line.top = table.concat(top, " ")
    if cast.ref then
        for _, sound in pairs(cast.sounds) do
            local share = sound.volume / cast.ref
            if sound.from >= math.max(SKIP_SECONDS, line.length - BITE_BEFORE_END) and share >= LEAST_SHARE
                and sound.volume <= cast.most and share > (heardLast or 0) then
                heardLast = share
            end
        end
    end
    cast = nil
end

local function OnUpdate()
    local now = GetTime()
    Draw(now)
    if cast and now - cast.last >= STEP - 0.001 then
        cast.last = now
        local ok, problem = pcall(Listen, now - cast.start)
        if not ok then
            cast.line.state = "error"
            cast.line.problem = tostring(problem)
            Finish()
        end
    end
end

local function NewLine()
    local log = ns.db.biteLog or {}
    ns.db.biteLog = log
    local line = { at = date and date("%d.%m %H:%M:%S") or nil, state = "ok" }
    log[#log + 1] = line
    while #log > KEEP_LINES do
        table.remove(log, 1)
    end
    return line
end

ns.On("FISHINGLOVE_CAST_START", function()
    Finish()
    heardLast, missedFrom = nil, nil
    local line = NewLine()
    Bite.line = line
    if not (C_Sound and C_Sound.IsPlaying and C_Sound.GetSoundScaledVolume and PlaySoundFile) then
        line.state = "no api"
        return
    end
    -- the effects channel: with effects off there is no bite to hear either
    local ok, _, handle = pcall(PlaySoundFile, SILENCE, "SFX")
    if not ok or ns.IsSecret(handle) or type(handle) ~= "number" then
        line.state = "no handle"
        return
    end
    local now = GetTime()
    cast = { line = line, base = handle, start = now, last = now, low = 1, top = 0, sounds = {}, dead = {},
        landing = 0, loudest = 0,
        -- volumes come scaled by your sliders, so what counts as silence is too
        floor = SILENT * math.min(1, Sliders()) }
    frame:SetScript("OnUpdate", OnUpdate)
end)

ns.On("FISHINGLOVE_CAST_STOP", Finish)

ns.On("GLOBAL_MOUSE_DOWN", function(mouseButton)
    if mouseButton == "RightButton" then
        pressedAt = GetTime()
    end
end)

ns.On("FISHINGLOVE_CAUGHT", function()
    missedFrom = nil
    if Bite.line then
        Bite.line.loot = true
    end
    if heardLast then
        local learned = ns.db.biteShares or {}
        ns.db.biteShares = learned
        learned[#learned + 1] = Round(heardLast)
        while #learned > LEARN_FROM do
            table.remove(learned, 1)
        end
        heardLast = nil
    end
end)
