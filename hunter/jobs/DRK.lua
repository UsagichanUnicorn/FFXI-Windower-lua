-- DRK module for hunter (skeleton - tweak once you start playing it). Loaded when DRK is your main
-- or sub job. Everything here is a starting point: change the lists and defaults to taste.
--
-- What it does:
--   Arcane Circle  kept up (default on)
--   Last Resort    kept up (default on; lowers defense for more attack)
--   Souleater      off by default, because it costs HP; when on, only used above souleater_min_hpp
--   Endark         off by default; //hunter endark 1 keeps Endark up, //hunter endark 2 keeps Endark II up
--   Magic burst   nukes (Stone/Water/Aero/Fire/Blizzard/Thunder, tier I-III) on skillchains on the hunt target,
--                 only while DRK is your MAIN job (default on, tier III). //hunter mb off to stop it.
--   Absorb-ACC / Absorb-DEX  cast on the target in melee whenever ready (1 minute recast, 90 second effect),
--                 only above absorb_mpp % MP and never ahead of a pending magic burst (default on)
--   Aspir II      cast on the target in melee when MP is under aspir_mpp % (default on, 50%); 5 MP, 75 second recast.
--                 No effect on undead (not checked - turn it off for those with //hunter aspir off)
-- Ideas for later: Dark Seal before spells, Weapon Bash, Consume Mana, other Absorb-* spells, Drain
-- when HP is low, Nether Void before an Absorb.
local core = ...
local config = core.config
local chat = core.chat

local defaults = {
    arcane_circle = true,
    last_resort = true,
    souleater = false,
    souleater_min_hpp = 80,   -- Souleater is only used above this HP %
    endark = 0,               -- 0 = off, 1 = Endark, 2 = Endark II (needs the job point gift)
    absorb_acc = true,    -- Absorb-ACC on the target in melee
    absorb_dex = true,    -- Absorb-DEX on the target in melee
    absorb_mpp = 50,      -- Absorbs are only cast above this MP %
    aspir = true,         -- Aspir II on the target in melee when MP is low
    aspir_mpp = 50,       -- Aspir II is only cast under this MP %
}
local settings = config.load('data/DRK.xml', defaults)
local mod = {settings = settings}

core.register_ja_names({'Arcane Circle', 'Last Resort', 'Souleater'})
core.register_buff_names({'Arcane Circle', 'Last Resort', 'Souleater', 'Endark', 'Endark II'})
local BUFF = core.BUFF
local res = core.res

-- DRK as a support job: only what the support job can use at its level (levels from bg-wiki's Dark Knight page).
-- Sub-job accessible: Last Resort 15, Souleater 30, Absorb-DEX 41, Absorb-STR 43. Main job only: Arcane Circle's use here,
-- Absorb-ACC (61), Aspir II (78), Endark (85), Endark II, all tier III nukes, and the magic burst (now in mb.lua).
local function sub_level_ok(player, need)
    if player.main_job == 'DRK' then return true end
    return (player.sub_job_level or 0) >= need
end

mod.ja = {
    {name = 'Arcane Circle', tgt = '<me>',
        need = function(c) return settings.arcane_circle and c.main('DRK') and c.player.status == 1
            and BUFF['Arcane Circle'] and not c.buffs[BUFF['Arcane Circle']] end},
    {name = 'Last Resort', tgt = '<me>',
        need = function(c) return settings.last_resort and c.has('DRK') and sub_level_ok(c.player, 15) and c.player.status == 1
            and BUFF['Last Resort'] and not c.buffs[BUFF['Last Resort']] end},
    {name = 'Souleater', tgt = '<me>',
        need = function(c) return settings.souleater and c.has('DRK') and sub_level_ok(c.player, 30) and c.player.status == 1
            and (c.player.vitals.hpp or 0) >= (settings.souleater_min_hpp or 80)
            and BUFF['Souleater'] and not c.buffs[BUFF['Souleater']] end},
}

-- Endark / Endark II (Endark II gives the Endark effect with more attack)
local ENDARK = {}
pcall(function()
    for _, v in pairs(core.res.spells) do
        if v.en == 'Endark' or v.en == 'Endark II' then ENDARK[v.en] = v end
    end
end)

-- 0 = off, 1 = Endark, 2 = Endark II (an old true/false value is read as 1/0)
local function endark_tier()
    local t = settings.endark
    if t == true then return 1 end
    t = tonumber(t)
    return (t == 1 or t == 2) and t or 0
end

local function try_endark(player, buffs, now)
    local tier = endark_tier()
    if player.main_job ~= 'DRK' then return false end   -- Endark is main job only
    if tier == 0 or not core.cast_ok(player, buffs, now, 'DRK') then return false end
    local sp = (tier == 2) and ENDARK['Endark II'] or ENDARK['Endark']
    if not sp then return false end
    if (BUFF['Endark'] and buffs[BUFF['Endark']]) or (BUFF['Endark II'] and buffs[BUFF['Endark II']]) then return false end
    local env = core.spell_env(player)
    if env and core.usable(env, player, sp) then
        core.cast_spell(sp, '<me>', nil, 'Cast ' .. sp.en)
        return true
    end
    return false
end

--------------------------------------------------------------------------
-- Magic burst
--------------------------------------------------------------------------
-- Done by the shared engine (mb.lua). DRK gets tier I-III of the six elements (no IV / V) and bursts as main job only.
core.mb.register('DRK', {main_only = true, pick = core.mb.nuke_picker{name = core.mb.standard_names, top = 3}})

-- Absorb-ACC / Absorb-DEX: the recast (1 min) against a 90 s effect keeps them nearly always up, so there is
-- no buff check; they are cast whenever ready. Skipped while a burst is waiting or MP is low.
local ABSORBS = {}
pcall(function()
    for _, v in pairs(res.spells) do
        if v.en == 'Absorb-ACC' then ABSORBS.acc = v elseif v.en == 'Absorb-DEX' then ABSORBS.dex = v
        elseif v.en == 'Aspir II' then ABSORBS.aspir = v end
    end
end)

local function try_absorb(player, mob, buffs, now)
    if not (settings.absorb_acc or settings.absorb_dex) then return false end
    if core.mb.busy() then return false end
    if not core.cast_ok(player, buffs, now, 'DRK') then return false end
    if (player.vitals.mpp or 0) < (tonumber(settings.absorb_mpp) or 50) then return false end
    if not mob or core.dist(mob) > 20 then return false end   -- spell range is 21'
    local env = core.spell_env(player)
    if not env then return false end
    for _, key in ipairs({'acc', 'dex'}) do
        local sp = ABSORBS[key]
        local allowed = (key == 'acc') and player.main_job == 'DRK' or (key == 'dex' and sub_level_ok(player, 41))
        if sp and allowed and settings['absorb_' .. key] and core.usable(env, player, sp) then
            core.cast_spell(sp, '<t>', nil, 'Cast ' .. sp.en)
            return true
        end
    end
    return false
end

-- Aspir II when MP is getting low (it is only 5 MP; the 75 s recast is the throttle)
local function try_aspir(player, mob, buffs, now)
    local sp = ABSORBS.aspir
    if not settings.aspir or not sp or player.main_job ~= 'DRK' then return false end   -- Aspir II is main job only
    if core.mb.busy() then return false end
    if not core.cast_ok(player, buffs, now, 'DRK') then return false end
    if (player.vitals.mpp or 100) >= (tonumber(settings.aspir_mpp) or 50) then return false end
    if not mob or core.dist(mob) > 20 then return false end   -- spell range is 21'
    local env = core.spell_env(player)
    if env and core.usable(env, player, sp) then
        core.cast_spell(sp, '<t>', nil, 'Cast ' .. sp.en)
        return true
    end
    return false
end

function mod.first(player, mob, buffs, now)
    return try_aspir(player, mob, buffs, now) or try_absorb(player, mob, buffs, now)
end

function mod.idle(player, mob, buffs, now) return try_endark(player, buffs, now) end
function mod.gap(player, mob, buffs, now) return try_endark(player, buffs, now) end

local function flag(key, label, args)
    if args[2] == 'on' then settings[key] = true
    elseif args[2] == 'off' then settings[key] = false
    elseif args[2] == nil then settings[key] = not settings[key]
    else chat('Usage: ' .. label .. ' [on|off]') return end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

local function set_number(key, text, lo, hi, usage, show)
    local n = tonumber(text)
    if n and n >= lo and n <= hi then
        settings[key] = n
        settings:save()
    elseif text ~= nil then
        chat(usage)
        return false
    end
    chat(show())
    return true
end

function mod.command(cmd, args)
    if cmd == 'arcanecircle' then flag('arcane_circle', 'Arcane Circle', args)
    elseif cmd == 'lastresort' then flag('last_resort', 'Last Resort', args)
    elseif cmd == 'souleater' then flag('souleater', 'Souleater', args)
    elseif cmd == 'absorbacc' then flag('absorb_acc', 'Absorb-ACC', args)
    elseif cmd == 'absorbdex' then flag('absorb_dex', 'Absorb-DEX', args)
    elseif cmd == 'absorbmpp' then
        return set_number('absorb_mpp', args[2], 0, 100, 'Usage: absorbmpp <0-100>', function()
            return ('Absorbs are cast above %d%% MP'):format(settings.absorb_mpp or 50)
        end) or true
    elseif cmd == 'aspir' then flag('aspir', 'Aspir II', args)
    elseif cmd == 'aspirmpp' then
        return set_number('aspir_mpp', args[2], 1, 100, 'Usage: aspirmpp <1-100>', function()
            return ('Aspir II is cast under %d%% MP'):format(settings.aspir_mpp or 50)
        end) or true
    elseif cmd == 'endark' then
        local a = args[2]
        if a == '1' or a == '2' then
            settings.endark = tonumber(a)
        elseif a == 'off' or a == '0' then
            settings.endark = 0
        elseif a ~= nil then
            chat('Usage: endark [1|2|off]')
            return true
        end
        settings:save()
        local t = endark_tier()
        chat('Endark: ' .. (t == 0 and 'off' or ('tier ' .. t)))
    else return false end
    return true
end

function mod.show(say, onoff)
    say(('DRK: Arcane Circle %s   Last Resort %s   Souleater %s (above %d%% HP)   Endark %s'):format(
        onoff(settings.arcane_circle), onoff(settings.last_resort), onoff(settings.souleater),
        settings.souleater_min_hpp or 80, endark_tier() == 0 and 'off' or ('tier ' .. endark_tier())))
    say(('DRK Absorb-ACC %s   Absorb-DEX %s   above %d%% MP'):format(
        onoff(settings.absorb_acc), onoff(settings.absorb_dex), tonumber(settings.absorb_mpp) or 50))
    say(('DRK Aspir II %s   under %d%% MP'):format(onoff(settings.aspir), tonumber(settings.aspir_mpp) or 50))
end

mod.help = {
    '//hunter arcanecircle [on|off]   DRK: keep Arcane Circle up',
    '//hunter lastresort [on|off]   DRK: keep Last Resort up',
    '//hunter souleater [on|off]   DRK: use Souleater (costs HP; only above souleater_min_hpp)',
    '//hunter endark [1|2|off]   DRK: keep Endark (1) or Endark II (2) up',
    '//hunter absorbacc [on|off]   DRK: Absorb-ACC on the target in melee when ready',
    '//hunter absorbdex [on|off]   DRK: Absorb-DEX on the target in melee when ready',
    '//hunter absorbmpp <0-100>   DRK: only cast the Absorbs above this MP % (default 50)',
    '//hunter aspir [on|off]   DRK: Aspir II on the target in melee when MP is low (not for undead)',
    '//hunter aspirmpp <1-100>   DRK: cast Aspir II under this MP % (default 50)',
}

return mod
