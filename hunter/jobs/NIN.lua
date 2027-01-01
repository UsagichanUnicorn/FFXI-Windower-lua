-- NIN module for hunter. Loaded when NIN is your main or sub job.
-- Keeps Utsusemi shadows up: casts San (NIN main only) if it can, then Ni, then Ichi, whenever no shadows are left.
-- Ni needs Shihei; if it fails, the normal back-off lets Ichi be tried.
-- Also keeps Innin or Yonin up (your choice) when NIN is your main job (neither is available as a sub job): 3 minute recast,
-- 5 minute duration, shared recast, and each cancels the other. It is used whenever it is ready and the buff is off.
-- Choose with //hunter innin, //hunter yonin or //hunter stance innin|yonin|off.
-- Magic burst (NIN main or sub; the engine is in mb.lua, //hunter mb): casts an elemental ninjutsu of a matching element
-- (Katon, Hyoton, Huton, Doton, Raiton, Suiton) at the highest tier you know (San, then Ni, then Ichi). It uses ninja tools and MP.
local core = ...
local config, res = core.config, core.res
local chat = core.chat

local defaults = {
    utsusemi = true,      -- keep Utsusemi shadows up
    stance = 'innin',     -- 'innin', 'yonin' or 'off': which one to keep up (NIN main only)
    innin = true,         -- old setting, only read once to carry an old "innin off" over to stance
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
local SUFFIX = {[1] = ': Ichi', [2] = ': Ni', [3] = ': San'}
local nin_pick = core.mb.nuke_picker{name = function(el, tier) return ELEMENTS[el] and SUFFIX[tier] and (ELEMENTS[el] .. SUFFIX[tier]) or nil end, top = 3}
core.mb.register('NIN', {pick = function(ctx)
    if ctx.mob and core.dist(ctx.mob) > 16 then return nil end   -- ninjutsu range is 17'
    local usable = ctx.usable
    ctx.usable = function(sp)   -- San is NIN main only
        return usable(sp) and (ctx.is_main or not sp.en:find(': San', 1, true))
    end
    return nin_pick(ctx)
end})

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
    say('NIN utsusemi: ' .. onoff(settings.utsusemi) .. '   stance: ' .. tostring(settings.stance))
end

mod.help = {
    '//hunter utsusemi [on|off]   NIN: keep Utsusemi shadows up',
    '//hunter innin | yonin | stance innin|yonin|off   NIN main: which one to keep up',
}

return mod
