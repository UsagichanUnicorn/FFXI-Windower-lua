-- WHM module for hunter (skeleton - tweak once you start playing it). Loaded when WHM is your main
-- or sub job.
--
-- What it does:
--   Heals   the party member with the lowest HP % under the heal threshold, choosing a Cure tier by
--           how much HP they are missing. Works while you are being hit.
--   Buffs   self-buffs kept up (Aquaveil, Stoneskin, Protect V, Shell V, Regen IV)
--   Afflatus Solace kept up
-- Ideas for later: status removal (Paralyna, Silena, Esuna), Haste on party, Cursna, Raise,
-- Divine Seal / Benediction, Curaga when several members are low, a "do not heal trusts" option.
local core = ...
local config, res = core.config, core.res
local chat, dist = core.chat, core.dist

local defaults = {
    heal = true,
    heal_hpp = 70,        -- heal members under this HP %
    whm_buffs = true,
    solace = true,
}
for i = 0, 5 do defaults['heal' .. i] = true end   -- p0 is you
local settings = config.load('data/WHM.xml', defaults)
local mod = {settings = settings, priority = 5}   -- healing comes before other jobs' idle actions

-- Cure tiers, strongest first. min_missing is the HP a member must be missing before that tier is
-- worth using. The numbers are rough guesses: tune them to your Cure potency.
local CURE_TIERS = {
    {name = 'Cure VI',  min_missing = 1100},
    {name = 'Cure V',   min_missing = 800},
    {name = 'Cure IV',  min_missing = 500},
    {name = 'Cure III', min_missing = 250},
    {name = 'Cure II',  min_missing = 100},
    {name = 'Cure',     min_missing = 0},
}
local SELF_BUFFS = {'Aquaveil', 'Stoneskin', 'Protect V', 'Shell V', 'Regen IV'}
local BUFF_NAME = {['Aquaveil'] = 'Aquaveil', ['Stoneskin'] = 'Stoneskin', ['Protect V'] = 'Protect',
    ['Shell V'] = 'Shell', ['Regen IV'] = 'Regen'}

core.register_ja_names({'Afflatus Solace'})
core.register_buff_names({'Aquaveil', 'Stoneskin', 'Protect', 'Shell', 'Regen', 'Afflatus Solace'})
local BUFF = core.BUFF

local SPELL = {}
pcall(function()
    local wanted = {}
    for _, t in ipairs(CURE_TIERS) do wanted[t.name] = true end
    for _, n in ipairs(SELF_BUFFS) do wanted[n] = true end
    for _, v in pairs(res.spells) do
        if v.en and wanted[v.en] then SPELL[v.en] = v end
    end
    for name in pairs(wanted) do
        if not SPELL[name] then print('hunter WHM: spell not found in resources: ' .. name) end
    end
end)

-- Members to heal, lowest HP % first. Each is {slot=, hpp=, missing=, target=}.
local function heal_candidates(player)
    local party = windower.ffxi.get_party()
    if not party then return {} end
    local list = {}
    for i = 0, 5 do
        local m = party['p' .. i]
        if settings['heal' .. i] and m and m.name and m.hp and m.hpp and m.hpp > 0 and m.hpp < (settings.heal_hpp or 70) then
            local ok = (i == 0) or (m.mob and dist(m.mob) <= 20)
            if ok then
                local max = m.hp / (m.hpp / 100)
                list[#list + 1] = {slot = i, hpp = m.hpp, missing = max - m.hp, target = (i == 0) and '<me>' or ('<p' .. i .. '>'), name = m.name}
            end
        end
    end
    table.sort(list, function(a, b) return a.hpp < b.hpp end)
    return list
end

local function try_heal(player, buffs, now)
    if not settings.heal or not core.cast_ok(player, buffs, now, 'WHM', {urgent = true}) then return false end
    local list = heal_candidates(player)
    if #list == 0 then return false end
    local env = core.spell_env(player)
    if not env then return false end
    local who = list[1]
    -- strongest tier that fits the missing HP and that we can cast right now
    for _, t in ipairs(CURE_TIERS) do
        local sp = SPELL[t.name]
        if sp and who.missing >= t.min_missing and core.usable(env, player, sp) then
            core.cast_spell(sp, who.target, nil, ('Cast %s on %s (%d%%)'):format(sp.en, who.name, who.hpp))
            return true
        end
    end
    return false
end

local function try_buffs(player, buffs, now)
    if not core.cast_ok(player, buffs, now, 'WHM') then return false end
    if settings.solace and BUFF['Afflatus Solace'] and not buffs[BUFF['Afflatus Solace']] and player.main_job == 'WHM' then   -- Afflatus Solace only works with WHM as the main job
        local ar = windower.ffxi.get_ability_recasts()
        local rid = core.RC['Afflatus Solace']
        if ar and rid and ar[rid] == 0 then
            core.game_cmd('/ja "Afflatus Solace" <me>')
            core.set_last_ja(now)
            chat('Afflatus Solace')
            return true
        end
    end
    if not settings.whm_buffs then return false end
    local env
    for _, name in ipairs(SELF_BUFFS) do
        local sp, bid = SPELL[name], BUFF[BUFF_NAME[name]]
        if sp and bid and not buffs[bid] and now >= core.next_try(sp.id) then
            env = env or core.spell_env(player)
            if env and core.usable(env, player, sp) then
                core.cast_spell(sp, '<me>', nil, 'Cast ' .. sp.en)
                return true
            end
        end
    end
    return false
end

-- In melee, first priority: keep people alive
function mod.first(player, mob, buffs, now) return try_heal(player, buffs, now) end

-- Before a pull and between fights
function mod.idle(player, mob, buffs, now)
    return try_heal(player, buffs, now) or try_buffs(player, buffs, now)
end

-- In melee, in the gaps
function mod.gap(player, mob, buffs, now) return try_buffs(player, buffs, now) end

local function flag(key, label, args)
    if args[2] == 'on' then settings[key] = true
    elseif args[2] == 'off' then settings[key] = false
    elseif args[2] == nil then settings[key] = not settings[key]
    else chat('Usage: ' .. label .. ' [on|off]') return end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

function mod.command(cmd, args)
    if cmd == 'heal' and (args[2] == nil or args[2] == 'on' or args[2] == 'off') then
        flag('heal', 'WHM healing', args)
    elseif cmd == 'heal' and args[2] then
        -- //hunter heal 1 1 0 1 0 0 : which slots (p0 = you) get healed
        local vals = {}
        for i = 2, math.min(#args, 7) do
            local a = tostring(args[i])
            if a == '1' then vals[#vals + 1] = true
            elseif a == '0' then vals[#vals + 1] = false
            else chat('Usage: heal [on|off] | heal [0|1] x6   slots p0 (you) to p5') return true end
        end
        for i, v in ipairs(vals) do settings['heal' .. (i - 1)] = v end
        settings:save()
        local shown = {}
        for i = 0, 5 do shown[#shown + 1] = settings['heal' .. i] and '1' or '0' end
        chat('Healing slots p0-p5: ' .. table.concat(shown, ' '))
    elseif cmd == 'healhpp' then
        local n = tonumber(args[2])
        if n and n >= 10 and n <= 95 then
            settings.heal_hpp = n
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: healhpp <10-95>')
            return true
        end
        chat('Heal members under ' .. tostring(settings.heal_hpp or 70) .. '% HP')
    elseif cmd == 'whmbuffs' then flag('whm_buffs', 'WHM self-buffs', args)
    elseif cmd == 'solace' then flag('solace', 'Afflatus Solace', args)
    else return false end
    return true
end

function mod.show(say, onoff)
    local t = {}
    for i = 0, 5 do t[#t + 1] = settings['heal' .. i] and '1' or '0' end
    say(('WHM: healing %s (under %d%% HP, slots p0-p5: %s)   self-buffs %s   Afflatus Solace %s'):format(
        onoff(settings.heal), settings.heal_hpp or 70, table.concat(t, ' '),
        onoff(settings.whm_buffs), onoff(settings.solace)))
end

mod.help = {
    '//hunter heal [on|off]   WHM: heal party members under the threshold',
    '//hunter heal [0|1 x6]   WHM: which party slots get healed (p0 = you)',
    '//hunter healhpp <percent>   WHM: heal members under this HP % (default 70)',
    '//hunter whmbuffs [on|off]   WHM: keep self-buffs up',
    '//hunter solace [on|off]   WHM: keep Afflatus Solace up',
}

return mod
