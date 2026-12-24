-- DRG module for hunter. Loaded when DRG is your main or sub job.
-- Jump and High Jump (main or sub); Spirit Jump and Soul Jump (main only).
local core = ...
local config = core.config
local chat = core.chat

local defaults = {
    jump_gap = 8,         -- minimum seconds between any two jumps
}
local settings = config.load('data/DRG.xml', defaults)
local mod = {settings = settings}

core.register_ja_recasts({['Jump'] = 158, ['High Jump'] = 159, ['Spirit Jump'] = 166, ['Soul Jump'] = 167})

local JUMP_ANIM_PAD = 1.5   -- extra seconds other JAs wait after a jump, to cover its animation
local last_jump = 0

-- Jumps wait for our first swing of this fight, and for jump_gap since the last jump
local function jump_gate(c)
    return core.seen_melee() and c.now - last_jump >= (settings.jump_gap or 8)
end

local function jump_after(c)
    last_jump = c.now
    core.set_last_ja(c.now + JUMP_ANIM_PAD)
end

mod.ja = {
    {name = 'Jump',        tgt = '<t>', gate = jump_gate, after = jump_after, need = function(c) return c.has('DRG') end},
    {name = 'High Jump',   tgt = '<t>', gate = jump_gate, after = jump_after, need = function(c) return c.has('DRG') end},
    {name = 'Spirit Jump', tgt = '<t>', gate = jump_gate, after = jump_after, need = function(c) return c.main('DRG') end},
    {name = 'Soul Jump',   tgt = '<t>', gate = jump_gate, after = jump_after, need = function(c) return c.main('DRG') end},
}

function mod.reset()
    last_jump = 0
end

function mod.command(cmd, args)
    if cmd == 'jumpgap' then
        local n = tonumber(args[2])
        if n and n >= 3 and n <= 60 then
            settings.jump_gap = n
            settings:save()
        end
        chat('Jump spacing: ' .. tostring(settings.jump_gap or 8) .. 's')
        return true
    end
    return false
end

function mod.show(say, onoff)
    say('DRG jump gap: ' .. tostring(settings.jump_gap or 8) .. 's')
end

mod.help = {
    '//hunter jumpgap <sec>   DRG: minimum seconds between jumps',
}

return mod
