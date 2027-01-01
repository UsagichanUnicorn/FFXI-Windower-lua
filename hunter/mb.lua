-- Magic burst for hunter: one engine for every job.
-- Loaded by hunter.lua before the job modules. It is a module of its own (always first in the hook order) and has
-- the only //hunter mb commands. Job files do not burst by themselves; they tell this engine which spell to use:
--
--     core.mb.register('RDM', {main_only = false, pick = core.mb.nuke_picker{...}})
--
-- A job's pick function gets a context and returns one of
--     {spell = <spell resource>, label = 'text', data = <handed back to on_cast_finish>}   cast it on the target
--     {ja = 'Divine Emblem', label = 'text'}                                              use this ability first, try again
--     nil                                                                                  nothing fits
-- The engine takes care of everything else: spotting the skillchain on your target, the delay, the MP limits,
-- waiting for casts and abilities, the window, the tier 2 follow-up, and the debug log.
local core = ...
local res, config, chat = core.res, core.config, core.chat

--------------------------------------------------------------------------
-- Settings (data/MB.xml)
--------------------------------------------------------------------------
local defaults = {
    mb = true,            -- magic burst skillchains on the target
    mb_tier = 4,          -- the highest spell tier to use, 1 to 5 (the best you can cast up to that tier)
    mb_follow = 9,        -- at tier 2: start the tier 1 follow-up no later than this many seconds after the chain (0 = off)
    mb_follow_wait = 3.0, -- at tier 2: seconds to wait after the tier 2 cast lands before sending the follow-up
    mb_delay = 1.5,       -- seconds to wait after a skillchain forms before bursting
    mb_stop = 25,         -- magic burst stops when MP falls under this %
    mb_resume = 75,       -- ...and starts again once MP is back to this %
    mb_mpp = 50,          -- under this MP %, only burst the biggest chains
}
local settings = config.load('data/MB.xml', defaults)

local M = {settings = settings}

--------------------------------------------------------------------------
-- Tables
--------------------------------------------------------------------------
-- Elements that burst each skillchain (light and dark have no elemental nuke, so they are left out)
local BURST = {
    Light = {'fire', 'wind', 'thunder'}, Radiance = {'fire', 'wind', 'thunder'},
    Darkness = {'ice', 'earth', 'water'}, Umbra = {'ice', 'earth', 'water'},
    Gravitation = {'earth'}, Fragmentation = {'wind', 'thunder'}, Distortion = {'ice', 'water'},
    Fusion = {'fire'}, Liquefaction = {'fire'}, Induration = {'ice'}, Reverberation = {'water'},
    Scission = {'earth'}, Detonation = {'wind'}, Impaction = {'thunder'},
}
local BIG_CHAINS = {Light = true, Radiance = true, Darkness = true, Umbra = true}
local MB_ORDER = {'thunder', 'fire', 'ice', 'wind', 'earth', 'water'}   -- which element first when several fit
local MB_START_WITHIN = 5      -- seconds after the chain forms that we may still start a cast
local STANDARD = {fire = 'Fire', ice = 'Blizzard', wind = 'Aero', earth = 'Stone', thunder = 'Thunder', water = 'Water'}
local NUMERALS = {[1] = '', [2] = ' II', [3] = ' III', [4] = ' IV', [5] = ' V'}

local JOB_ID = {}
pcall(function()
    for id, v in pairs(res.jobs) do
        if v.ens then JOB_ID[v.ens] = v.id or id end
    end
end)

local by_name = nil
local function spell_by_name(name)
    if not by_name then
        by_name = {}
        for _, v in pairs(res.spells) do
            if v.en then by_name[v.en] = v end
        end
    end
    return by_name[name]
end
M.spell = spell_by_name

--------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------
local specs = {}               -- job -> {main_only = bool, pick = function}
local pending = nil            -- {prop=, at=}: a skillchain on the target that we may burst
local follow = nil             -- {sp=, chain_at=, ready_at=}: tier 1 spell to cast right after a tier 2 burst
local paused = false           -- true between the stop and resume MP levels
local debug_on = false
local cast_at = 0

local function mbd(msg)
    if not debug_on then return end
    chat('MB: ' .. msg)
    pcall(function()
        local f = io.open(windower.addon_path .. 'mb_debug.log', 'a')
        if f then f:write(os.date('%H:%M:%S ') .. msg .. '\n') f:close() end
    end)
end

-- Job modules register how they burst
function M.register(job, spec)
    specs[job] = spec
end

-- True while a burst is waiting to go off (other modules keep their casts back so they do not get in the way)
function M.busy()
    return pending ~= nil or follow ~= nil
end

-- For a combination with no burst of its own (WHM/SCH, BLM, WHM/BLM...): the plain elemental spells, whichever of the
-- two jobs can cast them. Only used when at least one of those spells can be cast (checked a few times a minute).
local GENERIC = {pick = nil}   -- pick is set below, once nuke_picker exists
local generic_cache = {key = '', at = -1e9, ok = false}
local function generic_ok(player)
    local now = os.clock()
    local key = table.concat({tostring(player.main_job), tostring(player.main_job_level), tostring(player.sub_job),
                              tostring(player.sub_job_level)}, ':')
    if key == generic_cache.key and now - generic_cache.at < 15 then return generic_cache.ok end
    generic_cache.key, generic_cache.at, generic_cache.ok = key, now, false
    local env = core.spell_env(player)
    if not env then generic_cache.at = -1e9 return false end
    -- MP and recast do not matter here, only whether the spell can be cast at all
    local free = {known = env.known, mp = 1e9, recasts = setmetatable({}, {__index = function() return 0 end})}
    for _, el in ipairs(MB_ORDER) do
        for t = 1, 5 do
            local name = M.standard_names(el, t)
            local sp = name and spell_by_name(name)
            if sp and free.known[sp.id] and core.usable(free, player, sp) then generic_cache.ok = true return true end
        end
    end
    return false
end

-- Which job's spec bursts right now: the main job's if it has one, else the sub job's (unless that is main-only),
-- else the plain elemental spells if either job can cast them
local function active(player)
    if not player then return nil end
    local sp = specs[player.main_job]
    if sp then
        if core.job_off(player.main_job) then return nil end
        return sp, player.main_job, true
    end
    sp = specs[player.sub_job]
    if sp and not sp.main_only then
        if core.job_off(player.sub_job) then return nil end
        return sp, player.sub_job, false
    end
    if generic_ok(player) then return GENERIC, player.main_job, false end
    return nil
end

-- Can this job cast the spell at the level it has? (only checked for the main job; the resources list the level
-- each job gets a spell. Not listed: leave it to the game.)
local function level_ok(player, job, is_main, sp)
    if not is_main then return true end
    local jid = JOB_ID[job]
    local lv = sp.levels and jid and sp.levels[jid]
    if lv == nil then return true end
    return (player.main_job_level or 0) >= lv
end

--------------------------------------------------------------------------
-- A ready-made pick function for jobs whose bursts are plain elemental spells
--------------------------------------------------------------------------
-- opts.name(element, tier) -> the spell name for that element and tier (nil if there is none)
-- opts.top = the highest tier the job has (default 5)
-- Uses the best tier up to the mbtier setting that can be cast, and the usual element order within a tier.
function M.nuke_picker(opts)
    local top = opts.top or 5
    return function(ctx)
        local cap = math.min(ctx.tier, top)
        for t = cap, 1, -1 do
            for _, el in ipairs(MB_ORDER) do
                if ctx.fits[el] then
                    local name = opts.name(el, t)
                    local sp = name and spell_by_name(name)
                    if sp and ctx.usable(sp) then
                        local data = nil
                        -- At tier 2 the tier 1 spell of the same element follows when this cast finishes
                        if ctx.tier == 2 and t == 2 and (tonumber(settings.mb_follow) or 9) > 0 then
                            local n1 = opts.name(el, 1)
                            local sp1 = n1 and spell_by_name(n1)
                            if sp1 then data = {mb_follow_sp = sp1, mb_chain_at = ctx.at} end
                        end
                        return {spell = sp, data = data}
                    end
                end
            end
        end
        return nil
    end
end

-- The usual Fire / Blizzard / Aero / Stone / Thunder / Water, tiers I to V
function M.standard_names(el, tier)
    local base = STANDARD[el]
    return base and NUMERALS[tier] and (base .. NUMERALS[tier]) or nil
end
GENERIC.pick = M.nuke_picker{name = M.standard_names, top = 5}

--------------------------------------------------------------------------
-- Skillchain detection
--------------------------------------------------------------------------
local function sc_name_from(text)
    for _, n in ipairs(core.SC_NAMES) do
        if text:find(n, 1, true) then return n end
    end
end

local function set_pending(prop, how)
    local now = os.clock()
    if pending and now - pending.at < 1.5 then return end   -- already noted this chain
    pending = {prop = prop, at = now}
    chat('Skillchain: ' .. prop)
    mbd('detected via ' .. how)
end

-- Any skillchain landing on the hunt target, whoever closed it
function M.on_action(act)
    local hunt = core.hunt()
    if not settings.mb or not hunt then return false end
    if not active(windower.ffxi.get_player()) then return false end
    for _, tg in ipairs(act.targets or {}) do
        if tg.id == hunt.id then
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 and ((m >= 288 and m <= 302) or (m >= 385 and m <= 398)) then
                    local n = sc_name_from(res.action_messages[m] and res.action_messages[m].en or '')
                    if n then set_pending(n, 'packet') return false end
                end
            end
            if debug_on and act.category == 3 then
                local a1 = tg.actions and tg.actions[1]
                mbd('WS on target, add_effect_message=' .. tostring(a1 and a1.add_effect_message))
            end
        end
    end
    return false
end

-- Debug: record what the game says right after we send a burst cast
function M.on_text(original)
    if debug_on and original and os.clock() - cast_at < 4 then
        mbd('game: ' .. original:gsub('[%c]', ''))
    end
    return false
end

--------------------------------------------------------------------------
-- The burst
--------------------------------------------------------------------------
-- In melee: the magic burst gets the first move
function M.first(player, mob, buffs, now)
    local spec, job, is_main = active(player)
    if not spec then
        pending, follow = nil, nil
        return false
    end
    -- Stop at mb_stop % MP, start again at mb_resume % (checked every tick, not only after a chain)
    if settings.mb and player.vitals and player.vitals.mpp then
        local mpp_now = player.vitals.mpp
        if not paused and mpp_now < (tonumber(settings.mb_stop) or 25) then
            paused = true
            chat(('MP %d%% - magic burst paused until %d%%'):format(mpp_now, tonumber(settings.mb_resume) or 75))
        elseif paused and mpp_now >= (tonumber(settings.mb_resume) or 75) then
            paused = false
            chat(('MP %d%% - magic burst back on'):format(mpp_now))
        end
    end

    -- Tier 2 burst done: cast the tier 1 spell of the same element while the window is still open
    local f = follow
    if f then
        local elapsed = now - f.chain_at
        local latest = tonumber(settings.mb_follow) or 9
        if paused or not settings.mb or not core.hunt() or latest <= 0 or elapsed >= latest then
            -- say why, so a follow-up that does not go off can be tuned (//hunter mbfollow)
            chat(('No follow-up: %.1fs after the chain (limit %.1fs)%s'):format(
                elapsed, latest, (paused or not core.hunt()) and ', paused or no target' or ''))
            follow = nil
        elseif now < (f.ready_at or 0) then
            mbd(('follow-up waiting %.1fs more'):format(f.ready_at - now))   -- the game refuses a spell sent this early
        elseif not core.cast_busy(now) and not buffs[core.BUFF.Silence] then
            local env = core.spell_env(player)
            if env then
                if not env.known[f.sp.id] then
                    chat(f.sp.en .. ' not known - no follow-up')
                    follow = nil
                elseif core.usable(env, player, f.sp) then
                    follow = nil
                    cast_at = now
                    core.no_backoff[f.sp.id] = true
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

    local p = pending
    if not p then return false end
    if paused or now - p.at > MB_START_WITHIN or not settings.mb then
        pending = nil
        return false
    end
    if now - p.at < (tonumber(settings.mb_delay) or 1.5) then return false end
    if core.cast_busy(now) or buffs[core.BUFF.Silence] then mbd('waiting: busy/silenced') return false end
    if now - core.get_last_ws() < 2.0 or now - core.get_last_ja() < 1.0 then mbd('waiting: just used WS/JA') return false end

    local mpp = (player.vitals and player.vitals.mpp) or 100
    if mpp < (settings.mb_mpp or 50) and not BIG_CHAINS[p.prop] then
        chat(('MP %d%% - skipping %s burst'):format(mpp, p.prop))
        pending = nil
        return false
    end

    local env = core.spell_env(player)
    if not env then return false end
    local fits = {}
    for _, el in ipairs(BURST[p.prop] or {}) do fits[el] = true end
    local tier = tonumber(settings.mb_tier)
    if not tier or tier < 1 or tier > 5 then tier = 4 end
    local ctx = {
        prop = p.prop, at = p.at, player = player, mob = mob, buffs = buffs, now = now, env = env, tier = tier,
        fits = fits, job = job, is_main = is_main, order = MB_ORDER,
        usable = function(sp)
            return sp and level_ok(player, job, is_main, sp) and core.usable(env, player, sp)
        end,
    }
    local act = spec.pick(ctx)
    if not act and spec ~= GENERIC and generic_ok(player) then
        -- the job's own burst has nothing (for example NIN with a BLM sub job): the plain elemental spells of either job
        ctx.usable = function(sp) return sp and core.usable(env, player, sp) end
        act = GENERIC.pick(ctx)
    end
    if not act then
        mbd('nothing castable for ' .. p.prop)
        return false
    end
    if act.ja then
        -- an ability first (for example Divine Emblem); the burst stays pending and is picked again next tick
        core.game_cmd('/ja "' .. act.ja .. '" <me>')
        core.set_last_ja(now)
        if act.label then chat(act.label) end
        return true
    end
    cast_at = now
    pending = nil
    core.no_backoff[act.spell.id] = true   -- a missed burst is just missed
    core.cast_spell(act.spell, '<t>', act.data, act.label or ('Burst %s with %s'):format(p.prop, act.spell.en))
    return true
end

-- A cast of ours finished: a tier 2 burst queues its tier 1 follow-up
function M.on_cast_finish(id, act, data, now)
    if data and data.mb_follow_sp and settings.mb then
        follow = {sp = data.mb_follow_sp, chain_at = data.mb_chain_at or now,
                  ready_at = now + (tonumber(settings.mb_follow_wait) or 3.0)}
    end
    return nil
end

function M.reset()
    pending, follow = nil, nil
end

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------
-- Commands from before the burst was shared: forwarded to the new ones
local OLD = {pldmb = 'mb', ninmb = 'mb', schmb = 'mb', pldmbdelay = 'mbdelay', ninmbdelay = 'mbdelay',
             schmbdelay = 'mbdelay', schmbstop = 'mbstop', schmbresume = 'mbresume'}

local function set_number(key, text, lo, hi, usage, say)
    local n = tonumber(text)
    if n and n >= lo and n <= hi then
        settings[key] = n
        settings:save()
    elseif text ~= nil then
        chat(usage)
        return
    end
    chat(say())
end

function M.command(cmd, args)
    if OLD[cmd] then
        chat(('//hunter %s is now //hunter %s (one magic burst for every job)'):format(cmd, OLD[cmd]))
        cmd = OLD[cmd]
    end
    if cmd == 'mb' then
        local a = args[2]
        if a ~= nil and a ~= 'on' and a ~= 'off' then
            chat('Usage: mb [on|off]')
            return true
        end
        if a == 'on' then settings.mb = true elseif a == 'off' then settings.mb = false else settings.mb = not settings.mb end
        settings:save()
        pending, follow = nil, nil
        chat('Magic burst: ' .. (settings.mb and 'on' or 'off'))
        local spec, job = active(windower.ffxi.get_player())
        if not spec then chat('(none of your jobs has a magic burst right now)') end
    elseif cmd == 'mbtier' then
        local n = tonumber(args[2])
        if n == 1 or n == 2 or n == 3 or n == 4 or n == 5 then
            settings.mb_tier = n
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: mbtier <1|2|3|4|5>')
            return true
        end
        local t = tonumber(settings.mb_tier)
        chat(('Magic burst spells: the best tier you can cast, up to tier %d'):format((t and t >= 1 and t <= 5) and t or 4))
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
        debug_on = not debug_on
        chat('MB debug: ' .. (debug_on and 'on' or 'off'))
    elseif cmd == 'mbstop' or cmd == 'mbresume' then
        local key = (cmd == 'mbstop') and 'mb_stop' or 'mb_resume'
        local n = tonumber(args[2])
        if n and n >= 0 and n <= 100 then
            settings[key] = n
            paused = false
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
    else
        return false
    end
    return true
end

function M.show(say, onoff)
    local spec, job = active(windower.ffxi.get_player())
    if spec == GENERIC then job = 'plain elemental spells' end
    say(('Magic burst: %s (as %s)   spells up to tier %d   delay %.1fs   only the biggest chains under %d%% MP   stops under %d%% MP, resumes at %d%%'):format(
        onoff(settings.mb), job or 'no job', tonumber(settings.mb_tier) or 4, tonumber(settings.mb_delay) or 1.5,
        settings.mb_mpp or 50, tonumber(settings.mb_stop) or 25, tonumber(settings.mb_resume) or 75))
end

M.help = {
    '//hunter mb [on|off]   magic burst the skillchains on the target (RDM, SCH, DRK, NIN, PLD, and any job whose main or sub job can cast elemental magic)',
    '//hunter mbtier <1|2|3|4|5>   the highest spell tier to use (default 4); at 2 the tier 1 spell follows right after',
    '//hunter mbdelay <seconds>   wait this long after a skillchain forms before bursting (default 1.5)',
    '//hunter mbstop <percent>   magic burst stops under this MP % (default 25)',
    '//hunter mbresume <percent>   ...and starts again at this MP % (default 75)',
    '//hunter mbmp <percent>   under this MP %, only burst Light / Darkness chains (default 50)',
    '//hunter mbfollow <seconds>   tier 2 follow-up: latest start after the chain (default 9, 0 = off)',
    '//hunter mbfollowwait <seconds>   tier 2 follow-up: pause after the tier 2 cast lands (default 3.0)',
    '//hunter mbdebug   log what the burst sees and why it waits (writes mb_debug.log)',
}

return M
