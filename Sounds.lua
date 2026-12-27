--[[
Fishing sounds.

Three separate options, each a CVarLease (see CVarLease.lua), so the changes
are undone even after a reload or disconnect:

* Enhanced fishing sounds ("sounds" lease): while a fishing pole is
  equipped, master volume and sound effects are at full volume and music
  and ambient sound are off, so the splash of a bite is easy to hear.
  Taking the pole off puts your own sound settings back.
* Louder bite ("bite" lease): only while the line is out, fixed volumes
  whatever your sliders say: master full, effects at your Fishing volume,
  music, ambient sound and dialog off. It lies on top of the pole lease, so it is always given
  back first; when the line comes in or a fight starts, what was there
  before is back.

None of them switches sound on: with sound or effects off, or the master or
effects slider at zero, nothing is raised and the window says there is no
bite indicator.
* Sound in the background ("background" lease): game sound keeps playing
  when WoW isn't the active window, so you hear the splash while you're in
  another app. By default this is only while a fishing pole is equipped;
  the option can make it always, or off. When it doesn't apply, your own
  setting is back.
]]

local _, ns = ...

local Sounds = {}
ns.Sounds = Sounds

local FISHING_SOUND_CVARS = {
    Sound_MasterVolume = 1,
    Sound_SFXVolume = 1,
    Sound_MusicVolume = 0,
    Sound_AmbienceVolume = 0,
}

local BITE_SOUND_CVARS = { Sound_DialogVolume = 0 }
for cvarName, value in pairs(FISHING_SOUND_CVARS) do
    BITE_SOUND_CVARS[cvarName] = value
end

-- Switched off or muted by a slider at zero: there is no splash to hear, and
-- that is your choice.
function Sounds.IsOff()
    return C_CVar.GetCVar("Sound_EnableAllSound") == "0" or C_CVar.GetCVar("Sound_EnableSFX") == "0"
        or tonumber(C_CVar.GetCVar("Sound_MasterVolume")) == 0 or tonumber(C_CVar.GetCVar("Sound_SFXVolume")) == 0
end

local BACKGROUND_SOUND_CVARS = {
    Sound_EnableSoundWhenGameIsInBG = 1,
}

-- Hold the lease while `shouldHold` is true, release it otherwise. A lease
-- that's already held isn't taken again, so your own changes made while it's
-- held (say, a volume slider) aren't overwritten.
local function HoldLeaseWhile(shouldHold, leaseName, valuesByCVarName)
    local isHeld = ns.CVarLease.IsHeld(leaseName)
    if shouldHold and not isHeld then
        ns.CVarLease.Acquire(leaseName, valuesByCVarName)
    elseif not shouldHold and isHeld then
        ns.CVarLease.Release(leaseName)
    end
end

local function ShouldPlaySoundInBackground()
    local mode = ns.settings.backgroundSoundMode
    if mode == ns.BACKGROUND_SOUND_ALWAYS then
        return true
    end
    return mode == ns.BACKGROUND_SOUND_WITH_POLE and ns.IsFishingMode()
end

local isInFight = false

local function UpdateBiteSound()
    -- master stays full, so this is the level you hear: 1 to 100 percent
    BITE_SOUND_CVARS.Sound_SFXVolume = math.max(0.01, math.min(1, ns.settings.fishingVolume))
    HoldLeaseWhile(ns.settings.louderBite and ns.Casting.IsLineOut() and not isInFight and not Sounds.IsOff(),
        "bite", BITE_SOUND_CVARS)
end

function Sounds.Update()
    local shouldEnhance = ns.settings.enhanceSounds and ns.IsFishingMode() and not Sounds.IsOff()
    -- The bite lease lies on top: it goes before the pole lease changes, or
    -- one would hand back the other's values.
    if (shouldEnhance and true or false) ~= ns.CVarLease.IsHeld("sounds") then
        ns.CVarLease.Release("bite")
    end
    HoldLeaseWhile(shouldEnhance, "sounds", FISHING_SOUND_CVARS)
    UpdateBiteSound()
    HoldLeaseWhile(ShouldPlaySoundInBackground(), "background", BACKGROUND_SOUND_CVARS)
end

ns.On("PLAYER_LOGIN", Sounds.Update)
ns.On("PLAYER_EQUIPMENT_CHANGED", Sounds.Update)
ns.On("FISHINGLOVE_MODE_CHANGED", Sounds.Update)
ns.On("FISHINGLOVE_SETTINGS_CHANGED", function(settingKey)
    if settingKey == "fishingVolume" then
        ns.CVarLease.Release("bite") -- taken again at the new level
        Sounds.Update()
    elseif settingKey == "enhanceSounds" or settingKey == "louderBite" or settingKey == "backgroundSoundMode" then
        Sounds.Update()
    end
end)

-- everything, not just the bite lease: sound may have come back on since
ns.On("FISHINGLOVE_CAST_START", Sounds.Update)
ns.On("FISHINGLOVE_CAST_STOP", UpdateBiteSound)
ns.On("PLAYER_REGEN_DISABLED", function()
    isInFight = true
    UpdateBiteSound()
end)
ns.On("PLAYER_REGEN_ENABLED", function()
    isInFight = false
    UpdateBiteSound()
end)
