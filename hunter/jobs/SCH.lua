-- SCH module for hunter. Loaded when SCH is your main or sub job; almost everything here runs with SCH as main job only.
--   Arts       keeps Dark Arts or Light Arts on (//hunter arts light|dark|off)
--   Buffs      Regen, Protect, Shell, Stoneskin, Aquaveil kept up (highest tier you can cast)
--   Sublimation  started when it is off, and used again to take the MP when it is charged and your MP is low
--   Helix      a Helix of your chosen element kept on the target
--   Magic burst  skillchains on the target are burst with the biggest nuke of a fitting element (engine: mb.lua)
--   Cure       cures yourself when HP is low
--   Party heal heals the party member with the lowest HP % (Cure tier by how much HP is missing), main job only
local core = ...
local res, config = core.res, core.config
local chat, dist = core.chat, core.dist

--------------------------------------------------------------------------
-- Settings (data/SCH.xml)
--------------------------------------------------------------------------
-- (words, not digits, for text settings: a digit is saved as a number and then does not match the default)
local defaults = {
    arts = 'dark',        -- 'dark', 'light' or 'off'
    buffs = true,         -- keep the buffs below up (//hunter schbuffs)
    regen = true, protect = true, shell = true, stoneskin = true, aquaveil = true,
    sublimation = true,   -- use Sublimation (//hunter sublimation)
    sub_hpp = 70,         -- only start a Sublimation when HP is at least this %
    sub_mpp = 70,         -- use it again to take the MP when MP is under this %
    helix = 'dark',       -- element of the Helix to keep on the target: fire, ice, wind, earth, thunder, water, light, dark or off
    helix_time = 90,      -- seconds before the Helix is cast again on the same target
    helix_hpp = 30,       -- not on a target under this HP %
    helix_mpp = 30,       -- not when your MP is under this %
    cure = true,          -- cure yourself when HP is low
    cure_hpp = 75,        -- start curing under this HP % with a low tier
    cure_big_hpp = 50,    -- under this HP % use the strongest tier
    heal = true,          -- heal party members (//hunter schheal)
    heal_hpp = 70,        -- heal members under this HP % (//hunter schhealhpp)
}
for i = 1, 5 do defaults['heal' .. i] = true end   -- party slots p1 to p5 (you are handled by the cure above)
local settings = config.load('data/SCH.xml', defaults)
local mod = {settings = settings}

core.register_ja_names({'Light Arts', 'Dark Arts', 'Sublimation'})
local RC = core.RC

local SCH_ID = 20        -- job id of Scholar in the game resources
local RECAST_FALLBACK = 150   -- a buff whose status id we could not look up is recast this many seconds after the last cast

--------------------------------------------------------------------------
-- Resources
--------------------------------------------------------------------------
local SPELL = {}
local JA_ID = {}
local BUFF_IDS = {}
pcall(function()
    for _, v in pairs(res.spells) do
        if v.en then SPELL[v.en] = v end
    end
    for id, v in pairs(res.job_abilities) do
        if v.en == 'Light Arts' or v.en == 'Dark Arts' or v.en == 'Sublimation' then JA_ID[v.en] = v.id or id end
    end
    for id, v in pairs(res.buffs) do
        if v.en == 'Light Arts' or v.en == 'Dark Arts' or v.en == 'Sublimation: Activated'
            or v.en == 'Sublimation: Complete'
            or v.en == 'Addendum: White' or v.en == 'Addendum: Black' then
            BUFF_IDS[v.en] = BUFF_IDS[v.en] or {}
            table.insert(BUFF_IDS[v.en], v.id or id)
        end
    end
    for _, n in ipairs({'Light Arts', 'Dark Arts', 'Sublimation: Activated', 'Sublimation: Complete', 'Addendum: White', 'Addendum: Black'}) do
        if not BUFF_IDS[n] then print('hunter SCH: buff not found in resources: ' .. n) end
    end
end)

local function has_named(buffs, name)
    for _, id in ipairs(BUFF_IDS[name] or {}) do
        if buffs[id] then return true end
    end
    return false
end

-- Can SCH cast it at the level it has now? (the resources list the level each job gets a spell)
local function level_ok(player, sp)
    if not sp then return false end
    local lv = sp.levels and sp.levels[SCH_ID]
    if lv == nil then return true end   -- not listed: leave it to the game
    return (player.main_job_level or 0) >= lv
end

local function can_cast(env, player, sp)
    return sp and level_ok(player, sp) and core.usable(env, player, sp)
end

local function sch_main(player)
    return player and player.main_job == 'SCH'
end

--------------------------------------------------------------------------
-- Cure
--------------------------------------------------------------------------
local LOW_TIERS = {'Cure II', 'Cure'}
local BIG_TIERS = {'Cure IV', 'Cure III', 'Cure II', 'Cure'}

local function best_of(env, player, names)
    for _, n in ipairs(names) do
        local sp = SPELL[n]
        if sp and can_cast(env, player, sp) then return sp end
    end
    return nil
end

local function try_cure(player, buffs, now)
    if not settings.cure or not core.cast_ok(player, buffs, now, 'SCH', {urgent = true}) then return false end
    local hpp = player.vitals and player.vitals.hpp
    if not hpp or hpp <= 0 or hpp >= (settings.cure_hpp or 75) then return false end
    local env = core.spell_env(player)
    if not env then return false end
    local sp = best_of(env, player, hpp < (settings.cure_big_hpp or 50) and BIG_TIERS or LOW_TIERS)
    if not sp then return false end
    core.cast_spell(sp, '<me>', nil, ('Cast %s (HP %d%%)'):format(sp.en, hpp))
    return true
end

--------------------------------------------------------------------------
-- Abilities: Arts and Sublimation
--------------------------------------------------------------------------
local arts_wait_until, arts_tries = 0, 0   -- after using Arts, wait before checking again; give up after 2 uses that never show the status
local sub_wait_until = 0   -- after using Sublimation, wait for the game to show the buff (a second use right away would collect nothing)

local function use_ja(name, now)
    core.game_cmd('/ja "' .. name .. '" <me>')
    core.set_last_ja(now)
end

local function ja_ready(name)
    local id = JA_ID[name]
    if not id or not RC[name] or not core.knows_ja(id) then return false end
    local rc = windower.ffxi.get_ability_recasts()
    return rc and rc[RC[name]] == 0
end

local function try_abilities(player, buffs, now)
    if not sch_main(player) or core.cast_busy(now) then return false end
    if now - core.get_last_ja() < 2 then return false end

    -- Arts
    local want = settings.arts
    if (want == 'dark' or want == 'light') and now >= arts_wait_until then
        local name = want == 'dark' and 'Dark Arts' or 'Light Arts'
        -- an Addendum replaces its Arts status (Addendum: Black stands in for Dark Arts), so it counts as Arts being on
        local addendum = want == 'dark' and 'Addendum: Black' or 'Addendum: White'
        if has_named(buffs, name) or has_named(buffs, addendum) then
            arts_tries = 0
        elseif ja_ready(name) then
            if arts_tries >= 2 then
                -- used twice and the game never showed the status: stop here instead of repeating
                arts_wait_until = math.huge
                local names = {}
                for id in pairs(buffs) do
                    local v = res.buffs[id]
                    names[#names + 1] = (v and v.en or '?') .. ' (' .. id .. ')'
                end
                chat(name .. ' was used twice but no matching status shows up, so Hunter stopped using it. Status effects now: '
                    .. table.concat(names, ', '))
                return false
            end
            arts_tries = arts_tries + 1
            arts_wait_until = now + 15
            use_ja(name, now)
            chat('Use ' .. name)
            return true
        end
    end

    -- Sublimation
    if settings.sublimation and now >= sub_wait_until and (player.main_job_level or 0) >= 35 then
        local active = has_named(buffs, 'Sublimation: Activated')
        local complete = has_named(buffs, 'Sublimation: Complete')
        local hpp = player.vitals and player.vitals.hpp or 100
        local mpp = player.vitals and player.vitals.mpp or 100
        if complete and mpp < (settings.sub_mpp or 70) and ja_ready('Sublimation') then
            sub_wait_until = now + 6
            use_ja('Sublimation', now)
            chat(('Sublimation: take the stored MP (MP %d%%)'):format(mpp))
            return true
        elseif not active and not complete and hpp >= (settings.sub_hpp or 70) and ja_ready('Sublimation') then
            sub_wait_until = now + 6
            use_ja('Sublimation', now)
            chat('Sublimation: start storing MP')
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Buffs
--------------------------------------------------------------------------
-- setting key -> tiers to try, strongest first
local BUFF_SPELLS = {
    {key = 'regen',     tiers = {'Regen III', 'Regen II', 'Regen'}},
    {key = 'protect',   tiers = {'Protect IV', 'Protect III', 'Protect II', 'Protect'}},
    {key = 'shell',     tiers = {'Shell III', 'Shell II', 'Shell'}},
    {key = 'stoneskin', tiers = {'Stoneskin'}},
    {key = 'aquaveil',  tiers = {'Aquaveil'}},
}
local buff_cast_at = {}   -- spell name -> when we last cast it

-- Is the effect of this spell on us? Uses the status id the game resources give for the spell. Without one we go by
-- when we last cast it.
local function buffed(sp, buffs, now)
    if sp.status then return buffs[sp.status] and true or false end
    return now - (buff_cast_at[sp.en] or -1e9) < RECAST_FALLBACK
end

local function try_buffs(player, buffs, now)
    if not settings.buffs or not sch_main(player) then return false end
    if not core.cast_ok(player, buffs, now, 'SCH') then return false end
    local env
    for _, b in ipairs(BUFF_SPELLS) do
        if settings[b.key] then
            env = env or core.spell_env(player)
            if not env then return false end
            local sp = best_of(env, player, b.tiers)
            if sp and not buffed(sp, buffs, now) and now >= core.next_try(sp.id)
                and now - (buff_cast_at[sp.en] or -1e9) > 20 then   -- give the buff list time to update after a cast
                core.cast_spell(sp, '<me>', nil, 'Cast ' .. sp.en)
                return true
            end
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Helix on the target
--------------------------------------------------------------------------
local HELIX = {fire = 'Pyrohelix', ice = 'Cryohelix', wind = 'Anemohelix', earth = 'Geohelix',
               thunder = 'Ionohelix', water = 'Hydrohelix', light = 'Luminohelix', dark = 'Noctohelix'}
local EL_ALIAS = {fire = 'fire', ice = 'ice', blizzard = 'ice', wind = 'wind', aero = 'wind', earth = 'earth',
                  stone = 'earth', thunder = 'thunder', lightning = 'thunder', water = 'water', light = 'light',
                  dark = 'dark'}
local RESISTED = {[66]=true, [85]=true, [284]=true, [653]=true, [654]=true, [655]=true, [656]=true}
local HELIX_RANGE = 20
local helix_at = {}   -- mob id -> when its Helix was cast

local function try_helix(player, mob, buffs, now)
    local el = settings.helix
    if not mob or not mob.id or not HELIX[el] or not sch_main(player) or core.mb.busy() then return false end
    if (mob.hpp or 100) < (settings.helix_hpp or 30) or core.dist(mob) > HELIX_RANGE then return false end
    local mpp = player.vitals and player.vitals.mpp or 100
    if mpp < (settings.helix_mpp or 30) then return false end
    if now - (helix_at[mob.id] or -1e9) < (tonumber(settings.helix_time) or 90) then return false end
    if not core.cast_ok(player, buffs, now, 'SCH') then return false end
    local sp = SPELL[HELIX[el]]
    if not sp then return false end
    local env = core.spell_env(player)
    if not env or not can_cast(env, player, sp) then return false end
    core.cast_spell(sp, '<t>', {helix_for = mob.id}, 'Cast ' .. sp.en)
    return true
end

-- Party members: the one with the lowest HP % under the threshold, Cure tier chosen by how much HP is missing.
-- The HP numbers are rough guesses (like WHM's): tune them to your Cure potency.
local HEAL_TIERS = {
    {name = 'Cure IV',  min_missing = 500},
    {name = 'Cure III', min_missing = 250},
    {name = 'Cure II',  min_missing = 100},
    {name = 'Cure',     min_missing = 0},
}

local function try_party_heal(player, buffs, now)
    if not settings.heal or not sch_main(player) or not core.cast_ok(player, buffs, now, 'SCH', {urgent = true}) then return false end
    local party = windower.ffxi.get_party()
    if not party then return false end
    local who
    for i = 1, 5 do
        local m = party['p' .. i]
        if settings['heal' .. i] and m and m.name and m.hp and m.hpp and m.hpp > 0 and m.hpp < (settings.heal_hpp or 70)
            and m.mob and dist(m.mob) <= 20 and (not who or m.hpp < who.hpp) then
            who = {slot = i, hpp = m.hpp, missing = m.hp / (m.hpp / 100) - m.hp, name = m.name}
        end
    end
    if not who then return false end
    local env = core.spell_env(player)
    if not env then return false end
    for _, t in ipairs(HEAL_TIERS) do
        local sp = SPELL[t.name]
        if sp and who.missing >= t.min_missing and can_cast(env, player, sp) then
            core.cast_spell(sp, '<p' .. who.slot .. '>', nil, ('Cast %s on %s (%d%%)'):format(sp.en, who.name, who.hpp))
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Magic burst: done by the shared engine (mb.lua, //hunter mb). SCH bursts as main job only, with the biggest
-- Fire / Blizzard / Aero / Stone / Thunder / Water tier you can cast (up to //hunter mbtier).
--------------------------------------------------------------------------
core.mb.register('SCH', {main_only = true, pick = core.mb.nuke_picker{name = core.mb.standard_names, top = 5}})

--------------------------------------------------------------------------
-- Hooks called by the core
--------------------------------------------------------------------------
function mod.first(player, mob, buffs, now)
    return try_cure(player, buffs, now) or try_party_heal(player, buffs, now) or try_abilities(player, buffs, now) or try_helix(player, mob, buffs, now)
end

function mod.gap(player, mob, buffs, now)
    return try_buffs(player, buffs, now)
end

function mod.idle(player, mob, buffs, now)
    return try_cure(player, buffs, now) or try_party_heal(player, buffs, now) or try_abilities(player, buffs, now) or try_buffs(player, buffs, now)
end

-- A cast of ours finished: note buffs, and when a Helix landed (a resist is tried again soon)
function mod.on_cast_finish(id, act, data, now)
    local sp = res.spells[id]
    if sp then buff_cast_at[sp.en] = now end
    if data and data.helix_for then
        local resisted = false
        for _, tg in ipairs(act and act.targets or {}) do
            for _, a in ipairs(tg.actions or {}) do
                if RESISTED[a.message] then resisted = true end
            end
        end
        local t = tonumber(settings.helix_time) or 90
        helix_at[data.helix_for] = resisted and (now - t + 10) or now
        if resisted then chat('Helix resisted - trying again in a few seconds') end
    end
    return nil
end

function mod.reset()
    helix_at = {}
    sub_wait_until = 0
    arts_wait_until, arts_tries = 0, 0
end

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------
local function flag(key, label, args)
    if args[2] == 'on' then settings[key] = true
    elseif args[2] == 'off' then settings[key] = false
    elseif args[2] == nil then settings[key] = not settings[key]
    else chat('Usage: ' .. label .. ' [on|off]') return end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

local function number_setting(key, text, lo, hi, usage, label)
    local n = tonumber(text)
    if n and n >= lo and n <= hi then
        settings[key] = n
        settings:save()
    elseif text ~= nil then
        chat('Usage: ' .. usage)
        return
    end
    chat(label:format(settings[key]))
end

function mod.command(cmd, args)
    if cmd == 'arts' then
        local a = args[2]
        if a == 'light' or a == 'dark' or a == 'off' then
            settings.arts = a
            settings:save()
            arts_wait_until, arts_tries = 0, 0
        elseif a ~= nil then
            chat('Usage: arts light|dark|off')
            return true
        end
        chat('Arts: ' .. settings.arts)
    elseif cmd == 'schbuffs' then flag('buffs', 'SCH buffs (Regen, Protect, Shell, Stoneskin, Aquaveil)', args)
    elseif cmd == 'schbuff' then
        local which = args[2]
        local known = false
        for _, b in ipairs(BUFF_SPELLS) do if b.key == which then known = true end end
        if not known then
            chat('Usage: schbuff regen|protect|shell|stoneskin|aquaveil [on|off]')
            return true
        end
        flag(which, which, {args[1], args[3]})
    elseif cmd == 'sublimation' then flag('sublimation', 'Sublimation', args)
    elseif cmd == 'subhpp' then
        number_setting('sub_hpp', args[2], 51, 100, 'subhpp <percent 51-100>', 'Sublimation is started when HP is at least %d%%')
    elseif cmd == 'submpp' then
        number_setting('sub_mpp', args[2], 5, 100, 'submpp <percent>', 'Stored Sublimation MP is taken when MP is under %d%%')
    elseif cmd == 'helix' then
        local a = args[2] and args[2]:lower()
        if a == 'off' then
            settings.helix = 'off'
            settings:save()
        elseif a and EL_ALIAS[a] then
            settings.helix = EL_ALIAS[a]
            settings:save()
        elseif a ~= nil then
            chat('Usage: helix fire|ice|wind|earth|thunder|water|light|dark|off')
            return true
        end
        chat('Helix: ' .. (HELIX[settings.helix] or 'off'))
    elseif cmd == 'helixtime' then
        number_setting('helix_time', args[2], 20, 300, 'helixtime <seconds 20-300>', 'The Helix is cast again %d seconds after the last one on the same target')
    elseif cmd == 'schcure' then flag('cure', 'SCH cure', args)
    elseif cmd == 'schheal' then
        local vals = {}
        for i = 2, #args do
            if args[i] == '1' or args[i] == '0' then vals[#vals + 1] = (args[i] == '1')
            elseif args[i] == 'on' then settings.heal = true
            elseif args[i] == 'off' then settings.heal = false
            else chat('Usage: schheal [on|off] | schheal [0|1] x5   slots p1 to p5') return true end
        end
        if #vals == 0 and args[2] == nil then settings.heal = not settings.heal end
        if #vals > 0 then
            if #vals ~= 5 then chat('Usage: schheal [0|1] x5   slots p1 to p5') return true end
            for i, v in ipairs(vals) do settings['heal' .. i] = v end
        end
        settings:save()
        local shown = {}
        for i = 1, 5 do shown[#shown + 1] = settings['heal' .. i] and '1' or '0' end
        chat(('SCH party heal: %s (slots p1-p5: %s)'):format(settings.heal and 'on' or 'off', table.concat(shown, ' ')))
    elseif cmd == 'schhealhpp' then
        number_setting('heal_hpp', args[2], 10, 95, 'schhealhpp <10-95>', 'SCH heals party members under %d%% HP')
    elseif cmd == 'schcurehpp' then
        local a, b = tonumber(args[2]), tonumber(args[3])
        if a and a >= 10 and a <= 95 and (b == nil or (b >= 5 and b < a)) then
            settings.cure_hpp = a
            if b then settings.cure_big_hpp = b end
            if settings.cure_big_hpp >= a then settings.cure_big_hpp = math.max(5, a - 25) end
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: schcurehpp <start %> [<strongest tier under %>]   e.g. schcurehpp 75 50')
            return true
        end
        chat(('Cure under %d%% HP (low tier), strongest tier under %d%%'):format(settings.cure_hpp, settings.cure_big_hpp))
    else return false end
    return true
end

function mod.show(say, onoff)
    say(('SCH: arts %s   buffs %s (Regen %s, Protect %s, Shell %s, Stoneskin %s, Aquaveil %s)'):format(
        settings.arts, onoff(settings.buffs), onoff(settings.regen), onoff(settings.protect), onoff(settings.shell),
        onoff(settings.stoneskin), onoff(settings.aquaveil)))
    say(('SCH Sublimation %s (start at HP %d%%+, take MP under %d%%)   Helix %s (every %ds)'):format(
        onoff(settings.sublimation), settings.sub_hpp or 70, settings.sub_mpp or 70,
        HELIX[settings.helix] or 'off', tonumber(settings.helix_time) or 90))
    say(('SCH cure %s (under %d%%, strongest under %d%%)   magic burst: see //hunter mb'):format(
        onoff(settings.cure), settings.cure_hpp or 75, settings.cure_big_hpp or 50))
    local t = {}
    for i = 1, 5 do t[#t + 1] = settings['heal' .. i] and '1' or '0' end
    say(('SCH party heal %s (under %d%% HP, slots p1-p5: %s)'):format(onoff(settings.heal), settings.heal_hpp or 70, table.concat(t, ' ')))
end

mod.help = {
    '//hunter arts light|dark|off   SCH: keep Light Arts or Dark Arts on (default dark)',
    '//hunter schbuffs [on|off]   SCH: keep Regen, Protect, Shell, Stoneskin and Aquaveil up',
    '//hunter schbuff regen|protect|shell|stoneskin|aquaveil [on|off]   SCH: pick which of those',
    '//hunter sublimation [on|off]   SCH: start Sublimation, take the MP when it is charged and MP is low',
    '//hunter subhpp <percent>  /  //hunter submpp <percent>   SCH: start at this HP% or more (70), take MP under this % (70)',
    '//hunter helix <element|off>   SCH: keep this Helix on the target (fire ice wind earth thunder water light dark)',
    '//hunter helixtime <seconds>   SCH: how long before the Helix is cast again on the same target (90)',
    '//hunter schcure [on|off]   SCH: cure yourself;  //hunter schcurehpp <start %> [<strongest tier under %>]',
    '//hunter schheal [on|off]   SCH: heal party members;  //hunter schheal [0|1 x5]  which slots (p1 to p5)',
    '//hunter schhealhpp <percent>   SCH: heal party members under this HP % (default 70)',
}

return mod
