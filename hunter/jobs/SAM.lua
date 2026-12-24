-- SAM module for hunter. Loaded when SAM is your main or sub job.
-- Keeps Hasso up and uses Meditate whenever it is ready.
local core = ...

core.register_ja_recasts({['Hasso'] = 138, ['Meditate'] = 134})

local HASSO_BUFF = 353

local mod = {}

mod.ja = {
    {name = 'Hasso',    tgt = '<me>', need = function(c) return c.has('SAM') and not c.buffs[HASSO_BUFF] end},
    {name = 'Meditate', tgt = '<me>', need = function(c) return c.has('SAM') end},
}

return mod
