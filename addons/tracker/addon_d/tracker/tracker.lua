--dofile("../data/addon_d/tracker/tracker.lua");

-- areas defined
local author = 'meldavy'
local addonName = 'tracker'
_G['ADDONS'] = _G['ADDONS'] or {}
_G['ADDONS'][author] = _G['ADDONS'][author] or {}
_G['ADDONS'][author][addonName] = _G['ADDONS'][author][addonName] or {}

-- get a pointer to the area
local Tracker = _G['ADDONS'][author][addonName]
local acutil = require('acutil')
local base = {}

Tracker.SettingsFileLoc = string.format('../addons/%s/settings.json', addonName)

Tracker.Settings = {
    Position = {
        X = 400,
        Y = 400
    }
};

Tracker.GaugeHeight = 25
Tracker.RowBoxHeight = 28   -- height of each row's box (tightened from 60)
Tracker.RowHeight = 30      -- vertical spacing between each tracked buff's row (tightened from 65)
Tracker.RowStartY = 22      -- y position of the first row (below the title text)

Tracker.Default = {
    Height = 22 + (Tracker.RowHeight * 2) + 6,  -- title + 2 rows + small buffer
    Width = 250,
    IsVisible = 0,
    Movable = 1,
    Enabled = 1, -- Hittest
};

Tracker.TimerTickInterval = 0.1  -- seconds between duration-bar refreshes

-- ============================================================
-- TRACKED BUFFS
-- Add/remove entries here to track more or fewer buffs at once.
-- Each entry gets its own icon + gauge bar, stacked vertically.
--
-- Each tracked buff has two phases:
--   1. "stack"    - StackBuffID is active, gauge shows current/max stacks
--   2. "duration" - once StackBuffID reaches MaxStacks and converts into
--                   FollowupBuffID, the gauge switches to a countdown timer
--                   showing how much longer FollowupBuffID has left
-- ============================================================
Tracker.TrackedBuffs = {
    {
        Key = 'defiance',
        StackBuffID = 3357,        -- [Defiance] - Executor's Aura of Defiance stack buff
        FollowupBuffID = 3358,     -- [Abyssal Executor] - granted once Defiance hits max stacks
        FollowupDuration = 15,     -- fixed duration in seconds (Abyssal Executor)
        IconBuffID = 3357,         -- buff used to pull the corner icon
        MaxStacks = 15,
        Mode = 'stack',            -- runtime state: 'stack' or 'duration'
        CurrentStack = 0,
        PreviousStackCount = 0,
    },
    {
        Key = 'toucher',
        StackBuffID = 3324,        -- [Toucher] - Touche_Buff, Crit Rate/Accuracy stack buff
        FollowupBuffID = 3325,     -- [Toucher_max_buff] - granted once Toucher hits max stacks
        FollowupDuration = 10,     -- fixed duration in seconds (Toucher_max_buff)
        IconBuffID = 3324,
        MaxStacks = 15,
        Mode = 'stack',
        CurrentStack = 0,
        PreviousStackCount = 0,
    },
}

-- lookup table populated on init: BuffID -> { cfg = <entry>, role = 'stack'|'followup' }
Tracker.BuffLookup = {}

function TRACKER_ON_INIT(addon, frame)
    Tracker.addon = addon;
    Tracker.frame = frame;
    -- load settings
    if not Tracker.Loaded then
        local t, err = acutil.loadJSON(Tracker.SettingsFileLoc, Tracker.Settings);
        if err then
        else
            Tracker.Settings = t;
            Tracker.Loaded = true;
        end
    end

    -- build the buff ID -> tracked-buff-config lookup table (covers both the
    -- stack buff and its followup buff, so either can trigger a refresh)
    Tracker.BuffLookup = {}
    for _, cfg in ipairs(Tracker.TrackedBuffs) do
        cfg.Mode = 'stack'
        cfg.CurrentStack = 0
        cfg.PreviousStackCount = 0
        Tracker.BuffLookup[cfg.StackBuffID] = { cfg = cfg, role = 'stack' }
        Tracker.BuffLookup[cfg.FollowupBuffID] = { cfg = cfg, role = 'followup' }
    end

    -- initialize frame
    TRACKER_ON_FRAME_INIT(frame)
    addon:RegisterMsg('BUFF_REMOVE', 'TRACKER_ON_BUFF_MSG');
    addon:RegisterMsg('BUFF_ADD', 'TRACKER_ON_BUFF_MSG');
    addon:RegisterMsg('BUFF_UPDATE', 'TRACKER_ON_BUFF_MSG');
end

function TRACKER_ON_BUFF_MSG(frame, msg, buffIndex, buffType)
    local entry = Tracker.BuffLookup[buffType]
    if entry == nil then
        return -- not one of our tracked buffs, ignore
    end
    TRACKER_REFRESH_ROW(frame, entry.cfg)
end

-- re-derives a row's current state directly from the game rather than trusting
-- BUFF_ADD/BUFF_REMOVE ordering (the stack buff disappearing and the followup
-- buff appearing can arrive in either order in the same tick)
function TRACKER_REFRESH_ROW(frame, cfg)
    local myHandle = session.GetMyHandle()
    local stackBuff = info.GetBuff(myHandle, cfg.StackBuffID)
    local gaugeBox = frame:GetChildRecursively("gaugebox_" .. cfg.Key)
    local gauge = frame:GetChildRecursively("gauge_" .. cfg.Key)

    if stackBuff ~= nil then
        -- ===== STACK MODE: building up stacks =====
        -- checked FIRST and takes priority over an in-progress duration timer -
        -- a fresh round of stacking overwrites/interrupts any lingering countdown immediately
        cfg.Mode = 'stack'
        local buffOver = stackBuff.over
        cfg.CurrentStack = buffOver

        if (gauge ~= nil) then
            AUTO_CAST(gauge)
            if (buffOver == cfg.MaxStacks) then
                gauge:SetSkinName('tracker_gauge_green')
            else
                gauge:SetSkinName('tracker_gauge_yellow')
            end
            gauge:SetPoint(buffOver, cfg.MaxStacks);
        end

        if (cfg.PreviousStackCount ~= buffOver) then
            cfg.PreviousStackCount = buffOver
            if (buffOver == cfg.MaxStacks) then
                local actor = world.GetActor(myHandle)
                effect.PlayActorEffect(actor, "F_sys_TPBOX_great_300", 'None', 1.0, 4.0)
            end
        end

        if (gaugeBox ~= nil) then
            if (buffOver > 0) then
                gaugeBox:ShowWindow(1)
            else
                gaugeBox:ShowWindow(0)
            end
        end
    else
        local followupBuff = info.GetBuff(myHandle, cfg.FollowupBuffID)
        if followupBuff ~= nil then
            -- ===== DURATION MODE: max stacks reached, buff converted =====
            cfg.Mode = 'duration'

            if (gauge ~= nil) then
                AUTO_CAST(gauge)
                gauge:SetSkinName('tracker_gauge_green')
                gauge:SetPoint(followupBuff.time / 1000, cfg.FollowupDuration);
            end

            cfg.CurrentStack = 1 -- treat as "active" for overall frame visibility
            if (gaugeBox ~= nil) then
                gaugeBox:ShowWindow(1)
            end

            TRACKER_ENSURE_TIMER_RUNNING()
        else
            -- ===== NEITHER buff active =====
            cfg.Mode = 'stack'
            cfg.CurrentStack = 0
            cfg.PreviousStackCount = 0
            if (gaugeBox ~= nil) then
                gaugeBox:ShowWindow(0)
            end
        end
    end

    TRACKER_UPDATE_FRAME_VISIBILITY(frame)
end

-- shows the frame if ANY tracked buff currently has stacks or an active followup, hides it if none do
function TRACKER_UPDATE_FRAME_VISIBILITY(frame)
    for _, cfg in ipairs(Tracker.TrackedBuffs) do
        if (cfg.CurrentStack > 0) then
            frame:ShowWindow(1)
            return
        end
    end
    frame:ShowWindow(0)
end

-- starts the duration-tracking poll loop if it isn't already running
function TRACKER_ENSURE_TIMER_RUNNING()
    if Tracker.TimerRunning then
        return
    end
    Tracker.TimerRunning = true
    ReserveScript("TRACKER_ON_TIMER_TICK()", Tracker.TimerTickInterval)
end

-- ticks every Tracker.TimerTickInterval seconds while any row is in duration
-- mode; refreshes each duration-mode row and reschedules itself, or stops
-- once none remain. Uses ReserveScript (a simple delayed global-function call)
-- rather than a ui::CAddOnTimer widget, to avoid the tolua.cast surface entirely.
function TRACKER_ON_TIMER_TICK()
    local frame = Tracker.frame
    local anyDurationRows = false
    for _, cfg in ipairs(Tracker.TrackedBuffs) do
        if (cfg.Mode == 'duration') then
            anyDurationRows = true
            TRACKER_REFRESH_ROW(frame, cfg)
        end
    end
    if anyDurationRows then
        ReserveScript("TRACKER_ON_TIMER_TICK()", Tracker.TimerTickInterval)
    else
        Tracker.TimerRunning = false
    end
end

function TRACKER_ON_FRAME_INIT(frame)
    -- enable frame reposition through drag and move
    frame:EnableMove(Tracker.Default.Movable);
    frame:EnableHitTest(Tracker.Default.Enabled);
    frame:SetEventScript(ui.LBUTTONUP, "TRACKER_END_DRAG");

    -- draw the frame
    frame:SetSkinName('None');

    -- set default position of frame
    frame:Move(Tracker.Settings.Position.X, Tracker.Settings.Position.Y);
    frame:SetOffset(Tracker.Settings.Position.X, Tracker.Settings.Position.Y);

    -- set default size and visibility
    frame:Resize(Tracker.Default.Width, Tracker.Default.Height);

    local infoText = frame:CreateOrGetControl("richtext", "infoText", 200, 18, ui.LEFT, ui.TOP, 10, 0, 0, 0);
    local label = Tracker:GetTranslatedString("addon_title")
    infoText:SetText("{@st42}".. label .. "{/}")
    infoText:EnableHitTest(0)

    -- duration-mode countdown uses ReserveScript polling (see TRACKER_ON_TIMER_TICK)
    -- rather than a timer widget, so nothing to create here
    Tracker.TimerRunning = false

    -- build one row (icon + gauge bar) per tracked buff
    for i, cfg in ipairs(Tracker.TrackedBuffs) do
        local rowY = Tracker.RowStartY + ((i - 1) * Tracker.RowHeight)
        TRACKER_CREATE_GAUGE_ROW(frame, cfg, rowY)
    end

    frame:ShowWindow(Tracker.Default.IsVisible);
end

-- creates one icon+gauge row for a single tracked buff, positioned at the given Y offset
function TRACKER_CREATE_GAUGE_ROW(frame, cfg, rowY)
    local gaugeBox = frame:CreateOrGetControl("groupbox", "gaugebox_" .. cfg.Key, 250, Tracker.RowBoxHeight, ui.LEFT, ui.TOP, 10, rowY, 0, 0);

    local skillgaugeleft = gaugeBox:CreateOrGetControl("picture", "skillgaugeleft_" .. cfg.Key, 4, 21, ui.LEFT, ui.TOP, 30, 1, 0, 0);
    AUTO_CAST(skillgaugeleft)
    skillgaugeleft:SetEnableStretch(1)
    skillgaugeleft:SetImage("skillgaugeleft")
    skillgaugeleft:EnableHitTest(0)

    local skillgaugeright = gaugeBox:CreateOrGetControl("picture", "skillgaugeright_" .. cfg.Key, 4, 21, ui.LEFT, ui.TOP, 34 + 187, 1, 0, 0);
    AUTO_CAST(skillgaugeright)
    skillgaugeright:SetEnableStretch(1)
    skillgaugeright:SetImage("skillgaugeright")
    skillgaugeright:EnableHitTest(0)

    local gauge = gaugeBox:CreateOrGetControl("gauge", "gauge_" .. cfg.Key, 187, Tracker.GaugeHeight, ui.LEFT, ui.TOP, 34, 0, 0, 0);
    AUTO_CAST(gauge)
    gauge:SetSkinName("tracker_gauge_yellow")
    gauge:SetPoint(0, cfg.MaxStacks);
    gauge:AddStat('{s13}%v');
    gauge:SetStatFont(0, 'quickiconfont');
    gauge:SetStatOffset(0, 0, 0);
    gauge:SetStatAlign(0, ui.CENTER_HORZ, ui.CENTER_VERT);
    gauge:EnableHitTest(0)

    local image = gaugeBox:CreateOrGetControl("picture", "image_" .. cfg.Key, Tracker.GaugeHeight, Tracker.GaugeHeight, ui.LEFT, ui.TOP, 0, 0, 0, 0);
    AUTO_CAST(image)
    image:SetEnableStretch(1)
    local buffCls = GetClassByType('Buff', cfg.IconBuffID);
    image:SetImage("icon_" .. buffCls.Icon)
    image:EnableHitTest(0)

    -- start hidden; TRACKER_REFRESH_ROW shows/hides this row as buffs come and go
    gaugeBox:ShowWindow(0)
end

function TRACKER_END_DRAG(frame, ctrl)
    Tracker.Settings.Position.X = Tracker.frame:GetX();
    Tracker.Settings.Position.Y = Tracker.frame:GetY();
    TRACKER_SAVE_SETTINGS();
end

function TRACKER_SAVE_SETTINGS()
    acutil.saveJSON(Tracker.SettingsFileLoc, Tracker.Settings);
end

-- general utilities

Tracker.Strings = {
    ["addon_title"] = {
        ['en'] = "Tracker"
    },
    ["defiance"] = {
        ['en'] = "Defiance"
    },
    ["toucher"] = {
        ['en'] = "Toucher"
    }
}

function Tracker.GetTranslatedString(self, strName)
    local countrycode = option.GetCurrentCountry()
    local language = 'kr'
    if countrycode == 'kr' then
        language = 'kr'
    else
        language = 'en'
    end

    if (self.Strings[strName] == nil) then
        return nil
    else
        return self.Strings[strName][language]
    end
end

function Tracker.SetupHook(func, baseFuncName)
    local addonUpper = string.upper(addonName)
    local replacementName = addonUpper .. "_BASE_" .. baseFuncName
    if (_G[replacementName] == nil) then
        _G[replacementName] = _G[baseFuncName];
        _G[baseFuncName] = func
    end
    base[baseFuncName] = _G[replacementName]
end
