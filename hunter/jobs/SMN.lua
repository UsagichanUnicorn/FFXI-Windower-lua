-- SMN module for hunter. Loaded when SMN is your main or sub job.
--   avatar : which avatar to summon (with the summoning spell) whenever you have none out
--   rage   : a Blood Pact: Rage to use on the target, repeating on a timer (default every 180 seconds)
--   ward   : a Blood Pact: Ward to use, repeating on its own timer (default every 180 seconds)
-- Rages and wards have separate game recasts (60 seconds base), so the timer here is simply how often YOU want
-- each one. It only counts a pact as used once the game starts the recast, so a pact the game refused is retried.
local core = ...
local config, res = core.config, core.res
local chat = core.chat

local defaults = {
    avatar = '',           -- avatar to summon when none is out ('' = off)
    rage = '',             -- Blood Pact: Rage name ('' = off)
    ward = '',             -- Blood Pact: Ward name ('' = off)
    summon_mp = 50,        -- do not summon an avatar while MP is below this percent
    bp_interval = 180,     -- seconds between uses of each pact
    perpetual = true,      -- true: keep the avatar out; false: summon it only for Blood Pacts, then release it
    release_delay = 6,     -- seconds to wait after the last pact before releasing the avatar (perpetual off)
    assault = true,        -- send the avatar at our target shortly after we engage (//hunter assault)
}
local settings = config.load('data/SMN.xml', defaults)
local mod = {settings = settings}

--------------------------------------------------------------------------
-- Resource lookups (by name, so nothing is hard-coded)
--------------------------------------------------------------------------
local function find_pact(name, kind)
    local want = name:lower()
    for _, v in pairs(res.job_abilities) do
        if v.en and v.en:lower() == want then return v end
    end
end

local function find_avatar(name)
    local want = name:lower()
    for _, v in pairs(res.spells) do
        if v.en and v.en:lower() == want and (v.type == 'SummonerPact' or v.type == nil) then return v end
    end
end

local TYPE = {rage = 'BloodPactRage', ward = 'BloodPactWard'}

-- Where a pact is aimed: rages at the target; wards at you unless the game says it is aimed only at an enemy
local function pact_target(kind, v)
    if kind == 'rage' then return '<t>' end
    local t = v and v.targets
    if type(t) == 'table' and t.Enemy and not t.Self then return '<t>' end
    return '<me>'
end

for _, k in ipairs({'rage', 'ward'}) do
    if settings[k] ~= '' then core.register_ja_names({settings[k]}) end
end

--------------------------------------------------------------------------
-- Summoning
--------------------------------------------------------------------------
local gone_since = nil

local function pet_mob()
    local p = windower.ffxi.get_mob_by_target('pet')
    if p and p.hpp and p.hpp > 0 then return p end
end

local function try_summon(player, buffs, now)
    if settings.avatar == '' then return false end
    if pet_mob() then gone_since = nil return false end
    gone_since = gone_since or now
    if now - gone_since < 3 then return false end            -- a zone change is not a death
    if (player.vitals and player.vitals.hp or 1) <= 0 then return false end
    if (player.vitals and player.vitals.mpp or 100) < (tonumber(settings.summon_mp) or 50) then return false end
    if not core.cast_ok(player, buffs, now, 'SMN') then return false end
    local sp = find_avatar(settings.avatar)
    if not sp then return false end
    local env = core.spell_env(player)
    if not env or not core.usable(env, player, sp) then return false end
    core.cast_spell(sp, '<me>', nil, 'Summon ' .. sp.en)
    return true
end

--------------------------------------------------------------------------
-- Blood pacts
--------------------------------------------------------------------------
local last_ok = {rage = -1e9, ward = -1e9}   -- when each pact last really went off
local sent_at = {}                           -- when we last sent it and are waiting to see the recast start

local function try_pact(kind, now, recasts)
    local name = settings[kind]
    if name == '' then return false end
    local id = core.RC[name]
    if not id then return false end
    local rc = recasts[id]
    if rc == nil then return false end

    if sent_at[kind] then
        if rc > 0 then                                   -- the game started the recast: it worked
            last_ok[kind] = sent_at[kind]
            sent_at[kind] = nil
            return false
        elseif now - sent_at[kind] >= 20 then            -- nothing happened: allow another try
            sent_at[kind] = nil
        else
            return false
        end
    end
    if rc > 0 or now - last_ok[kind] < (tonumber(settings.bp_interval) or 180) then return false end
    local v = find_pact(name, kind)
    sent_at[kind] = now
    core.game_cmd('/pet "' .. name .. '" ' .. pact_target(kind, v))
    core.set_last_ja(now)
    chat(('%s: %s'):format(kind == 'rage' and 'Rage' or 'Ward', name))
    return true
end

--------------------------------------------------------------------------
-- Perpetual off: summon, use the pacts, release
--------------------------------------------------------------------------
-- Every bp_interval seconds, during a fight: summon the avatar, use the ward and the rage that are set, wait a few
-- seconds for the pacts to go off, then Release. The waits are estimates: the pacts need a moment before the avatar
-- is released (settings.release_delay), and pacts are sent at least PACT_GAP apart.
local PACT_GAP = 4
local CYCLE_TIMEOUT = 90      -- give the whole thing up after this long (summon failed, no MP, pact never went off)
local cyc = nil               -- the cycle in progress: {start, pet_at, last_send, skip}
local last_cycle = -1e9

local function finish_cycle()
    cyc = nil
end

local function run_cycle(player, buffs, now, recasts)
    if not cyc then
        if now - last_cycle < (tonumber(settings.bp_interval) or 180) then return false end
        if settings.rage == '' and settings.ward == '' then return false end
        if not pet_mob() and settings.avatar == '' then return false end
        cyc = {start = now, last_send = -1e9, skip = {}}
        last_cycle = now
    end
    if now - cyc.start > CYCLE_TIMEOUT then
        chat('Blood pact cycle gave up (timed out)')
        if pet_mob() then core.game_cmd('/pet "Release" <me>') core.set_last_ja(now) end
        finish_cycle()
        return true
    end
    if not pet_mob() then
        cyc.pet_at = nil
        return try_summon(player, buffs, now)
    end
    cyc.pet_at = cyc.pet_at or now
    if now - cyc.pet_at < 2 or now - core.get_last_ja() < 1.5 then return false end
    if not recasts then return false end

    local waiting = false
    for _, kind in ipairs({'ward', 'rage'}) do
        local name = settings[kind]
        local id = name ~= '' and core.RC[name]
        if id and not cyc.skip[kind] and last_ok[kind] < cyc.start then
            local rc = recasts[id]
            if rc == nil or (rc > 0 and not sent_at[kind]) then
                cyc.skip[kind] = true                     -- not available right now: do not wait for it
            else
                waiting = true
                if now - cyc.last_send >= PACT_GAP and try_pact(kind, now, recasts) then
                    cyc.last_send = now
                    return true
                end
            end
        end
    end
    if waiting then return false end
    -- every pact is done or skipped: give the last one time to go off, then release
    if now - math.max(cyc.last_send, cyc.pet_at) < (tonumber(settings.release_delay) or 6) then return false end
    core.game_cmd('/pet "Release" <me>')
    core.set_last_ja(now)
    chat('Avatar: Release')
    finish_cycle()
    return true
end

--------------------------------------------------------------------------
-- Keep the avatar on our target
--------------------------------------------------------------------------
-- A moment after we engage the monster we are hunting, tell the avatar to Assault our target. That sets the
-- avatar's target to ours, even if it had already picked another monster by itself.
local ASSAULT_DELAY = 1.5     -- seconds after the fight starts
local fight_id, fight_start, last_seen, assaulted = nil, 0, 0, false

local function try_assault(now)
    if not settings.assault or not settings.perpetual then return false end
    local hunt = core.hunt()
    if not hunt then return false end
    -- A new fight: another monster, or this was not called for a few seconds (the last fight ended).
    -- Monster ids are reused when a monster respawns, so the id alone cannot tell fights apart.
    if hunt.id ~= fight_id or now - last_seen > 5 then
        fight_id, fight_start, assaulted = hunt.id, now, false
    end
    last_seen = now
    if assaulted or now - fight_start < ASSAULT_DELAY then return false end
    local t = windower.ffxi.get_mob_by_target('t')
    if not t or t.id ~= hunt.id then return false end     -- our target is not the monster we hunt right now
    assaulted = true
    core.game_cmd('/pet "Assault" <t>')
    core.set_last_ja(now)
    chat('Avatar: Assault ' .. tostring(hunt.name))
    return true
end

--------------------------------------------------------------------------
-- Hooks
--------------------------------------------------------------------------
function mod.idle(player, mob, buffs, now)
    if not settings.perpetual then return false end
    return try_summon(player, buffs, now)
end

-- In the fight: pacts first (they need the avatar out), then bring the avatar back if it is gone
function mod.first(player, mob, buffs, now)
    if core.cast_busy(now) then return false end
    if not settings.perpetual then
        return run_cycle(player, buffs, now, windower.ffxi.get_ability_recasts())
    end
    if pet_mob() then
        if try_assault(now) then return true end
        if now - core.get_last_ja() < 1.5 then return false end
        local recasts = windower.ffxi.get_ability_recasts()
        if recasts and (try_pact('rage', now, recasts) or try_pact('ward', now, recasts)) then return true end
        return false
    end
    return try_summon(player, buffs, now)
end

function mod.reset()
    gone_since = nil
    sent_at = {}
    cyc = nil
    fight_id, assaulted = nil, false
end

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------
local function joined(args)
    local t = {}
    for i = 2, #args do t[#t + 1] = args[i] end
    return table.concat(t, ' ')
end

local function show_line()
    return ('SMN: %s   avatar %s   rage %s   ward %s   every %ss   assault %s'):format(
        settings.perpetual and 'perpetual' or 'pacts only', settings.avatar ~= '' and settings.avatar or 'off', settings.rage ~= '' and settings.rage or 'off',
        settings.ward ~= '' and settings.ward or 'off', tostring(settings.bp_interval), settings.assault and 'on' or 'off')
end

function mod.command(cmd, args)
    if cmd == 'avatar' then
        local name = joined(args)
        if name == '' then chat(show_line()) return true end
        if name:lower() == 'off' then
            settings.avatar = ''
        else
            local sp = find_avatar(name)
            if not sp then chat('Avatar "' .. name .. '" not found (e.g. //hunter avatar Ifrit)') return true end
            settings.avatar = sp.en
        end
        settings:save()
        chat('Avatar: ' .. (settings.avatar ~= '' and settings.avatar or 'off'))
        return true
    elseif cmd == 'rage' or cmd == 'ward' then
        local name = joined(args)
        if name == '' then chat(show_line()) return true end
        if name:lower() == 'off' then
            settings[cmd] = ''
        else
            local v = find_pact(name, cmd)
            if not v then chat('Blood pact "' .. name .. '" not found (e.g. //hunter ' .. cmd .. ' ' ..
                (cmd == 'rage' and 'Flaming Crush' or 'Hastega') .. ')') return true end
            if v.type and v.type ~= TYPE[cmd] then
                chat(v.en .. ' is not a Blood Pact: ' .. (cmd == 'rage' and 'Rage' or 'Ward') .. ' (the game lists it as ' .. tostring(v.type) .. ')')
                return true
            end
            settings[cmd] = v.en
            core.register_ja_names({v.en})
        end
        settings:save()
        sent_at[cmd] = nil
        chat((cmd == 'rage' and 'Rage' or 'Ward') .. ': ' .. (settings[cmd] ~= '' and settings[cmd] or 'off'))
        return true
    elseif cmd == 'perpetual' then
        if args[2] == 'on' then settings.perpetual = true
        elseif args[2] == 'off' then settings.perpetual = false
        elseif args[2] then chat('Usage: //hunter perpetual on|off') return true end
        cyc = nil
        settings:save()
        chat(settings.perpetual and 'Perpetual: the avatar is kept out'
            or 'Perpetual off: every ' .. tostring(settings.bp_interval) .. 's the avatar is summoned for its pacts, then released')
        return true
    elseif cmd == 'releasedelay' then
        local n = tonumber(args[2])
        if not n or n < 0 then chat('Usage: //hunter releasedelay <seconds>  (now ' .. tostring(settings.release_delay) .. ')') return true end
        settings.release_delay = n
        settings:save()
        chat('The avatar is released ' .. n .. ' seconds after the last pact (perpetual off)')
        return true
    elseif cmd == 'assault' then
        if not settings.perpetual then chat('Assault is disabled while perpetual is off') return true end
        if args[2] == 'on' then settings.assault = true
        elseif args[2] == 'off' then settings.assault = false
        else settings.assault = not settings.assault end
        settings:save()
        chat('Assault on our target after engaging: ' .. (settings.assault and 'on' or 'off'))
        return true
    elseif cmd == 'summonmp' then
        local n = tonumber(args[2])
        if not n or n < 0 or n > 100 then chat('Usage: //hunter summonmp <percent>  (0 = always summon; now ' .. tostring(settings.summon_mp) .. ')') return true end
        settings.summon_mp = math.floor(n)
        settings:save()
        chat('Avatar is only summoned at ' .. settings.summon_mp .. '% MP or more')
        return true
    elseif cmd == 'bpinterval' then
        local n = tonumber(args[2])
        if not n or n < 30 then chat('Usage: //hunter bpinterval <seconds>  (at least 30; the game recast is 60)') return true end
        settings.bp_interval = math.floor(n)
        settings:save()
        chat('Blood pacts repeat every ' .. settings.bp_interval .. ' seconds')
        return true
    end
    return false
end

function mod.show(say, onoff)
    say(show_line())
end

mod.help = {
    '//hunter avatar <name>|off   SMN: summon this avatar whenever none is out',
    '//hunter rage <pact>|off     SMN: use this Blood Pact: Rage on the target, repeating (e.g. Flaming Crush)',
    '//hunter ward <pact>|off     SMN: use this Blood Pact: Ward, repeating (e.g. Hastega)',
    '//hunter summonmp <percent>  SMN: do not summon an avatar below this MP percent (default 50)',
    '//hunter perpetual on|off    SMN: on keeps the avatar out; off summons it every pact interval, uses ward + rage, releases it',
    '//hunter releasedelay <sec>  SMN: with perpetual off, wait this long after the last pact before releasing (default 6)',
    '//hunter assault [on|off]    SMN: shortly after engaging, send the avatar at our target with Assault',
    '//hunter bpinterval <sec>    SMN: seconds between uses of each pact (default 180)',
}

return mod
