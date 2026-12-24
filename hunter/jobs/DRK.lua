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
    mb = true,            -- magic burst skillchains on the hunt target (DRK as main job only)
    mb_tier = 3,          -- magic burst spell tier: 1, 2 or 3
    mb_follow = 9,        -- at tier 2: start the tier 1 follow-up no later than this many seconds after the chain (0 = off)
    mb_follow_wait = 3.0, -- at tier 2: seconds to wait after the tier 2 cast lands before sending the follow-up
    mb_delay = 1.5,       -- seconds to wait after a skillchain forms before bursting
    mb_stop = 25,         -- magic burst stops when MP falls under this %
    mb_resume = 75,       -- ...and starts again once MP is back to this %
    mb_mpp = 50,          -- under this MP %, only burst the biggest chains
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
-- Absorb-ACC (61), Aspir II (78), Endark (85), Endark II, all tier III nukes, and the magic burst.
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
-- When a skillchain lands on the hunt target, cast a nuke of a matching element. DRK gets tier I-III of the six
-- elements (no IV / V). At low MP only Light / Darkness (and Radiance / Umbra) chains are worth it.
-- Same logic as the RDM module; runs only when DRK is the main job.
local TIER_NAMES = {fire = 'Fire', ice = 'Blizzard', wind = 'Aero',
                    earth = 'Stone', thunder = 'Thunder', water = 'Water'}
local TIER_SPELLS = {[1] = {}, [2] = {}, [3] = {}}
pcall(function()
    local by = {}
    for _, v in pairs(res.spells) do
        if v.en then by[v.en] = v end
    end
    for el, base in pairs(TIER_NAMES) do
        for tier, numeral in pairs({[1] = '', [2] = ' II', [3] = ' III'}) do
            local sp = by[base .. numeral]
            TIER_SPELLS[tier][el] = sp
            if sp then core.no_backoff[sp.id] = true end   -- a missed burst is just missed
        end
    end
end)

local BURST = {
    Light = {'fire', 'wind', 'thunder'}, Radiance = {'fire', 'wind', 'thunder'},
    Darkness = {'ice', 'earth', 'water'}, Umbra = {'ice', 'earth', 'water'},
    Gravitation = {'earth'}, Fragmentation = {'wind', 'thunder'}, Distortion = {'ice', 'water'},
    Fusion = {'fire'}, Liquefaction = {'fire'}, Induration = {'ice'}, Reverberation = {'water'},
    Scission = {'earth'}, Detonation = {'wind'}, Impaction = {'thunder'},
}
local BIG_CHAINS = {Light = true, Radiance = true, Darkness = true, Umbra = true}
local MB_ORDER = {'thunder', 'fire', 'ice', 'wind', 'earth', 'water'}
local MB_START_WITHIN = 5      -- seconds after the chain forms that we may still start a cast
local mb_follow = nil          -- {sp=, chain_at=, ready_at=}: tier 1 spell to cast right after a tier 2 burst
local mb_paused = false
local mb_debug = false
local mb_cast_at = 0
local mb_pending = nil         -- {prop=, at=}: a skillchain on the target that we may burst

local function mbd(msg)
    if not mb_debug then return end
    chat('MB: ' .. msg)
    pcall(function()
        local f = io.open(windower.addon_path .. 'mb_debug.log', 'a')
        if f then f:write(os.date('%H:%M:%S ') .. msg .. '\n') f:close() end
    end)
end

local function drk_main()
    local p = windower.ffxi.get_player()
    return p and p.main_job == 'DRK'
end

local function mb_set(prop, how)
    local now = os.clock()
    if mb_pending and now - mb_pending.at < 1.5 then return end   -- already noted this chain
    mb_pending = {prop = prop, at = now}
    chat('Skillchain: ' .. prop)
    mbd('detected via ' .. how)
end

local function sc_name_from(text)
    for _, n in ipairs(core.SC_NAMES) do
        if text:find(n, 1, true) then return n end
    end
end

function mod.on_action(act)
    local hunt = core.hunt()
    if not settings.mb or not hunt or not drk_main() then return false end
    for _, tg in ipairs(act.targets or {}) do
        if tg.id == hunt.id then
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 and ((m >= 288 and m <= 302) or (m >= 385 and m <= 398)) then
                    local n = sc_name_from(res.action_messages[m] and res.action_messages[m].en or '')
                    if n then mb_set(n, 'packet') return false end
                end
            end
        end
    end
    return false
end

function mod.on_text(original)
    if mb_debug and original and os.clock() - mb_cast_at < 4 then
        mbd('game: ' .. original:gsub('[%c]', ''))
    end
    return false
end

local function try_mb(player, buffs, now)
    if player.main_job ~= 'DRK' then return false end
    if settings.mb and player.vitals and player.vitals.mpp then
        local mpp_now = player.vitals.mpp
        if not mb_paused and mpp_now < (tonumber(settings.mb_stop) or 25) then
            mb_paused = true
            chat(('MP %d%% - magic burst paused until %d%%'):format(mpp_now, tonumber(settings.mb_resume) or 75))
        elseif mb_paused and mpp_now >= (tonumber(settings.mb_resume) or 75) then
            mb_paused = false
            chat(('MP %d%% - magic burst back on'):format(mpp_now))
        end
    end
    -- Tier 2 burst done: cast the tier 1 spell of the same element while the window is still open
    local f = mb_follow
    if f then
        local elapsed = now - f.chain_at
        local latest = tonumber(settings.mb_follow) or 9
        if mb_paused or not settings.mb or not core.hunt() or latest <= 0 or elapsed >= latest then
            chat(('No follow-up: %.1fs after the chain (limit %.1fs)%s'):format(
                elapsed, latest, (mb_paused or not core.hunt()) and ', paused or no target' or ''))
            mb_follow = nil
        elseif now < (f.ready_at or 0) then
            mbd(('follow-up waiting %.1fs more'):format(f.ready_at - now))
        elseif not core.cast_busy(now) and not buffs[BUFF.Silence] then
            local env = core.spell_env(player)
            if env then
                if not env.known[f.sp.id] then
                    chat(f.sp.en .. ' not known - no follow-up')
                    mb_follow = nil
                elseif core.usable(env, player, f.sp) then
                    mb_follow = nil
                    mb_cast_at = now
                    core.cast_spell(f.sp, '<t>', nil,
                        ('Follow-up burst with %s (%.1fs after the chain)'):format(f.sp.en, elapsed))
                    return true
                else
                    mbd(('follow-up waiting: %s not usable yet (mp=%d recast=%s)'):format(
                        f.sp.en, env.mp, tostring(env.recasts[f.sp.recast_id])))
                end
            end
        end
    end
    local p = mb_pending
    if not p then return false end
    if mb_paused then
        mb_pending = nil
        return false
    end
    if now - p.at > MB_START_WITHIN then
        mb_pending = nil
        return false
    end
    if not settings.mb then mbd('mb off') return false end
    if now - p.at < (tonumber(settings.mb_delay) or 1.5) then return false end
    if core.cast_busy(now) or buffs[BUFF.Silence] then mbd('waiting: busy/silenced') return false end
    if now - core.get_last_ws() < 2.0 or now - core.get_last_ja() < 1.0 then mbd('waiting: just used WS/JA') return false end

    local mpp = (player.vitals and player.vitals.mpp) or 100
    if mpp < (settings.mb_mpp or 50) and not BIG_CHAINS[p.prop] then
        chat(('MP %d%% - skipping %s burst'):format(mpp, p.prop))
        mb_pending = nil
        return false
    end

    local tier = tonumber(settings.mb_tier)
    if tier ~= 1 and tier ~= 2 then tier = 3 end
    local fits = {}
    for _, el in ipairs(BURST[p.prop] or {}) do fits[el] = true end
    local env = core.spell_env(player)
    if not env then return false end
    for _, el in ipairs(MB_ORDER) do
        local sp = fits[el] and TIER_SPELLS[tier][el]
        if sp and core.usable(env, player, sp) then
            mb_cast_at = now
            mb_pending = nil
            local data = nil
            if tier == 2 and TIER_SPELLS[1][el] and (tonumber(settings.mb_follow) or 9) > 0 then
                data = {mb_follow_el = el, mb_chain_at = p.at}
            end
            core.cast_spell(sp, '<t>', data, ('Burst %s with %s'):format(p.prop, sp.en))
            return true
        end
    end
    for _, el in ipairs(MB_ORDER) do
        local sp = fits[el] and TIER_SPELLS[tier][el]
        if sp then
            mbd(('%s: id=%s known=%s mp=%d/%d recast=%s'):format(sp.en, tostring(sp.id),
                tostring(env.known[sp.id]), env.mp, sp.mp_cost or 0, tostring(env.recasts[sp.recast_id])))
        end
    end
    return false
end

-- In melee: the magic burst gets the first move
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
    if mb_pending or mb_follow then return false end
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
    if mb_pending or mb_follow then return false end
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
    return try_mb(player, buffs, now) or try_aspir(player, mob, buffs, now) or try_absorb(player, mob, buffs, now)
end

function mod.on_cast_finish(id, act, data, now)
    if data and data.mb_follow_el and settings.mb then
        local sp1 = TIER_SPELLS[1][data.mb_follow_el]
        if sp1 then
            mb_follow = {sp = sp1, chain_at = data.mb_chain_at or now,
                         ready_at = now + (tonumber(settings.mb_follow_wait) or 3.0)}
        end
    end
    return nil
end

function mod.reset()
    mb_pending = nil
    mb_follow = nil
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
    if cmd == 'mb' then
        if args[2] ~= nil and args[2] ~= 'on' and args[2] ~= 'off' then
            chat('Usage: mb [on|off]')
            return true
        end
        flag('mb', 'Magic burst', args)
        mb_pending = nil
        if not drk_main() then chat('(magic burst only runs when DRK is your main job)') end
    elseif cmd == 'mbtier' then
        local n = tonumber(args[2])
        if n == 1 or n == 2 or n == 3 then
            settings.mb_tier = n
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: mbtier <1|2|3>')
            return true
        end
        local t = tonumber(settings.mb_tier)
        chat(('Magic burst spells: tier %d'):format((t == 1 or t == 2) and t or 3))
    elseif cmd == 'mbfollow' then
        set_number('mb_follow', args[2], 0, 10, 'Usage: mbfollow <seconds 0-10>   (0 = no follow-up)', function()
            local s = tonumber(settings.mb_follow) or 9
            if s <= 0 then return 'Tier 2 follow-up: off' end
            return ('Tier 2 follow-up: tier 1 spell may start up to %.1fs after the chain'):format(s)
        end)
    elseif cmd == 'mbfollowwait' then
        set_number('mb_follow_wait', args[2], 0, 4, 'Usage: mbfollowwait <seconds 0-4>', function()
            return ('Tier 2 follow-up: waits %.1fs after the tier 2 cast lands'):format(tonumber(settings.mb_follow_wait) or 3.0)
        end)
    elseif cmd == 'mbdelay' then
        set_number('mb_delay', args[2], 0, 4, 'Usage: mbdelay <seconds 0-4>', function()
            return ('Magic burst delay: %.1fs after the skillchain forms'):format(tonumber(settings.mb_delay) or 1.5)
        end)
    elseif cmd == 'mbdebug' then
        mb_debug = not mb_debug
        chat('MB debug: ' .. (mb_debug and 'on' or 'off'))
    elseif cmd == 'mbstop' or cmd == 'mbresume' then
        local key = (cmd == 'mbstop') and 'mb_stop' or 'mb_resume'
        local n = tonumber(args[2])
        if n and n >= 0 and n <= 100 then
            settings[key] = n
            mb_paused = false
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: ' .. cmd .. ' <percent 0-100>')
            return true
        end
        chat(('Magic burst stops under %d%% MP and resumes at %d%%'):format(
            tonumber(settings.mb_stop) or 25, tonumber(settings.mb_resume) or 75))
    elseif cmd == 'mbmp' then
        set_number('mb_mpp', args[2], 0, 100, 'Usage: mbmp <percent 0-100>', function()
            return ('Magic burst: only Light / Darkness chains under %d%% MP'):format(settings.mb_mpp or 50)
        end)
    elseif cmd == 'arcanecircle' then flag('arcane_circle', 'Arcane Circle', args)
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
    say(('DRK magic burst: %s (tier %d)   big chains only under %d%% MP   stops under %d%% MP, resumes at %d%%'):format(
        onoff(settings.mb), tonumber(settings.mb_tier) or 3, settings.mb_mpp or 50,
        tonumber(settings.mb_stop) or 25, tonumber(settings.mb_resume) or 75))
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
    '//hunter mb [on|off]   DRK (main job only): magic burst the skillchains on the target',
    '//hunter mbtier <1|2|3>   DRK magic burst spell tier (default 3); at 2 the tier 1 spell follows right after',
    '//hunter mbdelay / mbstop / mbresume / mbmp / mbfollow / mbfollowwait   same settings as for RDM',
}

return mod
