_addon.name = 'mbhelper'
_addon.author = 'UsagichanUnicorn'
_addon.version = '1.0'
_addon.commands = {'mbhelper', 'mbh'}

-- Magic Burst helper. When a skillchain lands on the monster you have targeted, it casts a nuke of
-- a matching element. This is the magic burst piece of hunter, on its own: it does not move,
-- target, melee or buff. Works for any job that knows the spells (RDM, BLM, SCH, GEO...).
--
-- Do not run it together with hunter's own magic burst (//hunter mb off) or both will cast.

require('chat')
local config = require('config')
local res = require('resources')

--------------------------------------------------------------------------
-- Settings (data/settings.xml)
--------------------------------------------------------------------------
local defaults = {
    enabled = true,
    tier = 4,          -- spell tier: 3, 4 or 5
    delay = 1.5,       -- seconds to wait after a skillchain forms before bursting
    undead = false,    -- Light / Radiance bursts with fire first instead of thunder (for undead)
    retry = true,      -- send the cast once more if the game never started it (turn off once the delay is tuned)
}
local settings = config.load(defaults)

--------------------------------------------------------------------------
-- Tables
--------------------------------------------------------------------------
local TIER_NAMES = {fire = 'Fire', ice = 'Blizzard', wind = 'Aero',
                    earth = 'Stone', thunder = 'Thunder', water = 'Water'}
local TIER_SPELLS = {[3] = {}, [4] = {}, [5] = {}}   -- [tier][element] = spell resource
do
    local by = {}
    for _, v in pairs(res.spells) do
        if v.en then by[v.en] = v end
    end
    for el, base in pairs(TIER_NAMES) do
        for tier, numeral in pairs({[3] = ' III', [4] = ' IV', [5] = ' V'}) do
            TIER_SPELLS[tier][el] = by[base .. numeral]
        end
    end
end

-- Elements that burst each skillchain (light and dark have no Tier V, so they are left out)
local BURST = {
    Light = {'fire', 'wind', 'thunder'}, Radiance = {'fire', 'wind', 'thunder'},
    Darkness = {'ice', 'earth', 'water'}, Umbra = {'ice', 'earth', 'water'},
    Gravitation = {'earth'}, Fragmentation = {'wind', 'thunder'}, Distortion = {'ice', 'water'},
    Fusion = {'fire'}, Liquefaction = {'fire'}, Induration = {'ice'}, Reverberation = {'water'},
    Scission = {'earth'}, Detonation = {'wind'}, Impaction = {'thunder'},
}
local MB_ORDER = {'thunder', 'fire', 'ice', 'wind', 'earth', 'water'}   -- which element first when several fit
local MB_ORDER_UNDEAD = {'fire', 'thunder', 'ice', 'wind', 'earth', 'water'}
local SC_NAMES = {'Radiance', 'Umbra', 'Light', 'Darkness', 'Fusion', 'Fragmentation', 'Distortion',
    'Gravitation', 'Compression', 'Liquefaction', 'Induration', 'Reverberation', 'Transfixion',
    'Scission', 'Detonation', 'Impaction'}

local START_WITHIN = 5          -- seconds after the chain forms that we may still start a cast
local CAST_START_TIMEOUT = 2.0  -- the game should confirm a cast started within this long
local MAX_TRIES = 2             -- a cast the game never started is sent once more (2 sends in all)
local RETRY_WITHIN = 5          -- ...as long as the chain is no older than this many seconds
local AFTER_ACT = 2.0           -- wait this long after our own weaponskill / ability (the animation eats commands)
local CAST_PAD = 1.0            -- extra wait on top of the spell's cast time
local CAST_GAP = 1.0            -- minimum seconds between the end of one cast and the next
local RANGE = 20                -- yalms; the nuke is not sent from further away
local SILENCE, DISABLED = 6, {[2] = true, [7] = true, [10] = true, [19] = true, [28] = true}   -- sleep, petrify, stun, sleep II, terror

--------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------
local my_id = nil
local pending = nil            -- {prop=, at=, mob=}: a skillchain on a monster that we may burst
local debug_on = false
local cast_pending = nil       -- {id=, at=, chain=}: spell sent, waiting for the game to confirm it started
local casting_until = 0
local last_cast_end = 0
local last_act = 0             -- our last weaponskill / ability
local cast_sent_at = 0
local last_sent = nil          -- {at=, missed=}: the latest cast we sent, kept so a late confirmation can be spotted

local function say(msg)
    windower.add_to_chat(207, 'mbhelper: ' .. msg)
end

local function dbg(msg)
    if not debug_on then return end
    say('[debug] ' .. msg)
    pcall(function()
        local f = io.open(windower.addon_path .. 'mb_debug.log', 'a')
        if f then f:write(os.date('%H:%M:%S ') .. msg .. '\n') f:close() end
    end)
end

local function onoff(v) return v and 'on' or 'off' end

local function tier_now()
    local t = tonumber(settings.tier)
    if t ~= 3 and t ~= 5 then t = 4 end
    return t
end

--------------------------------------------------------------------------
-- Skillchain detection
--------------------------------------------------------------------------
local function sc_name_from(text)
    for _, n in ipairs(SC_NAMES) do
        if text:find(n, 1, true) then return n end
    end
end

local function note_chain(prop, mob_id)
    local now = os.clock()
    if pending and pending.mob == mob_id and now - pending.at < 1.5 then return end   -- already noted
    pending = {prop = prop, at = now, mob = mob_id, tries = 0}
    say('Skillchain: ' .. prop)
    dbg('chain ' .. prop .. ' on mob ' .. tostring(mob_id))
end

-- True when the chain landed on the monster we currently have targeted. This filter runs when the
-- chain is detected, so chains on any other monster are ignored without a message.
local function is_my_target(mob_id)
    local t = windower.ffxi.get_mob_by_target('t')
    local ok = t ~= nil and t.id == mob_id
    if not ok then
        local m = windower.ffxi.get_mob_by_id(mob_id)
        dbg(('chain on %s (id %s) ignored: your target is %s (id %s)'):format(
            m and m.name or '?', tostring(mob_id), t and t.name or 'nothing', t and tostring(t.id) or '-'))
    end
    return ok
end

local function on_action(act)
    if not act or not act.targets then return end
    if not my_id then
        local p = windower.ffxi.get_player()
        my_id = p and p.id
        if not my_id then return end
    end

    if act.actor_id == my_id then
        if act.category == 8 or act.category == 4 then
            local ago = last_sent and (os.clock() - last_sent.at) or nil
            dbg(('own action: category %d param %s%s'):format(act.category, tostring(act.param),
                ago and (' (%.2fs after we sent the cast)'):format(ago) or ''))
            -- The game confirmed a cast we had already given up on
            if last_sent and last_sent.missed and not cast_pending and ago < 10
                and ((act.category == 8 and act.param == 24931) or act.category == 4) then
                last_sent.missed = false
                say(('the burst did go off after all - the game confirmed it %.1fs after we sent it'):format(ago))
            end
        end
        if act.category == 8 then
            if act.param == 24931 then           -- our cast began
                if cast_pending then
                    local sp = res.spells[cast_pending.id]
                    casting_until = os.clock() + ((sp and sp.cast_time) or 4) + CAST_PAD
                    cast_pending = nil
                end
            elseif act.param == 28787 then       -- interrupted
                local id = cast_pending and cast_pending.id
                cast_pending, casting_until, last_cast_end = nil, 0, os.clock()
                if id then say('burst interrupted - missed') end
            end
        elseif act.category == 4 then            -- finished
            cast_pending, casting_until, last_cast_end = nil, 0, os.clock()
        elseif act.category == 3 or act.category == 6 or act.category == 7 then
            last_act = os.clock()
        end
    end

    -- Any skillchain landing on a monster, whoever closed it
    if not settings.enabled then return end
    for _, tg in ipairs(act.targets) do
        for _, a in ipairs(tg.actions or {}) do
            local m = a.add_effect_message
            if m and m ~= 0 and ((m >= 288 and m <= 301) or (m >= 385 and m <= 398)) then
                local text = res.action_messages[m] and res.action_messages[m].en or ''
                local n = sc_name_from(text)
                dbg(('skillchain-range message %d (%s) category %s actor %s param %s -> %s'):format(
                    m, text:gsub('[%c]', ''):sub(1, 60), tostring(act.category), tostring(act.actor_id),
                    tostring(act.param), tostring(n)))
                if n then
                    if is_my_target(tg.id) then
                        note_chain(n, tg.id)
                    else
                        dbg('ignored: not the monster we have targeted')
                    end
                    return
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- Casting
--------------------------------------------------------------------------
local function busy(now)
    return now < casting_until or cast_pending ~= nil
end

-- The game never confirmed the cast we sent (the command was dropped, e.g. during an animation):
-- send it again while the chain is still fresh. Runs every tick, not only when a chain is pending.
local function check_start(now)
    if not (cast_pending and now - cast_pending.at > CAST_START_TIMEOUT) then return end
    local c = cast_pending
    cast_pending, casting_until = nil, 0
    local chain = c.chain
    if chain and chain.tries < MAX_TRIES and now - chain.at <= RETRY_WITHIN and settings.enabled and settings.retry then
        say('burst did not start - trying once more')
        pending = chain
    else
        last_cast_end = now
        if last_sent then last_sent.missed = true end
        say('burst did not start - missed')
    end
end

local function try_burst(now)
    local player = windower.ffxi.get_player()
    if not player or not player.vitals then return end

    check_start(now)
    local p = pending
    if not p then return end
    if not settings.enabled then
        pending = nil
        return
    end
    if now - p.at > ((p.tries or 0) > 0 and RETRY_WITHIN or START_WITHIN) then
        pending = nil
        if (p.tries or 0) == 0 then say(('missed %s burst: %s'):format(p.prop, p.why or 'too late')) end
        return
    end
    -- The chain (or something else) may already have killed it
    local m = windower.ffxi.get_mob_by_id(p.mob)
    if not m or (m.hpp or 0) <= 0 or m.status == 2 or m.status == 3 then
        pending = nil
        say(('%s burst skipped: the target is dead'):format(p.prop))
        return
    end
    if now - p.at < (tonumber(settings.delay) or 1.5) then return end

    if busy(now) then p.why = 'still casting' dbg('waiting: casting') return end
    local buffs = {}
    for _, b in ipairs(player.buffs or {}) do buffs[b] = true end
    if buffs[SILENCE] then p.why = 'silenced' return end
    for b in pairs(DISABLED) do
        if buffs[b] then p.why = 'cannot act (asleep, stunned, terrored or petrified)' return end
    end
    if now - last_act < AFTER_ACT then p.why = 'busy with a weaponskill / ability' return end
    if (p.tries or 0) == 0 and now - last_cast_end < CAST_GAP then return end

    -- Still targeting the monster the chain landed on?
    local t = windower.ffxi.get_mob_by_target('t')
    if not t or t.id ~= p.mob then say(('%s burst skipped: you are no longer targeting it'):format(p.prop)) pending = nil return end
    if t.distance and math.sqrt(t.distance) > RANGE then
        say(('%s burst skipped: target is %.0f yalms away'):format(p.prop, math.sqrt(t.distance)))
        pending = nil
        return
    end

    local recasts = windower.ffxi.get_spell_recasts()
    local known = windower.ffxi.get_spells()
    if not recasts or not known then return end

    local tier = tier_now()
    local fits = {}
    for _, el in ipairs(BURST[p.prop] or {}) do fits[el] = true end
    -- No level check: the game's own known-spell list decides (Tier V is a job point spell)
    local order = (settings.undead and (p.prop == 'Light' or p.prop == 'Radiance')) and MB_ORDER_UNDEAD or MB_ORDER
    for _, el in ipairs(order) do
        local sp = fits[el] and TIER_SPELLS[tier][el]
        if sp and known[sp.id] and player.vitals.mp >= (sp.mp_cost or 0) and recasts[sp.recast_id] == 0 then
            pending = nil
            p.tries = (p.tries or 0) + 1
            windower.chat.input('/ma "' .. sp.en .. '" <t>')
            cast_pending = {id = sp.id, at = now, chain = p}
            last_sent = {at = now, missed = false}
            cast_sent_at = now
            say(('Burst %s with %s'):format(p.prop, sp.en))
            return
        end
    end
    local reasons = {}
    for _, el in ipairs(order) do
        local sp = fits[el] and TIER_SPELLS[tier][el]
        if sp then
            local r
            if not known[sp.id] then r = 'not known'
            elseif player.vitals.mp < (sp.mp_cost or 0) then r = ('not enough MP (%d/%d)'):format(player.vitals.mp, sp.mp_cost or 0)
            else r = ('on recast (%.0fs)'):format((recasts[sp.recast_id] or 0) / 100) end
            reasons[#reasons + 1] = sp.en .. ' ' .. r
        end
    end
    if #reasons == 0 then
        reasons[1] = ('no tier %d spell bursts %s'):format(tier, p.prop)
    end
    p.why = table.concat(reasons, ', ')
    dbg(p.why)
end

local last_tick = 0
windower.register_event('prerender', function()
    local now = os.clock()
    if now - last_tick < 0.2 then return end
    last_tick = now
    try_burst(now)
end)

windower.register_event('action', on_action)

windower.register_event('incoming text', function(original)
    if debug_on and original and os.clock() - cast_sent_at < 6 then
        dbg('game: ' .. original:gsub('[%c]', ''))
    end
end)

local function reset()
    pending, cast_pending, casting_until, last_cast_end = nil, nil, 0, 0
end
windower.register_event('zone change', reset)
windower.register_event('logout', function() reset() my_id = nil end)
windower.register_event('login', function() my_id = nil end)

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------
local function status()
    say(('magic burst %s   tier %d   delay %.1fs   retry %s   undead %s'):format(onoff(settings.enabled), tier_now(),
        tonumber(settings.delay) or 1.5, onoff(settings.retry), onoff(settings.undead)))
end

local function set_number(key, text, lo, hi, usage)
    local n = tonumber(text)
    if n and n >= lo and n <= hi then
        settings[key] = n
        settings:save()
        status()
    else
        say(usage)
    end
end

local HELP = {
    '//mbh [on|off]   turn the magic burst on or off',
    '//mbh tier <3|4|5>   spell tier (default 4)',
    '//mbh delay <seconds>   wait after a skillchain forms before bursting (default 1.5)',
    '//mbh retry [on|off]   send the cast once more if the game never started it (default on)',
    '//mbh undead [on|off]   Light / Radiance bursts with fire first instead of thunder (default off)',
    '//mbh status   show the settings',
    '//mbh debug   log what it sees and why it waits (writes mb_debug.log)',
}

windower.register_event('addon command', function(cmd, ...)
    local args = {...}
    cmd = (cmd or 'status'):lower()
    if cmd == 'on' or cmd == 'off' then
        settings.enabled = (cmd == 'on')
        settings:save()
        pending = nil
        say('Magic burst ' .. cmd)
    elseif cmd == 'toggle' then
        settings.enabled = not settings.enabled
        settings:save()
        pending = nil
        say('Magic burst ' .. onoff(settings.enabled))
    elseif cmd == 'tier' then
        local n = tonumber(args[1])
        if n == 3 or n == 4 or n == 5 then
            settings.tier = n
            settings:save()
            status()
        else
            say('Usage: tier <3|4|5>')
        end
    elseif cmd == 'undead' then
        local a = (args[1] or ''):lower()
        if a == 'on' then settings.undead = true
        elseif a == 'off' then settings.undead = false
        else settings.undead = not settings.undead end
        settings:save()
        status()
    elseif cmd == 'retry' then
        local a = (args[1] or ''):lower()
        if a == 'on' then settings.retry = true
        elseif a == 'off' then settings.retry = false
        else settings.retry = not settings.retry end
        settings:save()
        status()
    elseif cmd == 'delay' then
        set_number('delay', args[1], 0, 4, 'Usage: delay <seconds 0-4>')
    elseif cmd == 'debug' then
        debug_on = not debug_on
        say('debug ' .. onoff(debug_on))
    elseif cmd == 'status' or cmd == 'show' then
        status()
    else
        for _, l in ipairs(HELP) do say(l) end
    end
end)
