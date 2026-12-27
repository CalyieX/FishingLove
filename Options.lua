--[[
The options panel: Options > AddOns > Fishing <3.

Built with the game's Settings API. Each option is registered against a key
in FishingLoveDB.settings (ns.settings), so the panel reads and writes the same
values the rest of Fishing <3 uses. Defaults come from ns.DEFAULT_SETTINGS in
Core.lua. When an option changes, Fishing <3 fires FISHINGLOVE_SETTINGS_CHANGED with
the option's key, and the file that owns the behavior updates itself.
]]

local _, ns = ...

local Options = {}
ns.Options = Options

local settingsCategory

-- Each entry is one control in the panel, in display order. `kind` is
-- "section" (a heading), "checkbox", "dropdown", or "slider".
local OPTION_LIST = {
    { kind = "section", label = "Fishing" },
    {
        kind = "checkbox",
        key = "bobberGlow",
        label = "Glowing bobber",
        tooltip = "While your line is out, a soft light pulses on your own bobber.",
        classicTooltip = "While your line is out, a soft light pulses on your bobber once your pointer has rested on it: Classic does not show the addon where it is.",
    },
    {
        kind = "checkbox",
        key = "retailEffects",
        notRetail = true,
        label = "Retail effects",
        tooltip = "As on retail: on a bite, two arcs of light and two jumping fish around the fishing icon, and lights on the window frame.",
    },
    {
        kind = "checkbox",
        key = "recastFar",
        classicOnly = true,
        label = "Recast when the bobber is out of reach",
        tooltip = "While your line is out and the game does not name your bobber, the right-click that would reel in casts again (not while the icon shows a bite). With the pointer on the bobber it stays a normal click on it.",
    },
    {
        kind = "checkbox",
        key = "farSound",
        classicOnly = true,
        label = "Sound when the bobber is out of reach",
        tooltip = "The raid warning sound right after a cast when the game does not name your bobber, so you know without looking that it is time to cast again.",
    },
    {
        kind = "checkbox",
        key = "zoomOut",
        label = "Zoom out while fishing",
        tooltip = "When you cast, the camera zooms out as far as it goes, and a few seconds after you stop fishing it returns to your zoom. Zoom yourself while fishing and it leaves the camera alone.",
    },
    {
        kind = "checkbox",
        key = "enhanceSounds",
        label = "Enhance fishing sounds",
        tooltip = "While a fishing pole is equipped: master volume and sound effects at full volume, and music and ambient sound off. Your settings come back when the pole comes off.",
        retailTooltip = "While the Fishing <3 window is open: master volume and sound effects at full volume, and music and ambient sound off. Your settings come back when you close it.",
    },
    {
        kind = "checkbox",
        key = "louderBite",
        label = "Louder bite",
        tooltip = "Only while your line is out, whatever your sliders say: sound at your Fishing volume, and music, ambient sound and dialog off. Your settings come back when the line comes in. Sound that is switched off or muted stays that way.",
    },
    {
        kind = "slider",
        key = "fishingVolume",
        label = "Fishing volume",
        tooltip = "How loud the sound effects are while your line is out, with Louder bite on.",
        minimum = 0.01,
        maximum = 1,
        step = 0.01,
        formatValue = function(value)
            return math.floor(value * 100 + 0.5) .. "%"
        end,
    },
    {
        kind = "checkbox",
        key = "notices",
        label = "Fishing messages",
        tooltip = "A short message when your bags are almost full, when your lure has run out, when you catch something for the first time, and what the session brought when you close the window.",
        classicTooltip = "A short message when your bags are almost full, when your lure has run out, when a cast is too far to track, when you catch something for the first time, and what the session brought when you close the window.",
        retailTooltip = "A short message when your bags are almost full, when you catch something for the first time, and what the session brought when you close the window.",
    },

    { kind = "section", label = "Window" },
    {
        kind = "checkbox",
        key = "windowLocked",
        label = "Lock the window",
        tooltip = "A locked window can't be dragged. You can also lock it with /fishing lock.",
    },
    {
        kind = "dropdown",
        key = "windowTheme",
        label = "Theme",
        tooltip = "Colors for the Fishing <3 window.",
        choices = (function()
            local themeChoices = {}
            for _, theme in ipairs(ns.THEMES) do
                themeChoices[#themeChoices + 1] = { value = theme.key, label = theme.label }
            end
            return themeChoices
        end)(),
    },
    {
        kind = "slider",
        key = "windowOpacity",
        label = "Window opacity",
        tooltip = "How solid the window's background is. Text and icons always stay fully visible. You can also hold Shift and turn the mouse wheel over the window.",
        minimum = 0,
        maximum = 1,
        step = 0.05,
        formatValue = function(value)
            return math.floor(value * 100 + 0.5) .. "%"
        end,
    },
}

local function NotifyChanged(settingKey)
    ns.Fire("FISHINGLOVE_SETTINGS_CHANGED", settingKey)
end

-- Register one option's value with the Settings API.
local function RegisterSetting(option)
    local defaultValue = ns.DEFAULT_SETTINGS[option.key]
    local setting = Settings.RegisterAddOnSetting(settingsCategory, "FishingLove_" .. option.key, option.key,
        ns.settings, type(defaultValue), option.label, defaultValue)
    setting:SetValueChangedCallback(function()
        NotifyChanged(option.key)
    end)
    return setting
end

local function AddCheckbox(option)
    local tooltip = (ns.IsRetail() and option.retailTooltip)
        or (ns.IsClassicClient() and option.classicTooltip) or option.tooltip
    Settings.CreateCheckbox(settingsCategory, RegisterSetting(option), tooltip)
end

local function AddDropdown(option)
    local setting = RegisterSetting(option)
    local function GetDropdownChoices()
        local container = Settings.CreateControlTextContainer()
        for _, choice in ipairs(option.choices) do
            container:Add(choice.value, choice.label)
        end
        return container:GetData()
    end
    Settings.CreateDropdown(settingsCategory, setting, GetDropdownChoices, option.tooltip)
end

local function AddSlider(option)
    local setting = RegisterSetting(option)
    local sliderOptions = Settings.CreateSliderOptions(option.minimum, option.maximum, option.step)
    if MinimalSliderWithSteppersMixin and sliderOptions.SetLabelFormatter then
        sliderOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, option.formatValue)
    end
    Settings.CreateSlider(settingsCategory, setting, sliderOptions, option.tooltip)
end

local function BuildOptionsPanel()
    if not (Settings and Settings.RegisterVerticalLayoutCategory) then
        ns.Debug("this client has no Settings API; the options panel is unavailable")
        return
    end
    local layout
    settingsCategory, layout = Settings.RegisterVerticalLayoutCategory("Fishing <3")
    for _, option in ipairs(OPTION_LIST) do
        if option.classicOnly and not ns.IsClassicClient() then
            -- Forever has its nameplates: no such option there
        elseif option.notRetail and ns.IsRetail() then
            -- retail always has the effect
        elseif option.kind == "section" then
            if CreateSettingsListSectionHeaderInitializer then
                layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(option.label))
            end
        elseif option.kind == "checkbox" then
            AddCheckbox(option)
        elseif option.kind == "dropdown" and Settings.CreateDropdown then
            AddDropdown(option)
        elseif option.kind == "slider" and Settings.CreateSlider then
            AddSlider(option)
        end
    end
    Settings.RegisterAddOnCategory(settingsCategory)
end

-- Opens Options > AddOns > Fishing <3. Used by the window's gear button,
-- /bobber options, and right-clicking Fishing <3 in the addons button by the
-- minimap. The options panel can't open during combat.
function Options.Open()
    if not settingsCategory then
        return
    end
    if InCombatLockdown() then
        ns.Print("the options can't open during combat.")
        return
    end
    Settings.OpenToCategory(settingsCategory:GetID())
end

ns.On("PLAYER_LOGIN", BuildOptionsPanel)
