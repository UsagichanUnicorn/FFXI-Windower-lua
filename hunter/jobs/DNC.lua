-- DNC module for hunter. Loaded when DNC is your main or sub job.
-- Haste Samba, Box Step and Presto (main), Reverse Flourish, No Foot Rise (main), Healing Waltz
-- when paralyzed, and Animated Flourish when the target is running away.
-- Each one can be switched off with its own command, e.g. //hunter samba off; //hunter dancer on|off switches all of them.
-- (//hunter dnc on|off is the core switch for the whole DNC module.)
local core = ...
local chat, game_cmd = core.chat, core.game_cmd

-- command name -> {settings key, ability name}
local ABILITIES = {
    {'waltz', 'waltz', 'Healing Waltz'}, {'samba', 'samba', 'Haste Samba'},
    {'nofootrise', 'nofootrise', 'No Foot Rise'}, {'reverse', 'reverse', 'Reverse Flourish'},
    {'presto', 'presto', 'Presto'}, {'boxstep', 'boxstep', 'Box Step'},
    {'animated', 'animated', 'Animated Flourish'},
}
local defaults = {}
for _, a in ipairs(ABILITIES) do defaults[a[2]] = true end
local settings = core.config.load('data/DNC.xml', defaults)

core.register_ja_recasts({['Haste Samba'] = 216, ['Presto'] = 236, ['Box Step'] = 220,
    ['Animated Flourish'] = 221, ['Reverse Flourish'] = 222, ['No Foot Rise'] = 223,
    ['Healing Waltz'] = 215})
local RC = core.RC

local mod = {settings = settings}
local last_step = 0

-- Finishing moves: buffs 381-385 = FM 1-5, 588 = FM 6+
local function fm_count(buffs)
    local fm = 0
    for id = 381, 385 do
        if buffs[id] then fm = id - 380 end
    end
    if buffs[588] then fm = 6 end
    return fm
end

-- Box Step is worth doing between weaponskills while TP is building
local function step_ok(c)
    return c.has('DNC') and (c.now - last_step >= 25) and fm_count(c.buffs) <= 5
        and c.tp >= 100 and c.tp < c.wstp
end

mod.ja = {
    -- Healing Waltz: 200 TP. Works while paralyzed.
    {name = 'Healing Waltz', tgt = '<me>', para = true, need = function(c) return settings.waltz and c.has('DNC') and c.tp >= 200 end},
    -- Haste Samba: 350 TP, buff 370
    {name = 'Haste Samba', tgt = '<me>', need = function(c) return settings.samba and c.has('DNC') and c.tp >= 350 and not c.buffs[370] end},
    -- No Foot Rise: DNC main only
    {name = 'No Foot Rise', tgt = '<me>', need = function(c) return settings.nofootrise and c.main('DNC') and fm_count(c.buffs) <= 2 end},
    -- Reverse Flourish: dump finishing moves into TP when TP is low
    {name = 'Reverse Flourish', tgt = '<me>', need = function(c) return settings.reverse and c.has('DNC') and c.tp < 500 and fm_count(c.buffs) >= 4 end},
    -- Presto (DNC main), then Box Step
    {name = 'Presto',   tgt = '<me>', gap = 3, need = function(c) return settings.presto and step_ok(c) and c.main('DNC') end},
    {name = 'Box Step', tgt = '<t>',  gap = 3, need = function(c) return settings.boxstep and step_ok(c) end, after = function() last_step = os.clock() end},
}

-- The target is opening distance and Provoke is not available: Animated Flourish (needs a finishing move)
function mod.running(player, mob, buffs, recasts)
    if settings.animated and core.has_job(player, 'DNC') and recasts[RC['Animated Flourish']] == 0 and fm_count(buffs) >= 1 then
        game_cmd('/ja "Animated Flourish" <t>')
        core.set_last_ja(os.clock())
        chat('Animated Flourish (mob running)')
        return true
    end
    return false
end

function mod.reset()
    last_step = 0
end

function mod.command(cmd, args)
    -- One command per ability (//hunter samba off). //hunter dnc is taken by the job on/off switch.
    for _, a in ipairs(ABILITIES) do
        if cmd == a[1] then
            local value
            if args[2] == 'on' then value = true elseif args[2] == 'off' then value = false
            elseif args[2] ~= nil then chat('Usage: ' .. a[1] .. ' [on|off]') return true end
            if value == nil then value = not settings[a[2]] end   -- no on/off given: flip it
            settings[a[2]] = value
            settings:save()
            chat(a[3] .. ': ' .. (value and 'on' or 'off'))
            return true
        end
    end
    if cmd ~= 'dancer' then return false end
    local state = args[2]
    if state == 'on' or state == 'off' then
        for _, a in ipairs(ABILITIES) do settings[a[2]] = (state == 'on') end
        settings:save()
        chat('DNC abilities: all ' .. state)
    elseif state ~= nil then
        chat('Usage: dancer [on|off]')
    else
        local out = {}
        for _, a in ipairs(ABILITIES) do out[#out + 1] = a[1] .. ' ' .. (settings[a[2]] and 'on' or 'OFF') end
        chat('DNC: ' .. table.concat(out, ', '))
    end
    return true
end

function mod.show(say, onoff)
    local out = {}
    for _, a in ipairs(ABILITIES) do out[#out + 1] = a[1] .. ' ' .. onoff(settings[a[2]]) end
    say('DNC: ' .. table.concat(out, '   '))
end

mod.help = {
    '//hunter dancer   show which DNC abilities are on',
    '//hunter <waltz|samba|nofootrise|reverse|presto|boxstep|animated> [on|off]   switch one DNC ability',
    '//hunter dancer on|off   switch all of them',
}

return mod
