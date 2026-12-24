-- WAR module for hunter. Loaded when WAR is your main or sub job.
-- Keeps Retaliation up while fighting, and puts up Berserk and Warcry before each weaponskill.
local core = ...
local config = core.config
local chat, game_cmd = core.chat, core.game_cmd

local defaults = {
    retaliation = true,   -- keep Retaliation up while fighting
}
local settings = config.load('data/WAR.xml', defaults)
local mod = {settings = settings}

local RETALIATION_BUFF = 405
core.register_ja_recasts({['Retaliation'] = 8, ['Berserk'] = 1, ['Warcry'] = 2})
core.register_buffs({Berserk = 56, Warcry = 68})
local RC, BUFF = core.RC, core.BUFF

-- Abilities used just before a weaponskill whenever they are ready, in this order
local WS_PRE = {'Berserk', 'Warcry'}
local JA_ID = {}   -- ability name -> id, so only abilities you actually have are tried
pcall(function()
    for id, v in pairs(core.res.job_abilities) do
        if v.en == 'Berserk' or v.en == 'Warcry' then JA_ID[v.en] = v.id or id end
    end
end)

mod.ja = {
    {name = 'Retaliation', tgt = '<me>',
        need = function(c) return settings.retaliation ~= false and c.has('WAR') and c.player.status == 1
            and not c.buffs[RETALIATION_BUFF] end},
}

-- Called by the core just before a weaponskill goes out. Returns true if it sent an ability
-- (the weaponskill then goes out on the next tick).
function mod.pre_ws(player, buffs)
    if not core.has_job(player, 'WAR') then return false end
    if os.clock() - core.get_last_ja() < 0.9 then return false end
    local recasts = windower.ffxi.get_ability_recasts()
    if not recasts then return false end
    for _, name in ipairs(WS_PRE) do
        if not buffs[BUFF[name]]
            and recasts[RC[name]] == 0
            and (not JA_ID[name] or core.knows_ja(JA_ID[name]))
        then
            game_cmd('/ja "' .. name .. '" <me>')
            core.set_last_ja(os.clock())
            return true
        end
    end
    return false
end

function mod.command(cmd, args)
    if cmd == 'retaliation' then
        if args[2] == 'off' then
            settings.retaliation = false
        elseif args[2] == 'on' then
            settings.retaliation = true
        elseif args[2] == nil then
            settings.retaliation = not settings.retaliation
        else
            chat('Usage: retaliation [on|off]')
            return true
        end
        settings:save()
        chat('Retaliation: ' .. (settings.retaliation and 'on' or 'off'))
        return true
    end
    return false
end

function mod.show(say, onoff)
    say('WAR retaliation: ' .. onoff(settings.retaliation))
end

mod.help = {
    '//hunter retaliation [on|off]   WAR: keep Retaliation up',
}

return mod
