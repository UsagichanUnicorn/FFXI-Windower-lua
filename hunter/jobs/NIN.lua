-- NIN module for hunter. Loaded when NIN is your main or sub job.
-- Keeps Utsusemi shadows up: casts San (NIN main only) if it can, then Ni, then Ichi, whenever no shadows are left.
-- Ni needs Shihei; if it fails, the normal back-off lets Ichi be tried.
-- Also keeps Innin or Yonin up (your choice) when NIN is your main job (neither is available as a sub job): 3 minute recast,
-- 5 minute duration, shared recast, and each cancels the other. It is used whenever it is ready and the buff is off.
-- Choose with //hunter innin, //hunter yonin or //hunter stance innin|yonin|off.
-- Magic burst (default on, NIN main or sub): when a skillchain forms on the hunt target, casts an elemental ninjutsu of a matching
-- element (Katon, Hyoton, Huton, Doton, Raiton, Suiton) at the highest tier you know (San, then Ni, then Ichi). It uses ninja tools
-- and MP. Commands are //hunter ninmb and //hunter ninmbdelay, so they do not clash with RDM / DRK's //hunter mb.
local core = ...
local config, res = core.config, core.res
local chat = core.chat

local defaults = {
    utsusemi = true,      -- keep Utsusemi shadows up
    stance = 'innin',     -- 'innin', 'yonin' or 'off': which one to keep up (NIN main only)
    innin = true,         -- old setting, only read once to carry an old "innin off" over to stance
    nin_mb = true,         -- magic burst skillchains on the hunt target with elemental ninjutsu
    nin_mb_delay = 1.0,    -- seconds to wait after a skillchain forms before bursting
}
local settings = config.load('data/NIN.xml', defaults)
if settings.innin == false then   -- from before stance existed
    settings.stance = 'off'
    settings.innin = true
    settings:save()
end
local mod = {settings = settings, priority = 10}   -- shadows go up before other buffs

-- Innin: recast id and buff id come from the resource files by name
core.register_ja_names({'Innin', 'Yonin'})
core.register_buff_names({'Innin', 'Yonin'})

mod.ja = {
    {name = 'Innin', tgt = '<me>', need = function(c)
        return settings.stance == 'innin' and c.main('NIN') and core.BUFF['Innin'] and not c.buffs[core.BUFF['Innin']]
    end},
    {name = 'Yonin', tgt = '<me>', need = function(c)
        return settings.stance == 'yonin' and c.main('NIN') and core.BUFF['Yonin'] and not c.buffs[core.BUFF['Yonin']]
    end},
}

local UTSU = {}
local SHADOW_BUFFS = {66, 444, 445, 446}    -- Copy Image, (2), (3), (4+)
pcall(function()
    for _, v in pairs(res.spells) do
        if v.en == 'Utsusemi: San' then UTSU[0] = v
        elseif v.en == 'Utsusemi: Ni' then UTSU[1] = v
        elseif v.en == 'Utsusemi: Ichi' then UTSU[2] = v end
    end
end)

local function try_utsusemi(player, buffs, now)
    if not settings.utsusemi or (not UTSU[0] and not UTSU[1] and not UTSU[2]) then return false end
    if not core.cast_ok(player, buffs, now, 'NIN') then return false end
    for _, b in ipairs(SHADOW_BUFFS) do
        if buffs[b] then return false end
    end
    local env = core.spell_env(player)
    if not env then return false end
    local first = (player.main_job == 'NIN') and 0 or 1   -- San only works with NIN as main
    for i = first, 2 do   -- San (NIN main), Ni, then Ichi (some may be missing, so no ipairs)
        local sp = UTSU[i]
        if sp and core.usable(env, player, sp) then
            core.cast_spell(sp, '<me>', nil, 'Cast ' .. sp.en)
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Magic burst
--------------------------------------------------------------------------
local ELEMENTS = {fire = 'Katon', ice = 'Hyoton', wind = 'Huton', earth = 'Doton', thunder = 'Raiton', water = 'Suiton'}
local TIERS = {': San', ': Ni', ': Ichi'}
local NUKE = {}   -- NUKE[element] = {San, Ni, Ichi} spell entries (any may be missing)
pcall(function()
    local by = {}
    for _, v in pairs(res.spells) do
        if v.en then by[v.en] = v end
    end
    for el, base in pairs(ELEMENTS) do
        NUKE[el] = {}
        for i, t in ipairs(TIERS) do
            NUKE[el][i] = by[base .. t]
            if NUKE[el][i] then core.no_backoff[NUKE[el][i].id] = true end   -- a missed burst is just missed
        end
    end
end)

-- Which elements burst which skillchain (ninjutsu has no light / dark spell)
local BURST = {
    Light = {'fire', 'wind', 'thunder'}, Radiance = {'fire', 'wind', 'thunder'},
    Darkness = {'ice', 'earth', 'water'}, Umbra = {'ice', 'earth', 'water'},
    Gravitation = {'earth'}, Fragmentation = {'wind', 'thunder'}, Distortion = {'ice', 'water'},
    Fusion = {'fire'}, Liquefaction = {'fire'}, Induration = {'ice'}, Reverberation = {'water'},
    Scission = {'earth'}, Detonation = {'wind'}, Impaction = {'thunder'},
}
local MB_ORDER = {'thunder', 'fire', 'ice', 'wind', 'earth', 'water'}
local MB_START_WITHIN = 5     -- seconds after the chain forms that we may still start a cast
local mb_pending = nil        -- {prop=, at=}

local function sc_name_from(text)
    for _, n in ipairs(core.SC_NAMES) do
        if text:find(n, 1, true) then return n end
    end
end

function mod.on_action(act)
    local hunt = core.hunt()
    if not settings.nin_mb or not hunt then return false end
    local p = windower.ffxi.get_player()
    if not p or (p.main_job ~= 'NIN' and p.sub_job ~= 'NIN') then return false end
    for _, tg in ipairs(act.targets or {}) do
        if tg.id == hunt.id then
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 and ((m >= 288 and m <= 302) or (m >= 385 and m <= 398)) then
                    local n = sc_name_from(res.action_messages[m] and res.action_messages[m].en or '')
                    if n then
                        local now = os.clock()
                        if not (mb_pending and now - mb_pending.at < 1.5) then
                            mb_pending = {prop = n, at = now}
                            chat('Skillchain: ' .. n)
                        end
                        return false
                    end
                end
            end
        end
    end
    return false
end

local function try_mb(player, mob, buffs, now)
    local p = mb_pending
    if not p then return false end
    if not settings.nin_mb or not mob or now - p.at > MB_START_WITHIN then
        mb_pending = nil
        return false
    end
    if now - p.at < (tonumber(settings.nin_mb_delay) or 1.0) then return false end
    if core.cast_busy(now) or buffs[core.BUFF.Silence] then return false end
    if now - core.get_last_ws() < 2.0 or now - core.get_last_ja() < 1.0 then return false end
    if core.dist(mob) > 16 then return false end   -- ninjutsu range is 17'
    local fits = {}
    for _, el in ipairs(BURST[p.prop] or {}) do fits[el] = true end
    local env = core.spell_env(player)
    if not env then return false end
    for _, el in ipairs(MB_ORDER) do
        if fits[el] then
            for i = 1, 3 do   -- San (NIN main only), Ni, then Ichi: the first one you know and can cast
                local sp = NUKE[el] and NUKE[el][i]
                if sp and (i > 1 or player.main_job == 'NIN') and core.usable(env, player, sp) then
                    mb_pending = nil
                    core.cast_spell(sp, '<t>', nil, ('Burst %s with %s'):format(p.prop, sp.en))
                    return true
                end
            end
        end
    end
    return false
end

function mod.first(player, mob, buffs, now)
    if player.main_job ~= 'NIN' and player.sub_job ~= 'NIN' then return false end
    return try_mb(player, mob, buffs, now)
end

function mod.reset()
    mb_pending = nil
end

-- Before a pull and between fights
function mod.idle(player, mob, buffs, now)
    return try_utsusemi(player, buffs, now)
end

-- In melee, in the gaps
function mod.gap(player, mob, buffs, now)
    return try_utsusemi(player, buffs, now)
end

function mod.command(cmd, args)
    if cmd == 'innin' or cmd == 'yonin' or cmd == 'stance' then
        local pick
        if cmd == 'stance' then
            pick = args[2]
        elseif args[2] == 'off' then
            if settings.stance == cmd then pick = 'off' else pick = settings.stance end
        else
            pick = cmd   -- "//hunter yonin" or "//hunter yonin on"
        end
        if pick ~= 'innin' and pick ~= 'yonin' and pick ~= 'off' then
            chat('Usage: stance innin|yonin|off   (or: innin, yonin)')
            return true
        end
        settings.stance = pick
        settings:save()
        chat('Stance: ' .. pick)
        return true
    elseif cmd == 'ninmb' then
        if args[2] == 'off' then
            settings.nin_mb = false
        elseif args[2] == 'on' then
            settings.nin_mb = true
        elseif args[2] == nil then
            settings.nin_mb = not settings.nin_mb
        else
            chat('Usage: ninmb [on|off]')
            return true
        end
        settings:save()
        chat('Ninjutsu magic burst: ' .. (settings.nin_mb and 'on' or 'off'))
        return true
    elseif cmd == 'ninmbdelay' then
        local n = tonumber(args[2])
        if not n or n < 0 or n > 4 then
            chat('Usage: ninmbdelay <seconds 0-4>  (now ' .. tostring(settings.nin_mb_delay) .. ')')
            return true
        end
        settings.nin_mb_delay = n
        settings:save()
        chat('Ninjutsu burst delay: ' .. n .. 's after the skillchain forms')
        return true
    elseif cmd == 'utsusemi' then
        if args[2] == 'off' then
            settings.utsusemi = false
        elseif args[2] == 'on' then
            settings.utsusemi = true
        elseif args[2] == nil then
            settings.utsusemi = not settings.utsusemi
        else
            chat('Usage: utsusemi [on|off]')
            return true
        end
        settings:save()
        chat('Utsusemi: ' .. (settings.utsusemi and 'on' or 'off'))
        return true
    end
    return false
end

function mod.show(say, onoff)
    say('NIN utsusemi: ' .. onoff(settings.utsusemi) .. '   stance: ' .. tostring(settings.stance)
        .. '   ninjutsu magic burst: ' .. onoff(settings.nin_mb) .. ' (delay ' .. tostring(settings.nin_mb_delay) .. 's)')
end

mod.help = {
    '//hunter utsusemi [on|off]   NIN: keep Utsusemi shadows up',
    '//hunter innin | yonin | stance innin|yonin|off   NIN main: which one to keep up',
    '//hunter ninmb [on|off]      NIN: magic burst skillchains with elemental ninjutsu (San, Ni, then Ichi)',
    '//hunter ninmbdelay <0-4>    NIN: seconds to wait after a skillchain forms before bursting (default 1.0)',
}

return mod
