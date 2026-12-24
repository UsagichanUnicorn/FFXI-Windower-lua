-- RUN module for hunter. Loaded when RUN is your main or sub job.
--
-- Runes: keeps the runes of the current mode up (up to your rune limit: 3 as main from level 65, 2 from level 35,
-- otherwise 1). Every ability here is only used in melee, like the other job modules.
--
-- Modes (//hunter runmode <tank|melee|burst>), each with its own rune list (//hunter runes <mode> <rune> [rune] [rune]):
--   tank    runes + a ward (Vallation by default) + Swordplay
--   melee   runes + Swordplay: the runes add elemental damage to your melee hits (three of one rune adds the most)
--   burst   melee, plus Swipe / Lunge to magic burst skillchains on the hunt target (see below)
-- Vivacious Pulse (HP) is used in every mode when HP falls under pulse_hpp (default on).
--
-- Magic burst: Lunge and Swipe are elemental damage that can magic burst. When a skillchain forms on the hunt
-- target the matching rune element is worked out from the chain (Fusion: fire or light, Gravitation: earth or dark,
-- Light: fire / wind / thunder / light, ...), and:
--   - Swipe uses ONLY the newest rune, so it bursts when the newest rune fits the chain;
--   - Lunge uses all runes and only bursts here when every rune you hold is the same fitting element;
--   - if no held rune fits and runswitch is on, one rune ability of a fitting element is used first (it becomes
--     the newest rune; when you are full the oldest rune drops off), then Swipe.
-- Things I could not verify from the wiki: the recast of the rune abilities, and which element Lunge takes when your
-- runes are mixed (it is only used with a single element, to be safe).
local core = ...
local config = core.config
local chat = core.chat
local res = core.res

local RUNES = {Ignis = 'fire', Gelus = 'ice', Flabra = 'wind', Tellus = 'earth',
               Sulpor = 'thunder', Unda = 'water', Lux = 'light', Tenebrae = 'dark'}
local RUNE_ORDER = {'Ignis', 'Gelus', 'Flabra', 'Tellus', 'Sulpor', 'Unda', 'Lux', 'Tenebrae'}

local defaults = {
    mode = 'melee',                       -- tank | melee | burst
    runes_tank = 'Unda Unda Unda',
    runes_melee = 'Sulpor Sulpor Sulpor',
    runes_burst = 'Ignis Tellus Sulpor',
    ward = 'Vallation',                   -- tank mode: Vallation, Valiance or off
    swordplay = true,
    pulse = true,                         -- Vivacious Pulse when HP is low
    pulse_hpp = 40,
    runswitch = true,                     -- burst: use one matching rune ability first when none fits the chain
    burst_delay = 1.0,                    -- seconds after a chain forms before bursting
}
local settings = config.load('data/RUN.xml', defaults)
local mod = {settings = settings}

local ABILITIES = {'Vallation', 'Valiance', 'Swordplay', 'Vivacious Pulse', 'Swipe', 'Lunge'}
core.register_ja_names(RUNE_ORDER)
core.register_ja_names(ABILITIES)
core.register_buff_names(RUNE_ORDER)
core.register_buff_names({'Vallation', 'Valiance', 'Swordplay'})
local BUFF, RC = core.BUFF, core.RC

-- ability id (for "do I know it") by name
local JA_ID = {}
pcall(function()
    for _, v in pairs(res.job_abilities) do
        if RUNES[v.en] or v.en == 'Vallation' or v.en == 'Valiance' or v.en == 'Swordplay'
            or v.en == 'Vivacious Pulse' or v.en == 'Swipe' or v.en == 'Lunge' then
            JA_ID[v.en] = v.id
        end
    end
end)
local function knows(name) return JA_ID[name] ~= nil and core.knows_ja(JA_ID[name]) end

--------------------------------------------------------------------------
-- Debug log (//hunter rundebug): writes hunter/run_debug.log
--------------------------------------------------------------------------
local debug_on = false
local watch_until = 0   -- after sending a burst ability, log the game's chat lines until this time
local last_reason = nil
local function dbg(msg)
    if not debug_on then return end
    local f = io.open(windower.addon_path .. 'run_debug.log', 'a')
    if f then
        f:write(os.date('%H:%M:%S ') .. msg .. '\n')
        f:close()
    end
end
-- log a "why not" only when it changes, so the log does not fill up with repeats
local function why(reason)
    if reason ~= last_reason then
        last_reason = reason
        dbg('burst: ' .. reason)
    end
end

--------------------------------------------------------------------------
-- Runes held (counted from the buff list: one entry per rune)
--------------------------------------------------------------------------
local order = {}   -- our idea of the order the runes went on, oldest first (Swipe takes the newest)

local function counts_now()
    local p = windower.ffxi.get_player()
    local held, total = {}, 0
    if not p or not p.buffs then return held, total end
    local by_id = {}
    for name in pairs(RUNES) do
        if BUFF[name] then by_id[BUFF[name]] = name end
    end
    for _, id in ipairs(p.buffs) do
        local name = by_id[id]
        if name then
            held[name] = (held[name] or 0) + 1
            total = total + 1
        end
    end
    return held, total
end

-- keep `order` in step with what is really on the player
local function sync(held)
    local left, new = {}, {}
    for name, n in pairs(held) do left[name] = n end
    for _, name in ipairs(order) do
        if (left[name] or 0) > 0 then
            new[#new + 1] = name
            left[name] = left[name] - 1
        end
    end
    local extra = {}
    for _, name in ipairs(RUNE_ORDER) do
        for _ = 1, (left[name] or 0) do extra[#extra + 1] = name end
    end
    for i = #extra, 1, -1 do table.insert(new, 1, extra[i]) end   -- unknown order: treat as oldest
    order = new
end

local function rune_cap(player)
    local main = player.main_job == 'RUN'
    local lvl = main and (player.main_job_level or 0) or (player.sub_job_level or 0)
    if main and lvl >= 65 then return 3 end
    if lvl >= 35 then return 2 end
    return 1
end

local function parse_list(text)
    local list = {}
    for word in tostring(text or ''):gmatch('%S+') do
        local name = word:sub(1, 1):upper() .. word:sub(2):lower()
        if RUNES[name] then list[#list + 1] = name end
    end
    return list
end

local function mode_list()
    local m = settings.mode
    return parse_list(settings['runes_' .. m] or settings.runes_melee)
end

local budget = 0   -- how many runes may be swapped when the held ones do not match the mode

-- the next rune to put on, or nil
local function next_rune(player)
    local want = mode_list()
    local cap = rune_cap(player)
    local target = math.min(#want, cap)
    if target == 0 then return nil end
    local held, total = counts_now()
    local need = {}
    for i = 1, target do need[want[i]] = (need[want[i]] or 0) + 1 end
    local pick
    for i = 1, target do
        local name = want[i]
        if (held[name] or 0) < need[name] then pick = name break end
    end
    if not pick then return nil end
    if total < target then return pick end
    if budget > 0 then return pick end   -- full but wrong: swap one in (the oldest drops off)
    return nil
end

local function runes_full(player)
    local want = mode_list()
    local target = math.min(#want, rune_cap(player))
    local _, total = counts_now()
    return target > 0 and total >= target
end

--------------------------------------------------------------------------
-- Abilities kept up
--------------------------------------------------------------------------
mod.ja = {}
for _, name in ipairs(RUNE_ORDER) do
    mod.ja[#mod.ja + 1] = {name = name, tgt = '<me>', gap = 2.5,
        need = function(c)
            if not c.has('RUN') or not knows(name) then return false end
            return next_rune(c.player) == name
        end,
        after = function(c)
            if budget > 0 then
                local _, total = counts_now()
                if total >= math.min(#mode_list(), rune_cap(c.player)) then budget = budget - 1 end
            end
            order[#order + 1] = name
            if #order > 3 then table.remove(order, 1) end
        end}
end

local function ward_name()
    local w = tostring(settings.ward or ''):lower()
    if w == 'vallation' then return 'Vallation' elseif w == 'valiance' then return 'Valiance' end
end

mod.ja[#mod.ja + 1] = {name = 'Vallation', tgt = '<me>',
    need = function(c)
        return settings.mode == 'tank' and ward_name() == 'Vallation' and c.has('RUN') and knows('Vallation')
            and BUFF['Vallation'] and not c.buffs[BUFF['Vallation']] and runes_full(c.player)
    end}
mod.ja[#mod.ja + 1] = {name = 'Valiance', tgt = '<me>',
    need = function(c)
        return settings.mode == 'tank' and ward_name() == 'Valiance' and c.has('RUN') and knows('Valiance')
            and BUFF['Valiance'] and not c.buffs[BUFF['Valiance']] and runes_full(c.player)
    end}
mod.ja[#mod.ja + 1] = {name = 'Swordplay', tgt = '<me>',
    need = function(c)
        return settings.swordplay and c.has('RUN') and knows('Swordplay')
            and BUFF['Swordplay'] and not c.buffs[BUFF['Swordplay']]
    end}
mod.ja[#mod.ja + 1] = {name = 'Vivacious Pulse', tgt = '<me>',
    need = function(c)
        local hpp = c.player.vitals and c.player.vitals.hpp or 100
        return settings.pulse and c.has('RUN') and knows('Vivacious Pulse') and hpp < (tonumber(settings.pulse_hpp) or 40)
    end}

--------------------------------------------------------------------------
-- Magic burst with Swipe / Lunge
--------------------------------------------------------------------------
local BURST = {
    Light = {'fire', 'wind', 'thunder', 'light'}, Radiance = {'fire', 'wind', 'thunder', 'light'},
    Darkness = {'ice', 'earth', 'water', 'dark'}, Umbra = {'ice', 'earth', 'water', 'dark'},
    Fusion = {'fire', 'light'}, Fragmentation = {'wind', 'thunder'},
    Gravitation = {'earth', 'dark'}, Distortion = {'ice', 'water'},
    Liquefaction = {'fire'}, Induration = {'ice'}, Reverberation = {'water'}, Scission = {'earth'},
    Detonation = {'wind'}, Impaction = {'thunder'}, Transfixion = {'light'}, Compression = {'dark'},
}
local BURST_WINDOW = 8        -- seconds after the chain forms that we may still act
local pending = nil           -- {prop=, at=}
local last_burst = 0

local function sc_name_from(text)
    for _, n in ipairs(core.SC_NAMES) do
        if text:find(n, 1, true) then return n end
    end
end

function mod.on_action(act)
    local hunt = core.hunt()
    local p = windower.ffxi.get_player()
    if debug_on then
        -- every action that carries an add-effect message, whoever it is on, so a missed skillchain shows up
        for _, tg in ipairs(act.targets or {}) do
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 then
                    local text = res.action_messages[m] and res.action_messages[m].en or '?'
                    dbg(('action: actor %s, target %s (hunt target %s), add_effect_message %d "%s"'):format(
                        tostring(act.actor_id), tostring(tg.id), hunt and tostring(hunt.id) or 'none', m, text))
                end
            end
        end
    end
    if settings.mode ~= 'burst' or not hunt or not p then
        if debug_on and (act.targets and #act.targets > 0) then
            why(('action ignored: mode=%s, hunt target=%s'):format(settings.mode, hunt and 'yes' or 'none'))
        end
        return false
    end
    for _, tg in ipairs(act.targets or {}) do
        if tg.id == hunt.id then
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 and ((m >= 288 and m <= 302) or (m >= 385 and m <= 398)) then
                    local n = sc_name_from(res.action_messages[m] and res.action_messages[m].en or '')
                    dbg(('skillchain message %d on the hunt target, name matched: %s'):format(m, tostring(n)))
                    if n then
                        local now = os.clock()
                        if not (pending and now - pending.at < 1.5) then
                            pending = {prop = n, at = now}
                            last_reason = nil
                            chat('Skillchain: ' .. n)
                            dbg('skillchain detected: ' .. n)
                        end
                        return false
                    end
                end
            end
        end
    end
    return false
end

local function try_burst(player, mob, buffs, now)
    local p = pending
    if not p then return false end
    if settings.mode ~= 'burst' or not mob or now - p.at > BURST_WINDOW then
        why(('gave up on %s: mode=%s, target=%s, %.1fs since the chain (window %ds)'):format(
            p.prop, settings.mode, mob and 'yes' or 'none', now - p.at, BURST_WINDOW))
        pending = nil
        return false
    end
    if now - p.at < (tonumber(settings.burst_delay) or 1.0) then return false end
    if now - core.get_last_ja() < 1.3 or now - core.get_last_ws() < 2.0 or core.cast_busy(now) then
        why('waiting: a job ability, weaponskill or cast is still in progress')
        return false
    end
    if core.dist(mob) > 16 then
        why(('target too far away for Swipe/Lunge: %.1f yalms (limit 16)'):format(core.dist(mob)))
        return false
    end
    local recasts = windower.ffxi.get_ability_recasts()
    if not recasts then why('no ability recast table') return false end

    local fits = {}
    for _, el in ipairs(BURST[p.prop] or {}) do fits[el] = true end
    if next(fits) == nil then
        why('chain ' .. p.prop .. ' is not in the burst table')
        pending = nil
        return false
    end

    local held, total = counts_now()
    sync(held)
    local top = order[#order]
    local lunge_ok = knows('Lunge') and RC['Lunge'] and recasts[RC['Lunge']] == 0
    local swipe_ok = knows('Swipe') and RC['Swipe'] and recasts[RC['Swipe']] == 0
    if debug_on then
        local fl = {}
        for el in pairs(fits) do fl[#fl + 1] = el end
        table.sort(fl)
        local hl = {}
        for _, name in ipairs(order) do hl[#hl + 1] = name end
        why(('%s fits [%s]; runes held %d (order oldest>newest: %s); Swipe ready %s (known %s, recast id %s, recast %s); Lunge ready %s (known %s, recast id %s, recast %s); runswitch %s'):format(
            p.prop, table.concat(fl, '/'), total, table.concat(hl, ','),
            tostring(swipe_ok), tostring(knows('Swipe')), tostring(RC['Swipe']), tostring(RC['Swipe'] and recasts[RC['Swipe']]),
            tostring(lunge_ok), tostring(knows('Lunge')), tostring(RC['Lunge']), tostring(RC['Lunge'] and recasts[RC['Lunge']]),
            tostring(settings.runswitch)))
    end

    -- every rune the same, and that element fits: Lunge
    local one_el
    for name, n in pairs(held) do
        if n > 0 then one_el = (one_el == nil) and name or false end
    end
    if lunge_ok and total > 0 and one_el and fits[RUNES[one_el]] then
        pending = nil
        last_burst = now
        core.game_cmd('/ja "Lunge" <t>')
        core.set_last_ja(now)
        chat(('Burst %s with Lunge (%d x %s)'):format(p.prop, total, one_el))
        dbg(('SENT Lunge (%d x %s)'):format(total, one_el))
        watch_until = os.clock() + 6
        return true
    end
    -- the newest rune fits: Swipe
    if swipe_ok and top and fits[RUNES[top]] then
        pending = nil
        last_burst = now
        core.game_cmd('/ja "Swipe" <t>')
        core.set_last_ja(now)
        chat(('Burst %s with Swipe (%s)'):format(p.prop, top))
        dbg('SENT Swipe (newest rune ' .. top .. ')')
        watch_until = os.clock() + 6
        return true
    end
    -- nothing fits: put one fitting rune on first, Swipe on a later tick
    if settings.runswitch and swipe_ok and not (top and fits[RUNES[top]]) then
        local runerecast = RC[RUNE_ORDER[1]] and recasts[RC[RUNE_ORDER[1]]] or 0
        if runerecast == 0 then
            local choice
            for _, name in ipairs(mode_list()) do
                if fits[RUNES[name]] and knows(name) then choice = name break end
            end
            if not choice then
                for _, name in ipairs(RUNE_ORDER) do
                    if fits[RUNES[name]] and knows(name) then choice = name break end
                end
            end
            if choice then
                core.game_cmd('/ja "' .. choice .. '" <me>')
                core.set_last_ja(now)
                order[#order + 1] = choice
                if #order > 3 then table.remove(order, 1) end
                chat(('Burst %s: switching to %s first'):format(p.prop, choice))
                dbg('SENT rune switch: ' .. choice)
        watch_until = os.clock() + 6
                return true
            end
            why('no fitting rune ability known to switch to')
        else
            why('rune ability recast not ready, cannot switch rune')
        end
    elseif not settings.runswitch then
        why('no held rune fits and runswitch is off')
    end
    return false
end

function mod.first(player, mob, buffs, now)
    if player.main_job ~= 'RUN' and player.sub_job ~= 'RUN' then return false end
    return try_burst(player, mob, buffs, now)
end

-- Everything the burst logic depends on, written to the log when debug starts (or //hunter rundebug dump)
local function snapshot()
    local p = windower.ffxi.get_player()
    dbg('---- RUN debug snapshot ----')
    if p then
        dbg(('player: %s  main %s %s  sub %s %s  rune cap %d'):format(tostring(p.name), tostring(p.main_job),
            tostring(p.main_job_level), tostring(p.sub_job), tostring(p.sub_job_level), rune_cap(p)))
    end
    dbg(('settings: mode=%s  runes tank="%s" melee="%s" burst="%s"  ward=%s  swordplay=%s  pulse=%s/%s  runswitch=%s  burst_delay=%s'):format(
        tostring(settings.mode), tostring(settings.runes_tank), tostring(settings.runes_melee), tostring(settings.runes_burst),
        tostring(settings.ward), tostring(settings.swordplay), tostring(settings.pulse), tostring(settings.pulse_hpp),
        tostring(settings.runswitch), tostring(settings.burst_delay)))
    local names = {}
    for _, n in ipairs(ABILITIES) do
        names[#names + 1] = ('%s known=%s recast_id=%s'):format(n, tostring(knows(n)), tostring(RC[n]))
    end
    dbg('abilities: ' .. table.concat(names, '; '))
    local rn = {}
    for _, n in ipairs(RUNE_ORDER) do
        rn[#rn + 1] = ('%s known=%s buff_id=%s recast_id=%s'):format(n, tostring(knows(n)), tostring(BUFF[n]), tostring(RC[n]))
    end
    dbg('runes: ' .. table.concat(rn, '; '))
    local held, total = counts_now()
    local hl = {}
    for name, n in pairs(held) do hl[#hl + 1] = name .. ' x' .. n end
    dbg(('runes held now: %d (%s)'):format(total, table.concat(hl, ', ')))
    if p and p.buffs then
        dbg('all buff ids on player: ' .. table.concat(p.buffs, ','))
    end
    local hunt = core.hunt()
    dbg('hunt target: ' .. (hunt and (tostring(hunt.name) .. ' #' .. tostring(hunt.id)) or 'none'))
    dbg('pending chain: ' .. (pending and pending.prop or 'none'))
    dbg('---- end snapshot (now fight; skillchains and burst decisions follow) ----')
end

-- Debug: what the game says right after we send a burst ability (out of range, can't use, recast, ...)
function mod.on_text(text)
    if debug_on and os.clock() < watch_until then
        dbg('game text: ' .. tostring(text):gsub('%c', ' '))
    end
    return false
end

function mod.reset()
    pending = nil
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

local function list_text(text) return table.concat(parse_list(text), ' ') end

function mod.command(cmd, args)
    if cmd == 'runmode' then
        local m = tostring(args[2] or ''):lower()
        if m ~= 'tank' and m ~= 'melee' and m ~= 'burst' then
            chat('Usage: runmode <tank|melee|burst>   (now ' .. settings.mode .. ')')
            return true
        end
        settings.mode = m
        settings:save()
        budget = 3
        pending = nil
        chat(('RUN mode: %s   runes: %s'):format(m, list_text(settings['runes_' .. m])))
    elseif cmd == 'runes' then
        local m = tostring(args[2] or ''):lower()
        if m ~= 'tank' and m ~= 'melee' and m ~= 'burst' then
            chat('Usage: runes <tank|melee|burst> <rune> [rune] [rune]   (' .. table.concat(RUNE_ORDER, ', ') .. ')')
            return true
        end
        local words = {}
        for i = 3, #args do words[#words + 1] = args[i] end
        local list = parse_list(table.concat(words, ' '))
        if #list == 0 then
            chat(('RUN %s runes: %s'):format(m, list_text(settings['runes_' .. m])))
            return true
        end
        while #list > 3 do table.remove(list) end
        settings['runes_' .. m] = table.concat(list, ' ')
        settings:save()
        if settings.mode == m then budget = 3 end
        chat(('RUN %s runes: %s'):format(m, settings['runes_' .. m]))
    elseif cmd == 'runward' then
        local w = tostring(args[2] or ''):lower()
        if w == 'vallation' then settings.ward = 'Vallation'
        elseif w == 'valiance' then settings.ward = 'Valiance'
        elseif w == 'off' then settings.ward = 'off'
        else chat('Usage: runward <vallation|valiance|off>   (tank mode; now ' .. tostring(settings.ward) .. ')') return true end
        settings:save()
        chat('RUN ward (tank mode): ' .. settings.ward)
    elseif cmd == 'swordplay' then
        flag('swordplay', 'Swordplay', args)
    elseif cmd == 'pulse' then
        flag('pulse', 'Vivacious Pulse', args)
    elseif cmd == 'pulsehpp' then
        local n = tonumber(args[2])
        if n and n >= 1 and n <= 99 then
            settings.pulse_hpp = n
            settings:save()
            chat('Vivacious Pulse under ' .. n .. '% HP')
        else
            chat('Usage: pulsehpp <1-99>   (now ' .. tostring(settings.pulse_hpp) .. ')')
        end
    elseif cmd == 'runswitch' then
        flag('runswitch', 'RUN burst rune switching', args)
    elseif cmd == 'rundelay' then
        local n = tonumber(args[2])
        if n and n >= 0 and n <= 4 then
            settings.burst_delay = n
            settings:save()
            chat('RUN burst delay: ' .. n .. 's after the skillchain forms')
        else
            chat('Usage: rundelay <seconds 0-4>   (now ' .. tostring(settings.burst_delay) .. ')')
        end
    elseif cmd == 'rundebug' then
        local a = args[2]
        if a == 'dump' then
            local was = debug_on
            debug_on = true
            snapshot()
            debug_on = was
            chat('RUN debug: snapshot written to hunter/run_debug.log')
        elseif a == 'off' or (a == nil and debug_on) then
            debug_on = false
            chat('RUN debug: off (log: hunter/run_debug.log)')
        else
            debug_on = true
            last_reason = nil
            dbg('==== RUN debug started ====')
            snapshot()
            chat('RUN debug: on, writing hunter/run_debug.log. Fight in burst mode, then //hunter rundebug off and send the log.')
        end
    else
        return false
    end
    return true
end

function mod.show(say, onoff)
    say(('RUN mode: %s   runes: %s   (tank: %s | melee: %s | burst: %s)'):format(settings.mode,
        list_text(settings['runes_' .. settings.mode]), list_text(settings.runes_tank),
        list_text(settings.runes_melee), list_text(settings.runes_burst)))
    say(('RUN ward (tank) %s   Swordplay %s   Vivacious Pulse %s (under %d%% HP)   burst rune switching %s   burst delay %ss'):format(
        tostring(settings.ward), onoff(settings.swordplay), onoff(settings.pulse),
        tonumber(settings.pulse_hpp) or 40, onoff(settings.runswitch), tostring(settings.burst_delay)))
end

mod.help = {
    '//hunter runmode <tank|melee|burst>   RUN: tank = runes + ward + Swordplay, melee = runes + Swordplay, burst = melee + Swipe/Lunge on skillchains',
    '//hunter runes <mode> <rune> [rune] [rune]   RUN: runes kept up in that mode (e.g. runes burst ignis tellus sulpor)',
    '//hunter runward <vallation|valiance|off>   RUN: ward used in tank mode',
    '//hunter swordplay [on|off]   RUN: keep Swordplay up',
    '//hunter pulse [on|off]   RUN: Vivacious Pulse when HP is low;  //hunter pulsehpp <1-99>',
    '//hunter runswitch [on|off]   RUN burst mode: put on a matching rune first when none fits the chain',
    '//hunter rundelay <0-4>   RUN burst mode: seconds to wait after a skillchain forms before bursting (default 1.0)',
    '//hunter rundebug [on|off|dump]   RUN: write hunter/run_debug.log (settings, abilities, skillchains seen, burst decisions) to send for troubleshooting',
}

return mod
