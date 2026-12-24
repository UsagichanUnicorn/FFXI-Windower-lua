-- PLD module for hunter. Loaded when PLD is your main or sub job.
--
-- What it does:
--   Cure       keeps your own HP up. Under curehpp (default 75%) it uses a low tier (Cure II, or Cure);
--              under the second number (default 50%) it uses the best tier it can (Cure IV, III, II, Cure).
--   Phalanx    kept up (PLD main only, level 77; lasts 180 seconds)
--   Enlight    kept up (PLD main only, level 85; lasts 3 minutes). enlight 1|2|off picks Enlight or Enlight II.
--   Crusade    kept up (PLD main only, level 88; 18 MP, lasts 5 minutes, gives Enmity +30)
--   Shield Bash  used the moment your target starts a TP move ("readies" an ability), if it is ready (PLD level 15;
--              needs a shield; the stun does not always land)
--   Reprisal   kept up (PLD main only, level 61; 1 minute, 3 minute recast, so it is up about a third of the time)
--   Flash      cast once on each new target when the fight starts (PLD level 37, 25 MP, range 20')
--   Magic burst  Light / Radiance skillchains on the hunt target are burst with Holy; with Divine Emblem ready,
--              Divine Emblem is used and Holy II is cast instead (PLD main only)
--   Sentinel   used whenever it is ready while you are fighting. It lasts 30 seconds with a 5 minute recast,
--              so it cannot be "up" all the time.
-- Each part has its own switch (//hunter pldcure, phalanx, enlight, sentinel). To turn the whole job module
-- off and keep these settings, use //hunter pld off.
local core = ...
local config, res = core.config, core.res
local chat = core.chat

local defaults = {
    cure = true,
    cure_hpp = 75,        -- start curing under this HP % with a low tier
    cure_big_hpp = 50,    -- under this HP % use the strongest tier
    phalanx = true,
    enlight = true,       -- old setting, only read once to carry an old "enlight off" over
    enlight_spell = 'I',  -- 'I' (Enlight), 'II' (Enlight II) or 'off' (words, not digits: a digit gets saved as a number and the settings file then complains)
    reprisal = true,
    crusade = true,
    bash = true,          -- Shield Bash when the target readies a TP move
    sentinel = true,
    mb = true,            -- magic burst Light skillchains with Holy (Holy II after Divine Emblem)
    mb_delay = 1.5,       -- seconds to wait after the chain forms before bursting
    emblem = true,        -- use Divine Emblem + Holy II for the burst when Divine Emblem is ready
    flash = true,         -- Flash on each new target at the start of the fight
}
local settings = config.load('data/PLD.xml', defaults)
local mod = {settings = settings}
if settings.enlight == false then   -- from before enlight_tier existed
    settings.enlight_spell = 'off'
    settings.enlight = true
    settings:save()
end

core.register_ja_names({'Sentinel', 'Divine Emblem', 'Shield Bash'})
local RC = core.RC

local LOW_TIERS = {'Cure II', 'Cure'}                          -- when only a little HP is missing
local BIG_TIERS = {'Cure IV', 'Cure III', 'Cure II', 'Cure'}   -- under cure_big_hpp
local RECAST_AFTER = 150   -- seconds before Phalanx / Enlight are recast, whatever the buff list says (both last 180)

local SPELL, SENTINEL_ID, EMBLEM_ID, EMBLEM_BUFF, BUFF_IDS = {}, nil, nil, nil, {}
local BASH_ID, bash_at = nil, 0
pcall(function()
    local wanted = {['Phalanx'] = true, ['Enlight'] = true, ['Enlight II'] = true, ['Flash'] = true, ['Reprisal'] = true, ['Crusade'] = true, ['Holy'] = true, ['Holy II'] = true}
    for _, n in ipairs(LOW_TIERS) do wanted[n] = true end
    for _, n in ipairs(BIG_TIERS) do wanted[n] = true end
    for _, v in pairs(res.spells) do
        if v.en and wanted[v.en] then SPELL[v.en] = v end
    end
    for name in pairs(wanted) do
        if not SPELL[name] then print('hunter PLD: spell not found in resources: ' .. name) end
    end
    for id, v in pairs(res.job_abilities) do
        if v.en == 'Sentinel' then SENTINEL_ID = v.id or id end
        if v.en == 'Divine Emblem' then EMBLEM_ID = v.id or id end
        if v.en == 'Shield Bash' then BASH_ID = v.id or id end
    end
    -- The game has other buffs with the same name as some of these, so every buff called "Phalanx" or "Enlight" counts
    for id, v in pairs(res.buffs) do
        if v.en == 'Divine Emblem' then EMBLEM_BUFF = v.id or id end
        if v.en == 'Phalanx' or v.en == 'Enlight' or v.en == 'Enlight II' or v.en == 'Reprisal' or v.en == 'Crusade' or v.en == 'Enmity Boost' then
            BUFF_IDS[v.en] = BUFF_IDS[v.en] or {}
            table.insert(BUFF_IDS[v.en], v.id or id)
        end
    end
end)

local function has_buff(buffs, name)
    local names = {name}
    if name:sub(1, 7) == 'Enlight' then names = {'Enlight', 'Enlight II'} end   -- either one counts
    if name == 'Crusade' then names = {'Crusade', 'Enmity Boost'} end   -- the effect shows as Enmity Boost (289)
    for _, n in ipairs(names) do
        for _, id in ipairs(BUFF_IDS[n] or {}) do
            if buffs[id] then return true end
        end
        -- the spell's own entry in the game resources names the status it gives (the buff is not always called the same)
        local sp = SPELL[n]
        if sp and sp.status and buffs[sp.status] then return true end
    end
    return false
end

local function usable_tier(env, player, names)
    for _, n in ipairs(names) do
        local sp = SPELL[n]
        if sp and core.usable(env, player, sp) then return sp end
    end
    return nil
end

local function try_cure(player, buffs, now)
    if not settings.cure or not core.cast_ok(player, buffs, now, 'PLD', {urgent = true}) then return false end
    local hpp = player.vitals and player.vitals.hpp
    if not hpp or hpp <= 0 or hpp >= (settings.cure_hpp or 75) then return false end
    local env = core.spell_env(player)
    if not env then return false end
    local sp = usable_tier(env, player, hpp < (settings.cure_big_hpp or 50) and BIG_TIERS or LOW_TIERS)
    if not sp then return false end
    core.cast_spell(sp, '<me>', nil, ('Cast %s (HP %d%%)'):format(sp.en, hpp))
    return true
end

local function try_buffs(player, buffs, now)
    if player.main_job ~= 'PLD' then return false end   -- Phalanx and Enlight are main job only
    if not core.cast_ok(player, buffs, now, 'PLD') then return false end
    local env
    local tier = settings.enlight_spell
    local list = {
        {'Phalanx', settings.phalanx},
        {tier == 'II' and 'Enlight II' or 'Enlight', tier == 'I' or tier == 'II'},
        {'Crusade', settings.crusade},
        {'Reprisal', settings.reprisal},
    }
    for _, e in ipairs(list) do
        local name = e[1]
        local sp = SPELL[name]
        if e[2] and sp and not has_buff(buffs, name) and now >= core.next_try(sp.id) then
            env = env or core.spell_env(player)
            if env and core.usable(env, player, sp) then
                core.cast_spell(sp, '<me>', nil, 'Cast ' .. name)
                return true
            end
        end
    end
    return false
end

-- A cast of ours finished: Phalanx and Enlight are not tried again for a while
function mod.on_cast_finish(id)
    for _, name in ipairs({'Phalanx', 'Enlight', 'Enlight II', 'Crusade'}) do
        if SPELL[name] and SPELL[name].id == id then return RECAST_AFTER end
    end
end

-- Magic burst: a Light (or Radiance) skillchain on the hunt target is burst with Holy. If Divine Emblem is
-- ready (and Holy II is castable) Divine Emblem is used first and Holy II is cast instead.
if SPELL['Holy'] then core.no_backoff[SPELL['Holy'].id] = true end        -- a missed burst is just missed
if SPELL['Holy II'] then core.no_backoff[SPELL['Holy II'].id] = true end
local MB_START_WITHIN = 5      -- seconds after the chain forms that a cast may still be started
local LIGHT = {Light = true, Radiance = true}
local mb_pending = nil         -- {prop=, at=}
local emblem_at = nil          -- when we used Divine Emblem for a burst (covers a buff id we could not look up)

local function pld_main()
    local p = windower.ffxi.get_player()
    return p and p.main_job == 'PLD'
end

-- The target starts a TP move: Shield Bash right away (an instant ability, so it can land before the move goes off).
-- Category 7 is "begin weapon skill or TP move"; 28787 is the value the game uses for "interrupted" with spells.
local function try_bash(act, hunt)
    if not settings.bash or act.category ~= 7 or act.param == 28787 then return end
    if act.actor_id ~= hunt.id then return end
    local now = os.clock()
    if now - bash_at < 2 then return end
    local p = windower.ffxi.get_player()
    if not p or p.status ~= 1 or core.cast_busy(now) then return end
    if p.main_job ~= 'PLD' and not (p.sub_job == 'PLD' and (p.sub_job_level or 0) >= 15) then return end
    if not core.RC['Shield Bash'] or (BASH_ID and not core.knows_ja(BASH_ID)) then return end
    local rc = windower.ffxi.get_ability_recasts()
    if not rc or rc[core.RC['Shield Bash']] ~= 0 then return end
    if core.dist(hunt) > 8 then return end
    bash_at = now
    core.game_cmd('/ja "Shield Bash" <t>')
    core.set_last_ja(now)
    chat('Shield Bash on the ability it is readying')
end

function mod.on_action(act)
    local hunt = core.hunt()
    if hunt then try_bash(act, hunt) end
    if not settings.mb or not hunt or not pld_main() then return false end
    for _, tg in ipairs(act.targets or {}) do
        if tg.id == hunt.id then
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 and ((m >= 288 and m <= 302) or (m >= 385 and m <= 398)) then
                    local text = res.action_messages[m] and res.action_messages[m].en or ''
                    for _, n in ipairs(core.SC_NAMES) do
                        if text:find(n, 1, true) then
                            local now = os.clock()
                            if LIGHT[n] and not (mb_pending and now - mb_pending.at < 1.5) then
                                mb_pending = {prop = n, at = now}
                                chat('Skillchain: ' .. n)
                            end
                            return false
                        end
                    end
                end
            end
        end
    end
    return false
end

local function try_mb(player, buffs, now)
    local p = mb_pending
    if not p then return false end
    if not settings.mb or player.main_job ~= 'PLD' or now - p.at > MB_START_WITHIN then
        mb_pending = nil
        return false
    end
    if now - p.at < (tonumber(settings.mb_delay) or 1.5) then return false end
    if core.cast_busy(now) or buffs[core.BUFF.Silence] then return false end
    if now - core.get_last_ws() < 2.0 or now - core.get_last_ja() < 1.0 then return false end
    local env = core.spell_env(player)
    if not env then return false end
    local holy, holy2 = SPELL['Holy'], SPELL['Holy II']
    local can2 = holy2 and core.usable(env, player, holy2)

    local emblem_up = (EMBLEM_BUFF and buffs[EMBLEM_BUFF])
        or (not EMBLEM_BUFF and emblem_at and now - emblem_at < 55)
    if emblem_up and can2 then
        mb_pending, emblem_at = nil, nil
        core.cast_spell(holy2, '<t>', nil, 'Burst ' .. p.prop .. ' with Holy II')
        return true
    end
    if settings.emblem and can2 and EMBLEM_ID and core.RC['Divine Emblem'] and core.knows_ja(EMBLEM_ID) then
        if emblem_at and now - emblem_at < 2.0 then return false end    -- just used it: wait for the buff to show
        local rc = windower.ffxi.get_ability_recasts()
        if rc and rc[core.RC['Divine Emblem']] == 0 then
            emblem_at = now
            core.game_cmd('/ja "Divine Emblem" <me>')
            core.set_last_ja(now)
            chat('Divine Emblem for the burst')
            return true
        end
    end
    if holy and core.usable(env, player, holy) then
        mb_pending = nil
        core.cast_spell(holy, '<t>', nil, 'Burst ' .. p.prop .. ' with Holy')
        return true
    end
    return false
end

function mod.reset() mb_pending, emblem_at = nil, nil end

-- Flash once per target, at the start of the fight (a resist is not retried; the next mob gets its own)
local flashed = nil
local function try_flash(player, mob, buffs, now)
    if not settings.flash or not mob or not mob.id or flashed == mob.id or mb_pending then return false end
    local sp = SPELL['Flash']
    if not sp or not core.cast_ok(player, buffs, now, 'PLD', {urgent = true}) then return false end
    if core.dist(mob) > 20 then return false end   -- range is 20'
    local env = core.spell_env(player)
    if not env or not core.usable(env, player, sp) then return false end
    flashed = mob.id
    core.cast_spell(sp, '<t>', nil, 'Cast Flash')
    return true
end

-- In melee, first priority: do not die, then Flash a new target
function mod.first(player, mob, buffs, now)
    return try_cure(player, buffs, now) or try_mb(player, buffs, now) or try_flash(player, mob, buffs, now)
end

function mod.idle(player, mob, buffs, now)
    return try_cure(player, buffs, now) or try_buffs(player, buffs, now)
end

function mod.gap(player, mob, buffs, now) return try_buffs(player, buffs, now) end

-- Sentinel whenever it is ready and you are fighting (the recast is what stops it repeating)
mod.ja = {
    {name = 'Sentinel', tgt = '<me>',
        need = function(c) return settings.sentinel and c.has('PLD') and c.player.status == 1
            and (not SENTINEL_ID or core.knows_ja(SENTINEL_ID)) end},
}

local function flag(key, label, args)
    if args[2] == 'on' then settings[key] = true
    elseif args[2] == 'off' then settings[key] = false
    elseif args[2] == nil then settings[key] = not settings[key]
    else chat('Usage: ' .. label .. ' [on|off]') return end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

function mod.command(cmd, args)
    if cmd == 'pldcure' then flag('cure', 'PLD cure', args)
    elseif cmd == 'phalanx' then flag('phalanx', 'Phalanx', args)
    elseif cmd == 'reprisal' then flag('reprisal', 'Reprisal', args)
    elseif cmd == 'crusade' then flag('crusade', 'Crusade', args)
    elseif cmd == 'bash' then flag('bash', 'Shield Bash on readied abilities', args)
    elseif cmd == 'enlight' then
        local a = args[2]
        local words = {on = 'I', ['1'] = 'I', ['2'] = 'II', off = 'off'}
        if words[a] then
            settings.enlight_spell = words[a]
            settings:save()
        elseif a ~= nil then
            chat('Usage: enlight [1|2|off]   (1 = Enlight, 2 = Enlight II)')
            return true
        end
        local t = settings.enlight_spell
        chat('Enlight: ' .. (t == 'II' and 'Enlight II' or t == 'off' and 'off' or 'Enlight'))
    elseif cmd == 'pldmb' then
        flag('mb', 'PLD magic burst', args)
        mb_pending = nil
        if not pld_main() then chat('(magic burst only runs when PLD is your main job)') end
    elseif cmd == 'pldemblem' then flag('emblem', 'Divine Emblem for the burst', args)
    elseif cmd == 'pldmbdelay' then
        local n = tonumber(args[2])
        if n and n >= 0 and n <= 4 then
            settings.mb_delay = n
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: pldmbdelay <seconds 0-4>')
            return true
        end
        chat(('PLD magic burst delay: %.1fs after the skillchain forms'):format(tonumber(settings.mb_delay) or 1.5))
    elseif cmd == 'flash' then flag('flash', 'Flash', args)
    elseif cmd == 'sentinel' then flag('sentinel', 'Sentinel', args)
    elseif cmd == 'curehpp' then
        local a, b = tonumber(args[2]), tonumber(args[3])
        if a and a >= 10 and a <= 95 and (b == nil or (b >= 5 and b < a)) then
            settings.cure_hpp = a
            if b then settings.cure_big_hpp = b end
            if settings.cure_big_hpp >= a then settings.cure_big_hpp = math.max(5, a - 25) end
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: curehpp <start %> [<strongest tier under %>]   e.g. curehpp 75 50')
            return true
        end
        chat(('Cure under %d%% HP (low tier), strongest tier under %d%%'):format(settings.cure_hpp, settings.cure_big_hpp))
    else return false end
    return true
end

function mod.show(say, onoff)
    say(('PLD: cure %s (under %d%%, strongest under %d%%)   Phalanx %s   Enlight %s   Crusade %s   Reprisal %s   Sentinel %s'):format(
        onoff(settings.cure), settings.cure_hpp or 75, settings.cure_big_hpp or 50,
        onoff(settings.phalanx), (settings.enlight_spell == 'II' and 'II' or settings.enlight_spell == 'off' and 'off' or 'I'),
        onoff(settings.crusade), onoff(settings.reprisal), onoff(settings.sentinel)))
    say('PLD Flash at the start of a fight: ' .. onoff(settings.flash))
    say(('PLD magic burst (Light chains): %s   Divine Emblem + Holy II: %s   delay %.1fs'):format(
        onoff(settings.mb), onoff(settings.emblem), tonumber(settings.mb_delay) or 1.5))
end

mod.help = {
    '//hunter pldcure [on|off]   PLD: cure yourself to keep HP up',
    '//hunter curehpp <start %> [<strongest tier under %>]   PLD: default 75 50',
    '//hunter phalanx [on|off]   PLD: keep Phalanx up (PLD main)',
    '//hunter enlight [1|2|off]   PLD: keep Enlight (1) or Enlight II (2) up (PLD main)',
    '//hunter reprisal [on|off]   PLD: keep Reprisal up (PLD main)',
    '//hunter crusade [on|off]   PLD: keep Crusade up (PLD main, level 88)',
    '//hunter bash [on|off]   PLD: Shield Bash when the target readies an ability (default on)',
    '//hunter pldmb [on|off]   PLD: burst Light skillchains with Holy (Holy II after Divine Emblem)',
    '//hunter pldemblem [on|off]   PLD: use Divine Emblem + Holy II for the burst when it is ready',
    '//hunter pldmbdelay <sec>   PLD: wait after the chain forms before bursting (default 1.5)',
    '//hunter flash [on|off]   PLD: Flash each new target at the start of the fight',
    '//hunter sentinel [on|off]   PLD: use Sentinel whenever it is ready in a fight',
}

return mod
