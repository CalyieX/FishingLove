--[[
The window's gold frame, on every client. Its lights are a retail effect:
always on retail, elsewhere with "Retail effects" (ns.RetailEffects, Bite.lua).

The frame is the one around Cozy's own icon, cut out of the logo
(tools/make_rim.py): 256 px textures cut in nine with SetTexCoord, corners of
40 units that never stretch. Its outer edge is 17 units outside the window, so
the stars in the corners cover nothing; the glow has 7 more. The window's square
background is switched off, ours follows the rounded edge. On the frame: a glow
that breathes, a shimmer going once round in 9 s (a light layer seen through a
moving mask), a flare on a bite, and on a catch two lights running from the
bottom up. Textures on a frame without mouse: no click is taken.

A client without mask textures keeps the frame and the glow, without the moving
lights; why is written to FishingLoveDB.frameProblem and said once.
]]

local ADDON_NAME, ns = ...

local WindowFrame = {}
ns.WindowFrame = WindowFrame

local MEDIA = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\"
local EDGE, PAD, CORNER = 17, 7, 40 -- the frame's outer edge, the glow's room, a corner piece
local OUTSIDE = EDGE + PAD
local CUTS = { 0, 0.375, 0.625, 1 }
local BAND = 10 -- the lights run along the middle of the band, this far inside the holder
local BREATH_SECONDS = 4.5 -- there and back
local LAP_SECONDS = 9
local SHIMMER_SIZE, CATCH_SIZE = 190, 130
local BITE_FLASH_SECONDS, CATCH_SECONDS = 1.6, 1.7

-- Where the nine pieces begin and end: the frame's side and the offset from it.
local ACROSS = { { "LEFT", 0 }, { "LEFT", CORNER }, { "RIGHT", -CORNER }, { "RIGHT", 0 } }
local DOWN = { { "TOP", 0 }, { "TOP", -CORNER }, { "BOTTOM", CORNER }, { "BOTTOM", 0 } }

local window, holder
local bittenAt, caughtAt, wasLit
local elapsedTotal = 0

local function Layer(file, sublevel, add, under)
    local pieces = {}
    for row = 1, 3 do
        for column = 1, 3 do
            local texture = (under or holder):CreateTexture(nil, under and "BACKGROUND" or "ARTWORK", nil, sublevel)
            texture:SetTexture(MEDIA .. file)
            texture:SetTexCoord(CUTS[column], CUTS[column + 1], CUTS[row], CUTS[row + 1])
            local left, top = ACROSS[column], DOWN[row]
            local right, bottom = ACROSS[column + 1], DOWN[row + 1]
            texture:SetPoint("TOPLEFT", holder, top[1] .. left[1], left[2], top[2])
            texture:SetPoint("BOTTOMRIGHT", holder, bottom[1] .. right[1], right[2], bottom[2])
            if add then
                texture:SetBlendMode("ADD")
            end
            pieces[#pieces + 1] = texture
        end
    end
    return pieces
end

local function Show(pieces, alpha)
    for _, texture in ipairs(pieces or {}) do
        texture:SetAlpha(alpha)
        texture:SetShown(alpha > 0)
    end
end

-- A light layer seen only through its own soft round mask.
local function Masked(size, sublevel)
    local pieces = Layer("CozyRimLight", sublevel, true)
    Show(pieces, 0)
    local mask = holder.CreateMaskTexture and holder:CreateMaskTexture()
    if not mask then
        error("this client has no mask textures")
    end
    mask:SetTexture(MEDIA .. "WindowFrameMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:SetSize(size, size)
    for _, texture in ipairs(pieces) do
        texture:AddMaskTexture(mask)
    end
    pieces.mask = mask
    return pieces
end

-------------------------------------------------------------------------------
-- The lights
-------------------------------------------------------------------------------

local function Smooth(from, to, value)
    local t = math.min(math.max((value - from) / (to - from), 0), 1)
    return t * t * (3 - 2 * t)
end

-- Puts a mask on the band: 0 is the top left, going clockwise, 1 the same again.
local function PutOnBand(pieces, share)
    local width = window:GetWidth() + 2 * OUTSIDE - 2 * BAND
    local height = window:GetHeight() + 2 * OUTSIDE - 2 * BAND
    local along = (share % 1) * 2 * (width + height)
    local x, y
    if along < width then
        x, y = along, 0
    elseif along < width + height then
        x, y = width, along - width
    elseif along < 2 * width + height then
        x, y = 2 * width + height - along, height
    else
        x, y = 0, 2 * (width + height) - along
    end
    pieces.mask:ClearAllPoints()
    pieces.mask:SetPoint("CENTER", holder, "TOPLEFT", BAND + x, -BAND - y)
end

-- The middle of the bottom edge, as a share of the way round.
local function BottomShare()
    local width = window:GetWidth() + 2 * OUTSIDE - 2 * BAND
    local height = window:GetHeight() + 2 * OUTSIDE - 2 * BAND
    return (width + height + width / 2) / (2 * (width + height))
end

local function Draw()
    local now = GetTime()
    local parts = WindowFrame.parts
    local lit = ns.Bite.IsLit()
    if lit and not wasLit then
        bittenAt = now
    end
    wasLit = lit

    local flash = 0
    if bittenAt and now - bittenAt < BITE_FLASH_SECONDS then
        local q = now - bittenAt
        flash = math.min(1, Smooth(0, 0.10, q) * (1 - Smooth(0.12, 0.48, q))
            + 0.8 * Smooth(0.40, 0.55, q) * (1 - Smooth(0.62, 1.5, q)))
    end
    local top, envelope = 0, 0
    local since = caughtAt and now - caughtAt
    if since and since < CATCH_SECONDS then
        envelope = Smooth(0, 0.15, since) * (1 - Smooth(0.95, 1.6, since))
        top = Smooth(0.8, 1.05, since) * (1 - Smooth(1.1, 1.7, since))
    end

    if not ns.RetailEffects() then -- the gold frame alone, at rest
        for _, pieces in ipairs({ parts.glow, parts.bite, parts.shimmer, parts.catch[1], parts.catch[2] }) do
            Show(pieces, 0)
        end
        return
    end

    local breath = 0.5 - 0.5 * math.cos(2 * math.pi * elapsedTotal / BREATH_SECONDS)
    Show(parts.glow, math.min(1, 0.10 + 0.24 * breath + 0.55 * flash + 0.55 * top + 0.25 * envelope))
    local whole = math.min(1, 0.42 * flash + 0.35 * top)
    for _, texture in ipairs(parts.bite) do
        texture:SetVertexColor(1, 0.93, 0.78)
    end
    Show(parts.bite, whole)

    if not parts.shimmer[1] then
        return -- no masks on this client
    end
    PutOnBand(parts.shimmer, elapsedTotal / LAP_SECONDS)
    Show(parts.shimmer, 0.8 * (1 - 0.5 * flash))
    local go = envelope > 0 and Smooth(0, 1, since) or 0
    for index, way in ipairs({ 1, -1 }) do
        local pieces = parts.catch[index]
        if envelope > 0 then
            PutOnBand(pieces, BottomShare() + way * 0.5 * go)
        end
        Show(pieces, envelope)
    end
end

-------------------------------------------------------------------------------
-- Building
-------------------------------------------------------------------------------

local function Build()
    holder = CreateFrame("Frame", nil, window)
    holder:SetPoint("TOPLEFT", window, "TOPLEFT", -OUTSIDE, OUTSIDE)
    holder:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", OUTSIDE, -OUTSIDE)
    holder:SetFrameLevel(window:GetFrameLevel() + 10)
    WindowFrame.holder = holder
    local parts = {
        fill = Layer("CozyRimFill", -8, false, window), -- under the window's content
        frame = Layer("CozyRim", 0, false),
        glow = Layer("CozyRimGlow", 1, true),
        bite = Layer("CozyRimLight", 3, true),
        shimmer = {},
        catch = { {}, {} },
    }
    WindowFrame.parts = parts
    Show(parts.bite, 0)
    local ok, problem = pcall(function()
        local shimmer = Masked(SHIMMER_SIZE, 2)
        local one, two = Masked(CATCH_SIZE, 4), Masked(CATCH_SIZE, 5)
        parts.shimmer, parts.catch = shimmer, { one, two }
    end)
    if not ok then
        ns.db.frameProblem = tostring(problem)
        ns.Print("the moving lights on the window frame are not available here: " .. tostring(problem))
    end
    holder:SetScript("OnUpdate", function(_, elapsedSeconds)
        elapsedTotal = elapsedTotal + elapsedSeconds
        Draw()
    end)
    Draw()
end

-- The window's background in the frame's shape: the theme's color and opacity.
function WindowFrame.Fill(color, opacity)
    for _, texture in ipairs(WindowFrame.parts.fill) do
        texture:SetVertexColor(color[1], color[2], color[3])
        texture:SetAlpha(opacity)
        texture:SetShown(true)
    end
end

-- Window.lua hands over its window.
function WindowFrame.Attach(owner)
    window = owner
    bittenAt, caughtAt, wasLit = nil, nil, nil
    Build()
    window:SetClampRectInsets(-EDGE, EDGE, EDGE, -EDGE)
    -- the gold frame is part of the window: it can be grabbed to move it
    window:SetHitRectInsets(-EDGE, -EDGE, -EDGE, -EDGE)
end

ns.On("FISHINGLOVE_CAUGHT", function()
    caughtAt = GetTime()
end)
