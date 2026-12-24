-- PUP module for hunter. Loaded when PUP is your main or sub job.
-- Deploy: once you are engaged with the hunted monster, send the automaton at it.
local core = ...
local config = core.config
local chat = core.chat

local defaults = {
    deploy = true,        -- send the automaton at the target once you are engaged (//hunter deploy)
    repair = true,        -- use Repair when the automaton's HP is low (//hunter repair)
    repair_hp = 50,       -- ...below this HP percent (//hunter repair <percent>)
    activate = true,      -- call the automaton back out with Activate when it is gone (//hunter activate)
    cooldown = true,      -- use Cooldown when the automaton is overloaded (//hunter cooldown)
    maneuver = '',        -- elemental maneuver to keep using, e.g. 'Fire Maneuver' ('' = off) (//hunter maneuver)
    maneuver_interval = 180,  -- seconds between uses (//hunter maneuverinterval)
}
local settings = config.load('data/PUP.xml', defaults)
local mod = {settings = settings}

local RETRY = 6    -- seconds before Deploy is tried again on the same monster (if the automaton still is not fighting)
local MAX_TRIES = 3
local tried = {n = 0, last = 0}   -- tries for the fight in progress
local fight_id, last_seen = nil, 0

local MANEUVERS = {}
for _, el in ipairs({'Fire', 'Ice', 'Wind', 'Earth', 'Thunder', 'Water', 'Light', 'Dark'}) do
    MANEUVERS[#MANEUVERS + 1] = el .. ' Maneuver'
end
core.register_ja_names({'Repair', 'Activate', 'Cooldown'})
core.register_buff_names({'Overload'})
core.register_ja_names(MANEUVERS)

-- Repair needs an Automaton Oil (any of the four) equipped in the ammo slot
-- (the game's short name for the better oils is "Automat. Oil +2", the long one "Automaton Oil +2": accept both)
local function ammo_name()
    local eq = windower.ffxi.get_items('equipment')
    if not eq or not eq.ammo or eq.ammo == 0 then return nil end
    local it = windower.ffxi.get_items(eq.ammo_bag, eq.ammo)
    local def = it and it.id and core.res.items[it.id]
    return def and (def.enl or def.en), def and def.en
end
local function oil_equipped()
    local long, short = ammo_name()
    for _, n in ipairs({long or '', short or ''}) do
        if n:lower():find('^automat%S*%s+oil') then return true end
    end
    return false
end

-- Activate: the automaton is gone (killed, or not out yet) and Activate is ready. The automaton must be missing
-- for a few seconds first, so a zone change or a loading moment does not look like a death.
local gone_since = nil
local last_activate = 0
local function activate_due(player, now)
    if not settings.activate then return false end
    if windower.ffxi.get_mob_by_target('pet') then gone_since = nil return false end
    gone_since = gone_since or now
    if now - gone_since < 3 or now - last_activate < 8 then return false end
    if (player.vitals and player.vitals.hp or 1) <= 0 then return false end
    return true
end

local no_oil_said = 0
local last_maneuver, maneuver_sent, pet_missing = -1e9, nil, nil
mod.ja = {
    {name = 'Activate', tgt = '<me>',
        need = function(c) return activate_due(c.player, c.now) end,
        after = function(c) last_activate = c.now chat('Activate (automaton is gone)') end},
    -- Cooldown removes Overload (and halves the burden). Overload wipes the maneuvers, so the timer is cleared and
    -- the maneuver is used again afterwards.
    {name = 'Cooldown', tgt = '<me>',
        need = function(c)
            return settings.cooldown and core.BUFF.Overload and c.buffs and c.buffs[core.BUFF.Overload] and true or false
        end,
        after = function(c) last_maneuver, maneuver_sent = -1e9, nil chat('Cooldown (automaton is overloaded)') end},
    {name = 'Repair', tgt = '<me>',
        need = function(c)
            if not settings.repair then return false end
            local pet = windower.ffxi.get_mob_by_target('pet')
            if not pet or not pet.hpp or pet.hpp <= 0 or pet.hpp >= settings.repair_hp then return false end
            if not oil_equipped() then
                if c.now - no_oil_said > 60 then
                    no_oil_said = c.now
                    chat('Automaton is at ' .. pet.hpp .. '% but no Automaton Oil is equipped in the ammo slot for Repair')
                end
                return false
            end
            return true
        end},
}

local function pet_mob()
    local p = windower.ffxi.get_mob_by_target('pet')
    if p and p.hpp and p.hpp > 0 then return p end
end

-- Maneuver: used every maneuver_interval seconds while the automaton is out and we are fighting. The game's recast
-- (shared by all maneuvers, 10 s) starting is what counts as "it worked"; if it does not start, it is tried again.
-- When the automaton disappears for a few seconds its maneuvers are gone, so the timer is cleared and the maneuver
-- is used again as soon as the automaton is back.
local function track_pet(now)
    if pet_mob() then pet_missing = nil return true end
    pet_missing = pet_missing or now
    if now - pet_missing >= 3 then last_maneuver, maneuver_sent = -1e9, nil end
    return false
end
local function maneuver_due(name, c)
    if settings.maneuver ~= name then return false end
    if c.buffs and core.BUFF.Overload and c.buffs[core.BUFF.Overload] then return false end   -- maneuvers cannot be used while overloaded
    if not track_pet(c.now) then return false end
    if maneuver_sent then
        local rc = windower.ffxi.get_ability_recasts()
        local id = core.RC[name]
        if rc and id and rc[id] and rc[id] > 0 then          -- the game started the recast: it worked
            last_maneuver, maneuver_sent = maneuver_sent, nil
        elseif c.now - maneuver_sent >= 15 then
            maneuver_sent = nil                              -- nothing happened: allow another try
        else
            return false
        end
    end
    return c.now - last_maneuver >= (tonumber(settings.maneuver_interval) or 180)
end
for _, name in ipairs(MANEUVERS) do
    mod.ja[#mod.ja + 1] = {name = name, tgt = '<me>',
        need = function(c) return maneuver_due(name, c) end,
        after = function(c) maneuver_sent = c.now chat(name) end}
end

-- Runs every tick while we are fighting the hunt target
function mod.first(player, mob, buffs, now)
    if not settings.deploy or not mob or player.status ~= 1 then return false end
    if core.cast_busy(now) then return false end
    local pet = pet_mob()
    if not pet then return false end                 -- no automaton out
    if pet.status == 1 then return false end        -- already fighting
    -- A new fight: another monster, or this module was not called for a few seconds (the last fight ended).
    -- Monster ids are reused when a monster respawns, so the id alone cannot tell fights apart.
    if mob.id ~= fight_id or now - last_seen > 5 then
        fight_id = mob.id
        tried = {n = 0, last = 0}
    end
    last_seen = now
    local t = tried
    if t.n >= MAX_TRIES or now - t.last < RETRY then return false end
    t.n = t.n + 1
    t.last = now
    core.game_cmd('/pet "Deploy" <t>')
    core.set_last_ja(now)
    chat('Deploy on ' .. tostring(mob.name))
    return true
end

-- Between fights
function mod.idle(player, mob, buffs, now)
    track_pet(now)
    if not activate_due(player, now) then return false end
    local rc = windower.ffxi.get_ability_recasts()
    if not (rc and core.RC['Activate'] and rc[core.RC['Activate']] == 0) then return false end
    last_activate = now
    core.game_cmd('/ja "Activate" <me>')
    core.set_last_ja(now)
    chat('Activate (automaton is gone)')
    return true
end

function mod.reset()
    tried = {n = 0, last = 0}
    fight_id, last_seen = nil, 0
    maneuver_sent = nil
end

function mod.command(cmd, args)
    if cmd == 'activate' then
        if args[2] == 'on' then settings.activate = true
        elseif args[2] == 'off' then settings.activate = false
        else settings.activate = not settings.activate end
        settings:save()
        chat('PUP Activate when the automaton is gone: ' .. (settings.activate and 'on' or 'off'))
        return true
    end
    if cmd == 'cooldown' then
        if args[2] == 'on' then settings.cooldown = true
        elseif args[2] == 'off' then settings.cooldown = false
        else settings.cooldown = not settings.cooldown end
        settings:save()
        chat('PUP Cooldown when the automaton is overloaded: ' .. (settings.cooldown and 'on' or 'off'))
        return true
    end
    if cmd == 'maneuver' then
        local a = args[2] and table.concat(args, ' ', 2):lower()
        if a == 'off' or a == 'none' then
            settings.maneuver = ''
        elseif a then
            a = a:gsub('%s*maneuver$', '')
            local found
            for _, n in ipairs(MANEUVERS) do
                if n:lower() == a .. ' maneuver' then found = n end
            end
            if not found then
                chat('Usage: maneuver <fire|ice|wind|earth|thunder|water|light|dark|off>')
                return true
            end
            settings.maneuver = found
            last_maneuver, maneuver_sent = -1e9, nil
        end
        settings:save()
        chat(('PUP maneuver: %s every %ss'):format(settings.maneuver ~= '' and settings.maneuver or 'off',
            tostring(settings.maneuver_interval)))
        return true
    end
    if cmd == 'maneuverinterval' then
        local n = tonumber(args[2])
        if not n or n < 15 then chat('Usage: maneuverinterval <seconds>  (at least 15; now ' .. tostring(settings.maneuver_interval) .. ')') return true end
        settings.maneuver_interval = math.floor(n)
        settings:save()
        chat('Maneuver repeats every ' .. settings.maneuver_interval .. ' seconds')
        return true
    end
    if cmd == 'repair' and args[2] == 'check' then
        local pet = windower.ffxi.get_mob_by_target('pet')
        local long, short = ammo_name()
        chat(('Repair check: automaton %s; ammo slot: %s; oil %s; setting %s below %d%%'):format(
            pet and (pet.hpp .. '% HP') or 'not out', long and (long .. ' / ' .. tostring(short)) or 'empty',
            oil_equipped() and 'detected' or 'NOT detected', settings.repair and 'on' or 'off', settings.repair_hp))
        return true
    end
    if cmd == 'repair' then
        local n = tonumber(args[2])
        if n then
            settings.repair_hp = math.max(1, math.min(99, math.floor(n)))
            settings.repair = true
        elseif args[2] == 'on' then settings.repair = true
        elseif args[2] == 'off' then settings.repair = false
        else settings.repair = not settings.repair end
        settings:save()
        chat('PUP Repair: ' .. (settings.repair and ('on, below ' .. settings.repair_hp .. '% automaton HP') or 'off'))
        return true
    end
    if cmd == 'deploy' then
        if args[2] == 'on' then settings.deploy = true
        elseif args[2] == 'off' then settings.deploy = false
        else settings.deploy = not settings.deploy end
        settings:save()
        chat('PUP Deploy on engage: ' .. (settings.deploy and 'on' or 'off'))
        return true
    end
    return false
end

function mod.show(say, onoff)
    say('PUP Deploy on engage: ' .. onoff(settings.deploy) .. '   Repair: ' .. onoff(settings.repair)
        .. ' (below ' .. settings.repair_hp .. '%)   Activate: ' .. onoff(settings.activate)
        .. '   Cooldown: ' .. onoff(settings.cooldown) .. '   Maneuver: ' .. (settings.maneuver ~= '' and (settings.maneuver .. ' every ' .. settings.maneuver_interval .. 's') or 'off'))
end

mod.help = {
    '//hunter deploy [on|off]   PUP: send the automaton at the target once you are engaged',
    '//hunter activate [on|off]   PUP: call the automaton back out with Activate when it is gone (if Activate is ready)',
    '//hunter cooldown [on|off]   PUP: use Cooldown when the automaton is overloaded (if it is ready)',
    '//hunter maneuver <fire|ice|wind|earth|thunder|water|light|dark|off>   PUP: use this maneuver every 3 minutes while the automaton is out',
    '//hunter maneuverinterval <seconds>   PUP: how often the maneuver is used (default 180)',
    '//hunter repair [on|off|<percent>|check]   PUP: Repair when the automaton is below this HP percent (default 50); needs Automaton Oil equipped in ammo',
}

return mod
