--[[
Casting and hooking.

Addons can't cast Fishing or click the bobber on their own. The game only
allows those actions in direct response to a real mouse click or key press,
and Blizzard's rules forbid working around that. So every cast and every
hook in Fishing <3 is still your own click; Fishing <3 only changes what one click
does:

* Right-click to cast. While the window is open (Fishing mode), with a pole equipped, Fishing <3
  points the right mouse button at a hidden secure button that casts
  Fishing, so that same click casts. Right-click goes back to normal right
  after.

* Right-click to hook. While the line is out, the right mouse button runs
  the game's Interact Key action (INTERACTTARGET; on Classic Era, TBC and MoP
  INTERACTMOUSEOVER, see BindHook) when WoW selects a fishing bobber. The regular world click stays available when WoW selects another
  target or has none. Holding the right button to turn
  the camera also hooks, because the press itself is the hook. Turn the
  camera with the left button while the line is out.

* Classic, far cast: the client does not name the bobber out there. The same
  press then casts again (option "Recast when the bobber is out of reach"),
  until a cast lands near enough. A click on the bobber itself still reels in.

How the game handles these changes: SetOverrideBinding() temporarily gives a
key or mouse button a different action, on behalf of an "owner" frame, and
ClearOverrideBindings(owner) removes that owner's overrides. Bindings can't
change during combat, so every override is removed in PLAYER_REGEN_DISABLED,
the last moment before combat locks them.
]]

local _, ns = ...

local Casting = {}
ns.Casting = Casting

local CAST_BUTTON_NAME = "FishingLoveCastButton"

-- A bouncing click must not cast twice.
local CAST_DEBOUNCE_SECONDS = 0.5
-- After a cast override, wait this long past the mouse release
-- before removing it, so the release itself still reaches the override.
local OVERRIDE_CLEAR_DELAY_SECONDS = 0.1
-- After the line comes in, a key release within this window belongs to the
-- hook press, not to a new cast.
local HOOK_RELEASE_WINDOW_SECONDS = 1

-- Soft-targeting settings added while the line is out. The game still applies
-- the object's own interaction range.
local REACH_CVARS = {
    SoftTargetInteractRange = 60,
    -- Keep looking at the water even if the player selected the dock NPC.
    SoftTargetWithLocked = 2,
    SoftTargetMatchLocked = 0,
}

-- Held as long as a pole is in hand, not only while the line is out.
-- SoftTargetInteract = 3 turns soft targeting on for every input type, so the
-- game names the bobbers already in the water before your cast: those are
-- never yours. Arc 2 widens the search area. Without the object icon the game
-- gives the bobber no nameplate for the fishing icon to stand on. A CVar belongs to this table or to REACH_CVARS, never both:
-- two leases on one CVar would hand back each other's values.
local POLE_CVARS = {
    SoftTargetInteract = 3,
    SoftTargetInteractArc = 2,
    -- Your own bobber is told apart by its name, so the game has to show it
    -- without any nameplate addon.
    SoftTargetNameplateInteract = 1,
    SoftTargetIconGameObject = 1,
    -- Off (or low priority icons off) on a new install there may be no icon
    -- and no plate: never rely on another addon having switched them on.
    SoftTargetIconInteract = 1,
    SoftTargetLowPriorityIcons = 1,
}

-- Classic Era, TBC and MoP: a narrower arc, so an NPC beside you does not take
-- the one soft target from the bobber in front of you.
local CLASSIC_POLE_CVARS = {}
for name, value in pairs(POLE_CVARS) do CLASSIC_POLE_CVARS[name] = value end
CLASSIC_POLE_CVARS.SoftTargetInteractArc = 1
-- No cast on Classic ever had a plate on the bobber. How far the game draws
-- plates for game objects may be why; unproven, the cast log tells.
CLASSIC_POLE_CVARS.nameplateGameObjectMaxDistance = 60
CLASSIC_POLE_CVARS.nameplateShowOffscreen = 1

local function PoleSettings()
    return ns.IsClassicClient() and CLASSIC_POLE_CVARS or POLE_CVARS
end

-- Override owners. Separate owners let Fishing <3 remove the one-click
-- cast override without touching the while-fishing hook, and the
-- other way around.
local castOverrideOwner = CreateFrame("Frame")
local hookOverrideOwner = CreateFrame("Frame")

local isLineOut = false
local lastClickCastTime = 0
-- When a right press began that may open the closed window.
local openPressTime
-- Longer than this and the right button was turning the camera.
local OPEN_CLICK_SECONDS = 0.25
local lineCameInTime = 0
local hasCastOverride = false
-- The line went out while the right button was still held from the cast;
-- the hook is set up once the button comes up.
local isHookWaitingForRelease = false
local SetUpHookOverrides
-- The last press that went through the Interact binding in this cast.
local tried
-- Classic: no new cast this soon after the line went out. The client named the
-- bobbers it names 0.0 to 0.1 s after the cast (iconLog, 23.12.): five times
-- that, and the length of a bouncing click.
local RECAST_AFTER_SECONDS = 0.5
-- The same log, counted from the same channel start as this timer: no first
-- name later than 0.2 s (rounded) on Classic.
local FAR_NOTICE_SECONDS = 0.4
-- A name seen this recently has only blinked: no new cast over a bite.
local NAME_BLINK_SECONDS = 0.5
local lineOutTime = 0
local namedTime -- when the client last named your bobber in this cast
local recastSent = false -- this cast's line was replaced by a press
-- A press that reels ends the channel well within this.
local REEL_ANSWER_SECONDS = 0.5
-- Bobbers already in the water when your cast was sent are never yours.
local seenBobbers, oldBobbers = {}, {}
local seenGUID
-- The cast button saw the down half of the current key press.
local castButtonSawPressDown = false
-- Writes a right press into the icon log (set up with the log, below).
local NotePress

-------------------------------------------------------------------------------
-- The secure cast button
-------------------------------------------------------------------------------

-- A SecureActionButtonTemplate button is the only kind of button allowed to
-- cast a spell. Its attributes say what it does ("type" = "spell", "spell" =
-- the spell name). It has no size, so it's never seen or clicked directly;
-- the right-click override clicks it.
local castButton = CreateFrame("Button", CAST_BUTTON_NAME, UIParent, "SecureActionButtonTemplate")
-- Register both halves of a press. The template acts on the down half or the
-- up half depending on the game's "ActionButtonUseKeyDown" option.
castButton:RegisterForClicks("AnyUp", "AnyDown")
castButton:SetAttribute("type", "spell")

local function SetCastButtonToCastFishing()
    if InCombatLockdown() then
        return
    end
    castButton:SetAttribute("type", "spell")
    if ns.fishingSpellName then
        castButton:SetAttribute("spell", ns.fishingSpellName)
    end
end

-- Make the current press do nothing, then go back to casting shortly after.
local function SkipThisPress(button)
    button:SetAttribute("type", nil)
    C_Timer.After(0.5, function()
        ns.RunOutOfCombat(SetCastButtonToCastFishing)
    end)
end

-- PreClick runs just before the template acts, once for each half of a
-- press. A key that went down as a hook and comes up after the line came in
-- must not cast again for players who cast on release.
castButton:HookScript("PreClick", function(self, _, isDown)
    if InCombatLockdown() then
        return
    end
    if isDown then
        castButtonSawPressDown = true
    elseif not castButtonSawPressDown and GetTime() - lineCameInTime < HOOK_RELEASE_WINDOW_SECONDS then
        SkipThisPress(self)
    end
end)

castButton:HookScript("PostClick", function(_, _, isDown)
    if not isDown then
        castButtonSawPressDown = false
    end
end)

local function UpdateFishingSpell()
    ns.RefreshFishingSpellName()
    ns.RunOutOfCombat(SetCastButtonToCastFishing)
end

ns.On("PLAYER_LOGIN", UpdateFishingSpell)
ns.On("SPELLS_CHANGED", UpdateFishingSpell)

-------------------------------------------------------------------------------
-- When casting is allowed
-------------------------------------------------------------------------------

-- Right-clicks on units (NPCs, mobs, players) and on the interface keep
-- their normal meaning; only right-clicks on the open world count.
-- A window of the interface under the pointer: the click never reaches the game.
local function IsPointerOverUI()
    local frames = GetMouseFoci and GetMouseFoci()
    local top = frames and frames[1]
    return top ~= nil and top ~= WorldFrame
end

local function IsPointerOverOpenWorld()
    if UnitExists("mouseover") then
        return false
    end
    if GetMouseFoci then
        local framesUnderPointer = GetMouseFoci()
        local topFrame = framesUnderPointer and framesUnderPointer[1]
        return topFrame == nil or topFrame == WorldFrame
    end
    return true
end

local function CanCastFishingNow()
    return ns.fishingSpellName ~= nil
        and ns.IsFishingMode()
        and not InCombatLockdown()
        and GetNumLootItems() == 0
        and not IsMounted()
        and not IsFlying()
        and not IsFalling()
        and not IsSwimming()
        and not (IsSubmerged and IsSubmerged())
        and not (IsPlayerMoving and IsPlayerMoving())
        and not IsStealthed()
        and not UnitIsDeadOrGhost("player")
        and not (UnitHasVehicleUI and UnitHasVehicleUI("player"))
        and HasFullControl()
end

-- What the window says about casting: "one" (right-click casts) or
-- "needs_pole".
function Casting.GetCastState()
    if not ns.IsRetail() and not ns.IsPoleEquipped() then
        return "needs_pole"
    end
    return "one"
end

-- The window was opened or closed: closed, the right button is the camera
-- at once, also with a line already out.
function Casting.OnWindowToggled()
    if ns.IsRetail() then
        ns.Fire("FISHINGLOVE_MODE_CHANGED")
    end
    if not isLineOut or InCombatLockdown() then
        return
    end
    if ns.Window.IsOpen() then
        SetUpHookOverrides()
    else
        ClearOverrideBindings(hookOverrideOwner)
    end
end

function Casting.IsLineOut()
    return isLineOut
end

-- WoW Forever's Fishing Bobber is game object 35591. The sixth GUID field
-- is the object entry; the server and spawn fields are session-specific.
local function ClassifyInteractTarget(guid)
    if ns.IsSecret(guid) then
        return "restricted"
    end
    if type(guid) ~= "string" or guid == "" then
        return "none"
    end
    local entry = guid:match("^GameObject%-0%-[^%-]+%-[^%-]+%-[^%-]+%-(%d+)%-[^%-]+$")
    if entry == "35591" then
        if oldBobbers[guid] then return "old bobber" end
        return "fishing bobber"
    end
    return "other target"
end

local eventTarget
-- Every cast has its own bobber with its own GUID: the one the icon stood over
-- last must not pull it back while the new one is still in the air.
local targetGUID, iconGUID, staleGUID
local function IsNewBobber()
    if eventTarget == "restricted" then return true end
    return eventTarget == "fishing bobber" and targetGUID ~= staleGUID
end
local function GetInteractTarget()
    if eventTarget then return eventTarget end
    -- At login or after a loading screen there may be no event yet.
    local ok, guid = pcall(UnitGUID, "softinteract")
    if not ok then return "unavailable" end
    return ClassifyInteractTarget(guid)
end

function Casting.IsBobberUnit(unit)
    local ok, guid = pcall(UnitGUID, unit)
    if not ok then return false end
    local kind = ClassifyInteractTarget(guid)
    return kind == "fishing bobber" or kind == "old bobber"
end

-- The game named your bobber: only then does a right-click anywhere reel in.
function Casting.IsBobberNamed()
    return GetInteractTarget() == "fishing bobber"
end

-- Classic: may an unnamed bobber be cast again at all? Without the wider reach
-- the client names next to nothing, and without the bobber's name in this
-- language the pointer on it could not be told apart.
function Casting.RecastsWhenUnnamed()
    return ns.IsClassicClient() and ns.settings.recastFar and ns.settings.extendBobberReach
        and ns.Anchor.KnowsBobberName() and true or false
end

-- The one soft target is on something else (an NPC, an object).
function Casting.IsOtherTargetNamed()
    return GetInteractTarget() == "other target"
end

-------------------------------------------------------------------------------
-- Hooking while the line is out
-------------------------------------------------------------------------------

local function RemoveCastOverride()
    if InCombatLockdown() then
        return
    end
    ClearOverrideBindings(castOverrideOwner)
    hasCastOverride = false
end

local function RemoveHookOverrides()
    isHookWaitingForRelease = false
    if not InCombatLockdown() then
        ClearOverrideBindings(hookOverrideOwner)
    end
end

-- Classic Era, TBC and MoP: INTERACTMOUSEOVER takes what is under the pointer
-- first and the soft target only without that, so a click on the bobber itself
-- still lands on it (Bindings_Vanilla/TBC/Mists.xml; Angleur binds the same).
-- A unit under the pointer (an NPC) would be talked to instead: then the Interact
-- Key alone, which takes the named bobber.
local function BindHook()
    SetOverrideBinding(hookOverrideOwner, true, "BUTTON2",
        ns.IsClassicClient() and not UnitExists("mouseover") and "INTERACTMOUSEOVER" or "INTERACTTARGET")
end

-- Point the right mouse button at the Interact Key only for a fishing bobber.
function SetUpHookOverrides()
    isHookWaitingForRelease = false
    if InCombatLockdown() or not isLineOut then
        return
    end
    -- Changing the right button's action while it's held would hand its
    -- release to the new action; wait until it comes up.
    if IsMouseButtonDown("RightButton") then
        isHookWaitingForRelease = true
        ns.Debug("hook waits for the right button to come up")
        return
    end
    RemoveCastOverride()
    ClearOverrideBindings(hookOverrideOwner)
    if ns.Window.IsOpen() then
        local target = GetInteractTarget()
        if target == "fishing bobber" then
            BindHook()
            ns.Debug("hook set: right button reels in")
        else
            ns.Debug("normal right-click: interact target = " .. target)
        end
        ns.Window.Refresh() -- the hint says which click reels in
    end
end

-- This event supplies old and new GUIDs, also for world objects whose unit
-- token doesn't resolve. React before the next press, including target loss.
ns.On("PLAYER_SOFT_INTERACT_CHANGED", function(_, newTarget)
    local previousTarget = eventTarget
    -- a secret GUID (instances) must never index a table: the game errors
    seenGUID = not ns.IsSecret(newTarget) and newTarget or nil
    eventTarget = ClassifyInteractTarget(newTarget)
    targetGUID = eventTarget == "fishing bobber" and newTarget or nil
    if targetGUID then
        seenBobbers[targetGUID] = true
        namedTime = GetTime()
    end
    if previousTarget ~= eventTarget and isLineOut and ns.Window.IsOpen() then
        SetUpHookOverrides()
    end
end)

-- Take the pole settings when the pole goes on, hand them back when it comes
-- off. A lease already held is left alone.
local function HoldPoleSettings()
    if InCombatLockdown() then
        return
    end
    if ns.settings.extendBobberReach and ns.IsFishingMode() then
        if not ns.CVarLease.IsHeld("pole") then
            ns.CVarLease.Acquire("pole", PoleSettings())
        end
    else
        ns.CVarLease.Release("pole")
    end
end

ns.On("PLAYER_LOGIN", HoldPoleSettings)
ns.On("PLAYER_EQUIPMENT_CHANGED", HoldPoleSettings)
ns.On("FISHINGLOVE_SETTINGS_CHANGED", HoldPoleSettings)
ns.On("FISHINGLOVE_MODE_CHANGED", HoldPoleSettings)

local function ExtendBobberReach()
    if not ns.settings.extendBobberReach then
        return
    end
    ns.CVarLease.Acquire("pole", PoleSettings())
    ns.CVarLease.Acquire("reach", REACH_CVARS)
end

-- Other addons write these settings too (soft-target and loot-key helpers),
-- whenever they like. They are ours while the line is out; their value is what
-- goes back afterwards only if it was there before the cast.
local MAX_TAKEBACKS = 20 -- per cast, so two addons can never ping-pong forever
local takebacks = 0
local function HoldReach()
    if not isLineOut or InCombatLockdown() or not ns.settings.extendBobberReach or takebacks >= MAX_TAKEBACKS then
        return
    end
    for _, wanted in ipairs({ PoleSettings(), REACH_CVARS }) do
        for name, value in pairs(wanted) do
            local current = C_CVar.GetCVar(name)
            if current ~= nil and tonumber(current) ~= value then
                takebacks = takebacks + 1
                ExtendBobberReach()
                return
            end
        end
    end
end

ns.On("CVAR_UPDATE", function()
    if isLineOut then C_Timer.After(0, HoldReach) end
end)

local function OnLineOut()
    takebacks = 0
    isLineOut = true
    staleGUID = iconGUID
    tried = nil
    lineOutTime, namedTime, recastSent = GetTime(), nil, false
    if seenGUID and oldBobbers[seenGUID] then
        eventTarget, targetGUID = "old bobber", nil
    end
    ExtendBobberReach()
    -- First the listeners: the window may open here, and the hook depends on it.
    ns.Fire("FISHINGLOVE_CAST_START")
    SetUpHookOverrides()
    -- Classic names a near bobber within a tenth of a second. Still unnamed
    -- after that: say so, so nobody waits for a bite that needs aiming.
    if ns.IsClassicClient() then
        local cast = lineOutTime
        C_Timer.After(FAR_NOTICE_SECONDS, function()
            if isLineOut and lineOutTime == cast and not namedTime and not ns.Anchor.PointerOnBobber() then
                ns.Fire("FISHINGLOVE_BOBBER_FAR", Casting.RecastsWhenUnnamed(), Casting.IsOtherTargetNamed())
            end
        end)
    end
end

-- A frame under the pointer takes the mouse from the bobber behind it. So the
-- waiting fishing icon takes none while the line is out; Shift moves it.
local iconDragged
local function UpdateIconMouse()
    local button = ns.biteIcon
    if button and not iconDragged and not ns.IconOverBobber() then
        button:EnableMouse(not isLineOut or IsShiftKeyDown() and true or false)
    end
end
ns.On("MODIFIER_STATE_CHANGED", function()
    if isLineOut then UpdateIconMouse() end
end)

local function OnLineIn()
    isLineOut = false
    tried = nil
    lineCameInTime = GetTime()
    RemoveHookOverrides()
    ns.CVarLease.Release("reach")
    -- The pole may have gone while the line was still out, and HoldReach then
    -- borrowed its settings once more.
    HoldPoleSettings()
    ns.LeaveBobber()
    UpdateIconMouse()
    ns.Fire("FISHINGLOVE_CAST_STOP")
    if ns.IsRetail() then
        ns.Fire("FISHINGLOVE_MODE_CHANGED")
    end
end

ns.On("UNIT_SPELLCAST_SENT", function(_, _, _, spellID)
    if ns.IsFishingSpell(spellID) then
        oldBobbers = {}
        for guid in pairs(seenBobbers) do oldBobbers[guid] = true end
    end
end, "player")

ns.On("UNIT_SPELLCAST_CHANNEL_START", function(_, _, spellID)
    if ns.IsFishingSpell(spellID) then
        -- cast over a line that is out: that one ends first, also without its stop
        if isLineOut then OnLineIn() end
        OnLineOut()
    end
end, "player")

ns.On("UNIT_SPELLCAST_CHANNEL_STOP", function()
    if isLineOut then
        OnLineIn()
    end
end, "player")

-- A loading screen can end the channel without a stop event.
ns.On("PLAYER_LEAVING_WORLD", function()
    eventTarget = nil
    if isLineOut then
        OnLineIn()
    end
end)

-------------------------------------------------------------------------------
-- Right-click casting
-------------------------------------------------------------------------------

-- Point the right button at the cast button for the click that's coming down.
local function CastWithThisClick()
    local now = GetTime()
    if now - lastClickCastTime >= CAST_DEBOUNCE_SECONDS and CanCastFishingNow() then
        SetOverrideBindingClick(castOverrideOwner, true, "BUTTON2", CAST_BUTTON_NAME)
        hasCastOverride = true
        lastClickCastTime = now
        return true
    end
end

-- Classic: the press that would reel in, with no bobber named. On the bobber
-- itself it stays the game's own click.
local function CanRecastWithThisPress()
    local now = GetTime()
    return Casting.RecastsWhenUnnamed()
        -- The icon says a fish is on: a new cast would throw it away.
        and not ns.Bite.IsLit()
        and now - lineOutTime >= RECAST_AFTER_SECONDS
        and (not namedTime or now - namedTime >= NAME_BLINK_SECONDS)
        and not IsMouseButtonDown("LeftButton")
        -- Pointing at an enemy or an NPC is meant for them.
        and not UnitExists("mouseover")
        and not ns.Anchor.PointerOnBobber()
end

-- GLOBAL_MOUSE_DOWN arrives before the game acts on the click, so an
-- override set here already applies to this same click.
ns.On("GLOBAL_MOUSE_DOWN", function(mouseButton)
    if mouseButton ~= "RightButton" then
        return
    end
    HoldReach()
    -- A missed stop event must not leave the button on the Interact Key.
    if isLineOut then
        local channel = UnitChannelInfo("player")
        if not ns.IsSecret(channel) and not channel then OnLineIn() end
    end
    -- A target can change between the event and the actual press. If the
    -- current unit token identifies another target, never forward this press
    -- through the stale bobber Interact binding. A nil token is inconclusive:
    -- some clients only expose a bobber through the target-change event.
    -- Classic Era, TBC and MoP bind only while the client names your bobber at
    -- this very press: anything else could be an NPC.
    local named = not ns.IsClassicClient()
    if isLineOut and not InCombatLockdown() then
        -- The cast press may still own the button: with the line out it would
        -- cast again instead of reeling in.
        if hasCastOverride then RemoveCastOverride() end
        local ok, guid = pcall(UnitGUID, "softinteract")
        if ok and not ns.IsSecret(guid) and type(guid) == "string" and guid ~= "" then
            local current = ClassifyInteractTarget(guid)
            named = named or current == "fishing bobber"
            if current ~= "fishing bobber" then
                eventTarget = current
                ClearOverrideBindings(hookOverrideOwner)
                ns.Window.Refresh()
            elseif eventTarget ~= current then
                -- The event was missed: the game names a bobber right now.
                eventTarget, targetGUID, seenGUID = current, guid, guid
                seenBobbers[guid] = true
            end
        end
    end
    -- The game does not say whose bobber it is, so a bound press that did not
    -- end the cast is not repeated: the next one is a plain click and lands on
    -- the bobber under the pointer. The one after that is bound again.
    if isLineOut and not InCombatLockdown() and ns.Window.IsOpen() and not IsPointerOverUI() then
        local sameTry = tried and tried.guid == targetGUID
        if not named then
            ClearOverrideBindings(hookOverrideOwner)
            if CanRecastWithThisPress() and CastWithThisClick() then
                recastSent = true
            elseif ns.Bite.IsLit() and Casting.RecastsWhenUnnamed() and not ns.Anchor.PointerOnBobber() then
                ns.Fire("FISHINGLOVE_BITE_UNTRACKED")
            end
        elseif sameTry and GetTime() - tried.time >= REEL_ANSWER_SECONDS then
            tried = nil
            ClearOverrideBindings(hookOverrideOwner)
        elseif not sameTry and eventTarget == "fishing bobber" then
            BindHook()
            tried = { guid = targetGUID, time = GetTime() }
        elseif sameTry and ns.IsClassicClient() then
            BindHook() -- a bouncing press: the pointer may be on a unit now
        end
    end
    if isLineOut then NotePress() end
    if ns.debugEnabled then
        -- What this press will do and what sits under the pointer (/fishing debug).
        local frames = GetMouseFoci and GetMouseFoci() or {}
        local top = frames[1]
        ns.Debug(string.format("right down: lineOut=%s action=%s hookWaiting=%s interact=%s under=%s",
            tostring(isLineOut), tostring(GetBindingAction("BUTTON2", true)), tostring(isHookWaitingForRelease),
            GetInteractTarget(),
            tostring(top and (top.GetName and top:GetName() or "unnamed") or "world")))
    end
    if InCombatLockdown() or IsMouseButtonDown("LeftButton") or not IsPointerOverOpenWorld() then
        return
    end
    -- One-click casting. It goes by the line alone: with the line out the
    -- right button hooks, whether or not anything has bitten.
    -- Closed window with a pole on: a short click opens it on release, a held
    -- button is only the camera. Nothing casts until the window is open.
    openPressTime = nil
    if not ns.Window.IsOpen() and ns.IsPoleEquipped() then
        openPressTime = GetTime()
    end
    -- Fishing mode is the open window: closed, the button is all camera.
    -- The channel is asked too: the start event can be missed.
    if not isLineOut and not ns.IsChannelingFishing() and ns.IsFishingMode() and ns.Window.IsOpen() then
        CastWithThisClick()
    end
end)

ns.On("GLOBAL_MOUSE_UP", function(mouseButton)
    if mouseButton ~= "RightButton" then
        return
    end
    if openPressTime and GetTime() - openPressTime <= OPEN_CLICK_SECONDS then
        ns.Window.Open()
    end
    openPressTime = nil
    if hasCastOverride then
        C_Timer.After(OVERRIDE_CLEAR_DELAY_SECONDS, function()
            if not IsMouseButtonDown("RightButton") then
                RemoveCastOverride()
            end
        end)
    end
    if isHookWaitingForRelease and not hasCastOverride then
        -- A target changed during a reel press. Its release completes the
        -- press; the next one must already use the new target.
        SetUpHookOverrides()
    end
    if isHookWaitingForRelease then
        C_Timer.After(OVERRIDE_CLEAR_DELAY_SECONDS, SetUpHookOverrides)
    end
end)

-------------------------------------------------------------------------------
-- Combat
-------------------------------------------------------------------------------

ns.On("PLAYER_REGEN_DISABLED", function()
    -- Last moment before combat lockdown: every button back to normal.
    ClearOverrideBindings(castOverrideOwner)
    ClearOverrideBindings(hookOverrideOwner)
    hasCastOverride = false
    isHookWaitingForRelease = false
    ns.CVarLease.Release("reach")
    ns.CVarLease.Release("pole")
end)

ns.On("PLAYER_REGEN_ENABLED", function()
    SetCastButtonToCastFishing()
    HoldPoleSettings()
    -- If the line is still out after the fight, hooking works again.
    if ns.IsChannelingFishing() then
        isLineOut = true
        ExtendBobberReach()
        SetUpHookOverrides()
    elseif isLineOut then
        OnLineIn()
    end
end)

-- A changed hook option applies to a line that's already out.
ns.On("FISHINGLOVE_SETTINGS_CHANGED", function()
    if isLineOut then
        ns.RunOutOfCombat(SetUpHookOverrides)
    end
end)

-------------------------------------------------------------------------------
-- Fishing <3: no gear over the bobber
-------------------------------------------------------------------------------

-- With object icons switched on, the game draws a gear on the bobber's
-- soft-target nameplate. Other addons need those nameplates, so only the gear
-- is made invisible. The game reuses its nameplates and draws a new one after
-- every script has run, so a gear handed back between casts showed for one
-- frame on the next cast. It stays hidden for as long as a pole is in hand.
local coveredIcons = {}
local anchoredTo -- the bobber's nameplate while the fishing icon stands over it
local pointed -- {x, y}: where the pointer found the bobber (Anchor.lua)

-- Over the nameplate the game forbids measuring the icon (GetCenter errors),
-- so nothing may ask where it is while this is true.
local settled -- the line is in: the window waits over the water for the catch

function ns.IconOverBobber()
    return anchoredTo ~= nil or pointed ~= nil or settled == true
end

local function PlaceOverWater(button)
    button:ClearAllPoints()
    button:SetPoint("CENTER", UIParent, "BOTTOM", 0, UIParent:GetHeight() * 0.62 / 0.8)
end

-- The game hands the bobber's nameplate to the next thing in reach (an NPC),
-- so the window leaves it as the line comes in, for a fixed spot over the water.
-- ns.HookSpot names the same spot, without measuring.
function ns.LeaveBobber()
    local button = ns.biteIcon
    if button and anchoredTo then
        anchoredTo, settled = nil, true
        PlaceOverWater(button)
    end
end

-- Where the catch hops from: the hook's place over the water, the one it keeps
-- once the line is in (ns.LeaveBobber); the nameplate itself may not be
-- measured. A hook that never stood over a bobber this cast waited at its home
-- spot (a quarter down, or where you dragged it): from there. Both are still known
-- after the hook has been hidden.
local stoodOverBobber
local hookPlate -- the plate the hook hung on, while it is still the bobber's

function ns.HookSpot()
    if pointed then
        return pointed[1], pointed[2]
    end
    if stoodOverBobber then
        return UIParent:GetWidth() / 2, UIParent:GetHeight() * 0.62
    end
    local button = ns.biteIcon
    if button and not ns.IconOverBobber() then
        local ok, x, y = pcall(button.GetCenter, button)
        if ok and x then
            local scale = button:GetEffectiveScale() / UIParent:GetEffectiveScale()
            return x * scale, y * scale
        end
    end
end

-- The game reuses its plates: handed to the next unit, it is no longer the spot.
local function ForgetHookPlate()
    if hookPlate then
        hookPlate = nil
        ns.Fire("FISHINGLOVE_PLATE_TAKEN")
    end
end

-- A new cast's bobber gets a plate: a catch still showing must not ride along.
ns.On("FISHINGLOVE_CAST_START", function()
    stoodOverBobber = false
    ForgetHookPlate()
end)

ns.On("NAME_PLATE_UNIT_ADDED", function(unit)
    if hookPlate and not Casting.IsLineOut() and C_NamePlate.GetNamePlateForUnit(unit) == hookPlate then
        ForgetHookPlate()
    end
end)

-- It stays over the bobber after the line came in, to show the catch there,
-- and goes home when the fishing icon is shown anew or put away.
function ns.IconHome()
    local button = ns.biteIcon
    anchoredTo, pointed, settled = nil, nil, false
    if button then
        ns.PlaceIconHome(button)
        UpdateIconMouse()
    end
end

local function UncoverGear()
    ns.IconHome()
    for icon in pairs(coveredIcons) do
        icon:SetAlpha(1)
        coveredIcons[icon] = nil
    end
end

-------------------------------------------------------------------------------
-- Why the icon stood over the bobber, or did not: one line per cast
-------------------------------------------------------------------------------

-- The game has a single soft target and does not say whose bobber it is. When
-- you fish side by side it can stay on your partner's, and then there is
-- nothing to stand over. FishingLoveDB.iconLog (the last 60, on Classic 200) says
-- what it named.
local KEEP_ICON_LINES, KEEP_CLASSIC_LINES = 60, 200
local KEEP_NAMES = 10
local record

-- A note for the icon log line of the cast that is out.
function ns.NoteCast(key, value)
    if record then record[key] = value end
end

-- What the game names this moment, if it can be read: the kind and the GUID.
local function CurrentTarget()
    local ok, guid = pcall(UnitGUID, "softinteract")
    if not ok or ns.IsSecret(guid) or type(guid) ~= "string" or guid == "" then
        return nil
    end
    return ClassifyInteractTarget(guid), guid
end

local function Note(kind, guid)
    if not record then return end
    if kind == "fishing bobber" and guid == staleGUID then kind = "last cast's bobber" end
    local name = guid and (kind .. " " .. guid:sub(-10)) or kind
    if name == record.last then return end
    record.last = name
    record.kinds[kind] = true
    if #record.names < KEEP_NAMES then
        record.names[#record.names + 1] = string.format("%.1f %s", GetTime() - record.start, name)
    end
end

-- MoP Classic, Classic Era and TBC only, for what the game alone can tell: which of the settings the
-- client has and took, and what each right press with the line out went to.
local KEEP_PRESSES = 6
local LOGGED_CVARS = { "SoftTargetInteract", "SoftTargetInteractRange", "SoftTargetInteractRangeIsHard",
    "SoftTargetInteractArc", "SoftTargetNameplateInteract", "SoftTargetIconGameObject" }

local function ReadSettings()
    local values = {}
    for index, name in ipairs(LOGGED_CVARS) do
        values[index] = name:gsub("^SoftTarget", "") .. "=" .. tostring(C_CVar.GetCVar(name))
    end
    return table.concat(values, " ")
end

-- On every client: the two nameplate settings of this cast. What was there
-- before Cozy borrowed it, the game's default, whether it is locked, and what
-- stands now.
local function ReadNameplateSettings()
    local held = ns.db and ns.db.cvarBackup.pole or {}
    local said = {}
    for index, name in ipairs({ "nameplateGameObjectMaxDistance", "nameplateShowOffscreen" }) do
        local now = C_CVar.GetCVar(name)
        local label = name:gsub("^nameplate", "")
        if now == nil then
            said[index] = label .. " missing"
        else
            local ok, _, standard, _, _, locked = pcall(C_CVar.GetCVarInfo, name)
            if not ok then standard, locked = nil, nil end
            said[index] = string.format("%s was=%s default=%s locked=%s now=%s", label, tostring(held[name] or now),
                tostring(standard), tostring(locked), now)
        end
    end
    return table.concat(said, ", ")
end

-- Classic: what the pointer's tooltip says, when it is over no unit (the bobber
-- is a game object). "" for nothing.
local function PointerTip()
    local ok, text = pcall(function()
        if UnitExists("mouseover") or not GameTooltip:IsShown() then return "" end
        return GameTooltipTextLeft1:GetText()
    end)
    return ok and type(text) == "string" and (not issecretvalue or not issecretvalue(text)) and text or ""
end
ns.PointerTip = PointerTip

function NotePress()
    if not (record and record.presses and #record.presses < KEEP_PRESSES) then return end
    local action = GetBindingAction("BUTTON2", true)
    local did = "game click"
    if action == "INTERACTTARGET" or action == "INTERACTMOUSEOVER" then
        did = action
    elseif action:find(CAST_BUTTON_NAME, 1, true) then
        did = "recast"
    end
    record.presses[#record.presses + 1] = string.format("%.1f %s (%s) [%s]", GetTime() - record.start, did,
        CurrentTarget() or "none",
        PointerTip())
end

-- The event can be missed: each frame, a bobber the game names right now
-- counts too while the last event named none. A missing name proves nothing.
local function ReadBobber()
    local kind, guid = CurrentTarget()
    if record and record.presses and not record.tip then
        local tip = PointerTip()
        if tip ~= "" then record.tip = string.format("%.1f %s", GetTime() - record.start, tip) end
    end
    if kind == "fishing bobber" and guid ~= staleGUID then namedTime = GetTime() end
    if kind == "fishing bobber" and eventTarget ~= "fishing bobber" then
        eventTarget, targetGUID, seenGUID = kind, guid, guid
        seenBobbers[guid] = true
        SetUpHookOverrides() -- the event would have done it
    end
    if kind then
        Note(kind, guid)
    else
        Note(eventTarget or "none", targetGUID)
    end
    return kind
end

-- With the line out the icon stays where it is: an empty target (it blinks)
-- and your partner's bobber change nothing. It leaves only when the very plate
-- it stands on now belongs to something that is no bobber, for the spot over
-- the water where the catch is shown.
local function LeaveTakenPlate(plate, kind)
    if anchoredTo and plate == anchoredTo and (kind or eventTarget) == "other target" then
        ns.LeaveBobber()
        ForgetHookPlate()
        if record then record.lost = record.lost + 1 end
    end
end

ns.On("FISHINGLOVE_CAST_START", function()
    record = { start = GetTime(), names = {}, kinds = {}, lost = 0, nameplates = ReadNameplateSettings() }
    if ns.IsClassicClient() then
        record.settings, record.presses, record.plates = ReadSettings(), {}, 0
    end
end)

-- Every find of the bobber under the pointer, in screen
-- pixels: from these the sideways spread of casts can be read.
ns.On("FISHINGLOVE_ANCHOR", function()
    if not record then return end
    local x, y = GetCursorPosition()
    local width, height = GetPhysicalScreenSize()
    local scale = UIParent:GetEffectiveScale()
    record.hits = record.hits or {}
    record.screen = string.format("%.0fx%.0f", width, height)
    record.hits[#record.hits + 1] = string.format("%.0f,%.0f", x, y)
end)

ns.On("NAME_PLATE_UNIT_ADDED", function()
    if record and record.plates then record.plates = record.plates + 1 end
end)

ns.On("FISHINGLOVE_CAST_STOP", function()
    if not (record and ns.db) then return end
    local line = { at = date and date("%d.%m %H:%M:%S") or nil, placed = record.after ~= nil, after = record.after,
        blocked = record.after == nil and record.blocked or nil, lost = record.lost, seen = table.concat(record.names, ", "), cvars = record.settings,
        presses = record.presses and table.concat(record.presses, ", ") or nil,
        client = select(4, GetBuildInfo()), lasted = math.floor((GetTime() - record.start) * 10) / 10,
        tip = record.tip, plates = record.plates, nameplates = record.nameplates, pointed = record.pointed, tone = record.tone }
    if record.presses then line.recast = recastSent end
    line.hits = record.hits and table.concat(record.hits, " ") .. " of " .. record.screen or nil
    if not line.placed then
        local kinds = record.kinds
        if kinds["fishing bobber"] then
            line.why = record.plate and "plate not usable" or "no nameplate"
        elseif kinds["old bobber"] or kinds["last cast's bobber"] then
            line.why = "only bobbers from before this cast"
        elseif kinds["restricted"] then
            line.why = "the game keeps the target secret"
        elseif kinds["other target"] then
            line.why = "only other targets"
        else
            line.why = "no soft target"
        end
    end
    line.probe, line.bobber = ns.Probe.Finish() -- Classic only (Probe.lua)
    -- Forever with "Zoom out": how far the camera really got (Classic's probe
    -- has it already).
    if ns.settings.zoomOut and not ns.IsClassicClient() then
        local limit = C_CVar.GetCVar("cameraDistanceMaxZoomFactor")
        local ok, yards = pcall(GetCameraZoom)
        if not ns.IsSecret(limit) then line.maxzoom = limit end
        if ok and not ns.IsSecret(yards) then line.zoom = yards end
    end
    local log = ns.db.iconLog or {}
    ns.db.iconLog = log
    log[#log + 1] = line
    while #log > (ns.IsClassicClient() and KEEP_CLASSIC_LINES or KEEP_ICON_LINES) do
        table.remove(log, 1)
    end
    record = nil
end)

-- The fishing icon stands over your own bobber while the line is out: there it
-- tells you which one is yours.
-- Bottom of the icon against the middle of the plate: a little below it, so the
-- picture stands clear of the text over the bobber.
local ABOVE_BOBBER = -48
-- Retail's plate sits lower on its bobber, where that hid it (seen on bazz):
-- one icon height more there.
local RETAIL_LIFT = 46
local function AboveBobber()
    return ABOVE_BOBBER + (ns.IsRetail() and RETAIL_LIFT or 0)
end

-- Put `region` at the hook's place on the bobber's plate, `dx`, `dy` from its
-- middle. The plate is only anchored to, never measured. False: no plate.
-- The hook's middle seen from the plate's: the icon's offset, half its 40 units
-- up, at its scale of 0.8.
function ns.PinToHook(region, point, dx, dy)
    local middle = (AboveBobber() + 20) * 0.8
    return hookPlate ~= nil and (pcall(region.SetPoint, region, point, hookPlate, "CENTER", dx, middle + dy))
end
local function PlaceIcon(plate, isObject)
    local button = ns.biteIcon
    if not (isLineOut and IsNewBobber()) then
        return
    end
    -- What stops the placing goes into the icon log.
    local blocked
    if not (button and button:IsShown()) then
        blocked = "icon hidden"
    elseif not isObject then
        blocked = "UnitIsGameObject false"
    end
    if blocked then
        if record then record.blocked = blocked end
        return
    end
    iconGUID = targetGUID
    button:SetAlpha(1)
    if anchoredTo ~= plate then
        anchoredTo, pointed = plate, nil
        button:StopMovingOrSizing()
        button:ClearAllPoints()
        if pcall(button.SetPoint, button, "BOTTOM", plate, "CENTER", 0, AboveBobber()) then
            button:EnableMouse(false) -- a right-click there has to reach the game
            stoodOverBobber, hookPlate = true, plate
            if record then record.after = record.after or math.floor((GetTime() - record.start) * 10) / 10 end
        else
            if record then record.blocked = "SetPoint refused" end
            ns.IconHome()
        end
    end
end

-- Classic: no plate, but the pointer is on the bobber: the hook stands just
-- above it, and takes no mouse there.
local ABOVE_POINTER = 10
ns.On("FISHINGLOVE_ANCHOR", function(x, y)
    if record then record.pointed = record.pointed or math.floor((GetTime() - record.start) * 10) / 10 end
    local button = ns.biteIcon
    if not (button and button:IsShown()) or anchoredTo then
        return
    end
    pointed = { x, y }
    local scale = button:GetScale()
    button:StopMovingOrSizing()
    button:ClearAllPoints()
    button:SetPoint("BOTTOM", UIParent, "BOTTOMLEFT", x / scale, (y + ABOVE_POINTER) / scale)
    button:SetAlpha(1)
    button:EnableMouse(false)
end)
-- No handler for a lost anchor: the hook stays where the bobber was last found
-- until the line is in, it must not jump home under your hand.

local function CoverGear(everyFrame)
    local plate = C_NamePlate and C_NamePlate.GetNamePlateForUnit("softinteract")
    if Casting.IsLineOut() then
        -- at the moment of an event the event itself is the newest word
        LeaveTakenPlate(plate, everyFrame and ReadBobber() or nil)
        if not everyFrame then Note(eventTarget or "none", targetGUID) end
        -- only the bobber's own plate counts: an NPC beside you has one too
        if record and plate then
            local kind, guid = CurrentTarget()
            if kind == "fishing bobber" and guid ~= staleGUID then record.plate = true end
        end
    end
    local frame = plate and plate.UnitFrame and plate.UnitFrame.SoftTargetFrame
    local icon = frame and frame.Icon
    if not icon then
        if Casting.IsLineOut() and plate then
            PlaceIcon(plate, not UnitIsGameObject or UnitIsGameObject("softinteract"))
        end
        return
    end
    -- An NPC next to you can be the soft target too.
    local isObject = not UnitIsGameObject or UnitIsGameObject("softinteract")
    coveredIcons[icon] = isObject or nil
    icon:SetAlpha(isObject and 0 or 1)
    PlaceIcon(plate, isObject)
end

local gearWatch = CreateFrame("Frame")
gearWatch:Hide()
gearWatch:SetScript("OnUpdate", function() CoverGear(true) end)
ns.gearWatch = gearWatch

local function UpdateGearWatch()
    local fishing = ns.IsFishingMode()
    gearWatch:SetShown(fishing)
    if not fishing then
        UncoverGear()
    end
end

ns.On("PLAYER_LOGIN", UpdateGearWatch)
ns.On("PLAYER_EQUIPMENT_CHANGED", UpdateGearWatch)
ns.On("FISHINGLOVE_CAST_START", UpdateGearWatch)
ns.On("FISHINGLOVE_MODE_CHANGED", UpdateGearWatch)

local function CoverGearNow()
    if gearWatch:IsShown() then
        CoverGear()
    end
end

ns.On("NAME_PLATE_UNIT_ADDED", CoverGearNow)
ns.On("PLAYER_SOFT_INTERACT_CHANGED", CoverGearNow)

-------------------------------------------------------------------------------
-- Fishing <3: your bobber glows
-------------------------------------------------------------------------------

-- A soft pulsing light in the middle of your bobber's nameplate, where the
-- bobber is; the fishing icon stands above it. Only the plate is anchored to,
-- never measured, and without a plate nothing happens. The game does not say
-- whose bobber it names: bobbers from before your cast never glow, and the
-- first new one keeps the glow for this cast.
do
    -- The game's own round glow; the star where a client lacks it.
    local TEXTURE = "Interface\\GLUES\\Models\\UI_Draenei\\GenericGlow64"
    local FALLBACK = "Interface\\Cooldown\\star4"
    -- A warm red light on the float and a faint wider one around it, both flat
    -- as they lie on water: width, height, strength.
    local PULSE_SECONDS = 1.8
    local CORE_W, CORE_H, CORE_ALPHA = 100, 70, 0.6
    local HALO_W, HALO_H, HALO_ALPHA = 172, 128, 0.35
    -- The bobber sits below its plate, under our icon (Sparkles, a highlight
    -- addon for Forever, puts its effect the same distance down).
    local DOWN_TO_BOBBER = -46

    local watch = CreateFrame("Frame")
    local glow, glowPlate, glowGUID, pulsed

    local function Hide()
        glowPlate = nil
        if glow then glow:Hide() end
    end

    local function PlateShown(plate)
        local ok, shown = pcall(plate.IsShown, plate)
        return not ok or shown ~= false
    end

    local function Create()
        glow = CreateFrame("Frame", nil, UIParent) -- takes no mouse: the click is the bobber's
        glow:SetFrameStrata("BACKGROUND")
        glow:SetSize(CORE_W, CORE_H)
        local function Light(width, height, alpha)
            local texture = glow:CreateTexture(nil, "ARTWORK")
            if texture:SetTexture(TEXTURE) == false then texture:SetTexture(FALLBACK) end
            texture:SetBlendMode("ADD")
            texture:SetVertexColor(1, 0.44, 0.34)
            texture:SetSize(width, height)
            texture:SetPoint("CENTER", glow, "CENTER", 0, 0)
            texture:SetAlpha(alpha)
            return texture
        end
        glow.halo = Light(HALO_W, HALO_H, HALO_ALPHA)
        glow.texture = Light(CORE_W, CORE_H, CORE_ALPHA)
        glow:Hide()
        ns.bobberGlow = glow
    end

    local function Show(plate)
        if not glow then Create() end
        if glowPlate ~= plate then
            glow:ClearAllPoints()
            if not pcall(glow.SetPoint, glow, "CENTER", plate, "CENTER", 0, DOWN_TO_BOBBER) then
                Hide()
                return
            end
            glowPlate = plate
        end
        if not glow:IsShown() then
            pulsed = 0
            glow.texture:SetAlpha(CORE_ALPHA)
            glow:Show()
        end
    end

    local function Update()
        if not (Casting.IsLineOut() and ns.settings.bobberGlow and C_NamePlate) then
            Hide()
            return
        end
        local plate = C_NamePlate.GetNamePlateForUnit("softinteract")
        local kind, guid = CurrentTarget()
        if plate and kind == "fishing bobber" and guid ~= staleGUID and (glowGUID == nil or guid == glowGUID)
            and (not UnitIsGameObject or UnitIsGameObject("softinteract")) then
            glowGUID = guid
            seenBobbers[guid] = true -- old news for the next cast
            Show(plate)
        elseif glowPlate and ((guid and guid ~= glowGUID and plate == glowPlate) or not PlateShown(glowPlate)) then
            Hide()
        end
    end

    watch:SetScript("OnUpdate", function(_, elapsed)
        if not Casting.IsLineOut() then return end
        Update()
        if glow and glow:IsShown() then
            pulsed = pulsed + elapsed
            glow.texture:SetAlpha(CORE_ALPHA + 0.15 * math.sin(2 * math.pi * pulsed / PULSE_SECONDS))
        end
    end)
    ns.bobberGlowWatch = watch

    ns.On("FISHINGLOVE_CAST_START", function()
        glowGUID = nil
        Hide()
        Update()
    end)
    ns.On("FISHINGLOVE_CAST_STOP", Hide)

    -- Classic: where the pointer found the bobber (Anchor.lua).
    ns.On("FISHINGLOVE_ANCHOR", function(x, y)
        if not (Casting.IsLineOut() and ns.settings.bobberGlow) then return end
        if not glow then Create() end
        glowPlate, pulsed = nil, 0
        glow:ClearAllPoints()
        glow:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
        glow:Show()
    end)
    ns.On("FISHINGLOVE_ANCHOR_LOST", function()
        if not glowPlate then Hide() end
    end)
    ns.On("PLAYER_SOFT_INTERACT_CHANGED", Update)
    ns.On("FISHINGLOVE_SETTINGS_CHANGED", Update)

    -- The game reuses its plates: taken away or handed on, it glows no more.
    ns.On("NAME_PLATE_UNIT_REMOVED", function(unit)
        if glowPlate and C_NamePlate.GetNamePlateForUnit(unit) == glowPlate then Hide() end
    end)
    ns.On("NAME_PLATE_UNIT_ADDED", function(unit)
        if glowPlate and C_NamePlate.GetNamePlateForUnit(unit) == glowPlate then
            local ok, guid = pcall(UnitGUID, unit)
            if not ok or ns.IsSecret(guid) or guid ~= glowGUID then Hide() end
        end
        Update()
    end)
end

-------------------------------------------------------------------------------
-- Fishing <3: the icon that lights up on a bite
-------------------------------------------------------------------------------

-- Shown while the line is out: drag it where you like, click it for the
-- window. The game tells addons nothing about a bite: Bite.lua goes by how
-- loud the splash is.
-- Where the icon waits when it is not over the bobber: where you dragged it,
-- else the middle of the screen, a quarter down. MoP Classic gives the bobber
-- no nameplate (Classic Era and TBC are not known to), so there the waiting
-- place is all there is.
ns.HOME_DOWN = 0.25 -- the middle of the waiting icon: this far down the screen

-- Only dragging saves a place. One that is exactly a default of an earlier
-- version is none of yours: you get today's.
local function IsOldDefault(saved)
    local point, relativePoint, x, y = saved[1], saved[2], saved[3], saved[4]
    local function Is(p, r, height)
        return point == p and relativePoint == r and x == 0 and math.abs(y - height) < 0.01
    end
    return Is("TOP", "TOP", -8) or Is("CENTER", "CENTER", 180)
        or Is("CENTER", "BOTTOM", UIParent:GetHeight() * 0.62 / 0.8)
end

function ns.PlaceIconHome(button)
    local saved = ns.settings.biteIconPos
    if saved and IsOldDefault(saved) then
        saved, ns.settings.biteIconPos = nil, nil
    end
    button:ClearAllPoints()
    if saved then
        button:SetPoint(saved[1], UIParent, saved[2], saved[3], saved[4])
    else
        -- offsets count in the button's own scale (0.8)
        button:SetPoint("CENTER", UIParent, "TOP", 0, -UIParent:GetHeight() * ns.HOME_DOWN / 0.8)
    end
end

local biteIcon
local lootShown -- counts the endings, so an older timer never hides a newer one
local caught -- this cast brought something in

local function CreateBiteIcon()
    local button = CreateFrame("Button", nil, UIParent)
    button:SetSize(40, 40)
    button:SetScale(0.8)  -- icon, timer and name shrink together
    button:SetFrameStrata("MEDIUM") -- under the game's options and menus
    button:SetFrameLevel(500) -- but over the window and the bars
    button:SetClampedToScreen(true)
    ns.PlaceIconHome(button)
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints()

    -- The red stroke across the icon: the line came in empty.
    local stroke = button:CreateLine(nil, "OVERLAY")
    stroke:SetColorTexture(0.9, 0.1, 0.1, 1)
    stroke:SetThickness(4)
    stroke:SetStartPoint("BOTTOMLEFT", 3, 3)
    stroke:SetEndPoint("TOPRIGHT", -3, -3)
    stroke:Hide()
    button.icon, button.stroke = icon, stroke

    button:RegisterForClicks("LeftButtonUp")
    -- A right-click over the icon must still reach the game: it hooks the fish.
    if button.SetPassThroughButtons then
        button:SetPassThroughButtons("RightButton")
    end
    -- Only ever opens: closing it would end Fishing mode in mid-cast.
    button:SetScript("OnClick", function() ns.Window.Open() end)
    button:SetMovable(true)
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnDragStart", function(self)
        iconDragged = true
        self:StartMoving()
    end)
    button:SetScript("OnDragStop", function(self)
        iconDragged = false
        self:StopMovingOrSizing()
        UpdateIconMouse()
        local point, _, relativePoint, x, y = self:GetPoint(1)
        ns.settings.biteIconPos = { point, relativePoint, x, y }
    end)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Fishing <3")
        if ns.IsClassicClient() then
            GameTooltip:AddLine("When it glows, right-click to reel in.", 1, 0.82, 0)
            GameTooltip:AddLine("Far cast: click the bobber itself.", 1, 0.82, 0)
        else
            GameTooltip:AddLine("Right-click to catch the fish when it glows.", 1, 0.82, 0)
        end
        GameTooltip:AddLine("Click: open the window. Drag: move this icon.", 1, 1, 1)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return button
end

-- Over the bobber (and waiting at home) stand the hook and worm of the
-- game's Fishing symbol, cut free. The glow is their outline, the same canvas;
-- the figure fills most of it, hence a little larger than the button.
ns.BITE_ICON = "Interface\\AddOns\\FishingLove\\Media\\BobberHook"
ns.BITE_GLOW = "Interface\\AddOns\\FishingLove\\Media\\BobberHookGlow"
ns.BITE_ICON_SIZE = 46

-- While the line is out the hook swings gently from its eye. The picture itself
-- is turned, the way the shake on a bite turns it: no second picture, no
-- animation group, and it is never hidden (with an animation group on it the
-- waiting hook was not seen in the game). The button keeps its place, clicks
-- and drag.
local SWING_RADIANS, SWING_SECONDS = math.rad(6), 3.2
-- The eye of the hook, from the middle of the picture (BobberHook, 128 px).
local EYE_X, EYE_Y = 6 / 128 * ns.BITE_ICON_SIZE, 49 / 128 * ns.BITE_ICON_SIZE
local swinging, swungFor

-- The game turns a picture about its middle: move it so the eye stays put.
local function Hang(radians)
    local cos, sin = math.cos(radians), math.sin(radians)
    local x = EYE_X - (EYE_X * cos - EYE_Y * sin)
    local y = EYE_Y - (EYE_X * sin + EYE_Y * cos)
    local picture = biteIcon.icon
    picture:ClearAllPoints()
    picture:SetPoint("CENTER", biteIcon, "CENTER", x, y)
    picture:SetRotation(radians)
end

function ns.SwingHook(on)
    if not on then
        if swinging and swinging:IsShown() then
            swinging:Hide()
            Hang(0)
        end
        return
    end
    if not swinging then
        swinging = CreateFrame("Frame", nil, biteIcon) -- a hidden icon does not swing
        swinging:SetScript("OnUpdate", function(_, elapsed)
            swungFor = swungFor + elapsed
            Hang(SWING_RADIANS * math.sin(2 * math.pi * swungFor / SWING_SECONDS))
        end)
        ns.swingFrame = swinging
        swungFor = 0
    elseif not swinging:IsShown() then
        swungFor = 0
    end
    swinging:Show()
end

local function ShowArt()
    local icon = biteIcon.icon
    icon:ClearAllPoints()
    icon:SetPoint("CENTER", biteIcon, "CENTER")
    icon:SetSize(ns.BITE_ICON_SIZE, ns.BITE_ICON_SIZE)
    icon:SetTexture(ns.BITE_ICON)
    icon:SetTexCoord(0, 1, 0, 1)
    icon:SetAlpha(1)
end

local function ShowFishing()
    ns.IconHome()
    biteIcon:SetAlpha(1)
    -- the counter only ever goes up: restarting it let an old timer hide the new icon
    lootShown, caught = (lootShown or 0) + 1, false
    biteIcon.stroke:Hide()
    ShowArt()
end

ns.On("FISHINGLOVE_CAST_START", function()
    if not biteIcon then
        if InCombatLockdown() then
            return
        end
        biteIcon = CreateBiteIcon()
        ns.biteIcon = biteIcon
    end
    ShowFishing()
    ns.SwingHook(true)
    biteIcon:Show()
    -- unseen until it stands over the new bobber, so it flashes nowhere else;
    -- without a bobber plate it shows at home after a moment (a named bobber
    -- has its plate well before that, so the icon never jumps)
    local cast = lootShown
    biteIcon:SetAlpha(0)
    C_Timer.After(1, function()
        if lootShown == cast then biteIcon:SetAlpha(1) end
    end)
end)

ns.On("FISHINGLOVE_CAST_STOP", function()
    if biteIcon then
        ns.SwingHook(false)
    end
    if not biteIcon or caught or not biteIcon:IsShown() then
        return
    end
    biteIcon:StopMovingOrSizing()
    biteIcon:SetAlpha(1)
    lootShown = (lootShown or 0) + 1
    local mine = lootShown
    -- The loot arrives a moment after the line; without it the catch is missed.
    C_Timer.After(0.7, function()
        if lootShown ~= mine then
            return
        end
        biteIcon.stroke:Show()
        C_Timer.After(1.2, function()
            if lootShown == mine then
                ShowFishing()
                biteIcon:Hide()
            end
        end)
    end)
end)

-- Caught: the hook goes, and what you caught appears in its place and hops off
-- from there (Catches.lua). The next cast brings the hook back.
ns.On("FISHINGLOVE_CAUGHT", function(loot)
    if not biteIcon or not (loot and loot[1]) then
        return
    end
    ns.Bite.Still()
    ns.SwingHook(false)
    lootShown, caught = (lootShown or 0) + 1, true
    biteIcon.stroke:Hide()
    biteIcon:Hide()
end)
