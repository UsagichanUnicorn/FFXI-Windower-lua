require('tables')
local config  = require('config')
local packets = require('packets')
local texts   = require('texts')
local res     = require('resources')

_addon.name     = 'hunter'
_addon.author   = 'UsagichanUnicorn'
_addon.version  = '.67'
_addon.commands = {'hunter'}

-- hunter: the combat core. Everything that is specific to a job (buffs, spells, abilities) lives in
-- jobs/<JOB>.lua next to this file. The core loads the file for your main job and the one for your
-- sub job, so e.g. RDM/NIN loads RDM.lua and NIN.lua.

--------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------
local running = false
local run_gen = 0            -- bumped on every start/stop; stale timers compare against it
local hunt = nil             -- {id=, index=, name=, committed=, reason=}
local hunt_misses = 0
local last_engage = 0
local last_ja = 0
local ws_toggle = 1
local last_mob_dist = nil
local last_ws = 0
local last_hurt = 0          -- last hostile action aimed at us (casts wait for quiet)
-- Spell casting state (shared by every job module)
local cast_pending = nil     -- {id=, at=, data=}: spell we sent, waiting for the game to confirm it started
local casting_id = nil       -- spell id we are currently casting
local casting_data = nil     -- the data table the module attached to that cast
local cast_until = 0         -- stand still until this time
local last_cast_end = 0
local cast_pause_until = 0
local spell_fails = {}       -- [spell_id] = consecutive failures
local spell_next_try = {}    -- [spell_id] = os.clock before which we will not retry
local recent_fails = {}      -- timestamps of recent failures, any spell
local known_spells = nil     -- cached get_spells() result, cleared on job change
local seen_melee = false
local last_reset = 0
local range_bonus = 0
local last_range_bump = 0
local last_see_fix = 0
local see_fix_until = 0
local last_hit = {}          -- [mob_id] = os.clock when they hit us
local range_fails = 0
local last_connect = 0
local last_cast_tick = 0
local last_swing_drop = 0   -- the watchdog acts at most once every 45 seconds
local ignored = {}          -- [mob_id] = os.clock until which we will not pick this mob (it would not let us hit it)
local wall_swap = false
local my_id = nil            -- cached player id, cleared on login/logout
local known_ja = nil         -- cached set of known job-ability ids, cleared on job change
local snap_cache = nil       -- per-tick world snapshot, cleared at the top of every tick
local home = nil             -- {x=, y=} set on //hunter start
local tick_env = nil         -- spell recasts / known spells / MP, built on demand once per tick

local stuck_since = nil
local stuck_events = 0      -- 'backing up' rounds on the current target without getting closer
local stuck_best_d = nil
local last_hunt_d = nil
local unstick_until = 0
local unstick_phase = nil
local sidestep_sign = 1

local PARALYZE_BUFF = 4
local PROVOKE_ID = 35
local CAST_QUIET = 2.5          -- seconds with no hostile action on us before we start a cast
local CAST_START_TIMEOUT = 1.5  -- if the game has not confirmed the cast by then, count a failure
local CAST_STOP_DELAY = 0.15   -- after stopping, wait this long before sending a spell (moving cancels a cast)
local CAST_PAD = 1.0            -- extra stand-still time on top of the spell's cast time
local CAST_GAP = 1.5            -- minimum seconds between the end of one cast and the next
local FAIL_WINDOW = 30          -- this many failures inside this window pauses all casting
local FAIL_LIMIT = 3
local CAST_PAUSE = 25           -- how long that pause lasts

-- Sleep, Sleep II, Petrify, Stun, Charm, Terror
local DISABLE_BUFFS = { [2]=true, [19]=true, [7]=true, [10]=true, [14]=true, [28]=true }

-- Character-relative keys. run()+turn do nothing useful while locked on.
local MOVE_KEYS = { back = 'numpad2', left = 'numpad4', right = 'numpad6' }
local move_held = nil

local DEATH_KEYS = 'wait 2; setkey enter down; wait 0.2; setkey enter up; wait 1.4; '
    .. 'setkey left down; wait 0.2; setkey left up; wait 0.3; setkey enter down; wait 0.2; setkey enter up'

-- Forward declarations (tick and stop reference each other through queue/on_death)
local tick, stop

-- Job modules currently loaded (main job first, then sub job)
local mods = {}

--------------------------------------------------------------------------
-- Settings (core only; every job module keeps its own file in data/)
--------------------------------------------------------------------------
local defaults = {
    autotarget = true,
    target = '',          -- empty = closest unclaimed monster
    weaponskill = '',
    weaponskill2 = '',
    ws_tp = 1000,
    chain = false,        -- close skillchains with a partner's weaponskill instead of using the TP threshold
    chain_name = 'Ayame', -- whose weaponskills to follow
    chain_delay = 2.5,    -- seconds after their weaponskill lands before ours goes out
    nm_sound = true,      -- play a chime (hunter/nm.wav) when the priority target is first seen
    jobs_off = '',        -- job modules switched off with //hunter <job> off (their own settings are kept), e.g. 'NIN,RDM'
    assist_warp = true,   -- in assist mode, warp home with the Warp Ring when the party disbands
    assist_follow = true, -- in assist mode, follow the leader between fights
    assist = '',          -- party member whose target we fight instead of picking our own ('' = off)
    ring_endorsement = false,  -- Capacity Point bonus rings (see //hunter rings): which ones Hunter may use
    ring_trizek = false,
    ring_facility = false,
    ring_capacity = false,
    mantle = false,       -- swap in the capacity point mantle just before a kill (//hunter mantle)
    mantle_item = 'Aptitude Mantle +1',
    mantle_hpp = 15,      -- ... when the target is at or below this HP %
    mantle_gs = true,     -- tell GearSwap to leave the back slot alone while the mantle is on
    food = '',            -- food to eat from your inventory whenever the Food effect is gone ('' = off)
    trusts = true,        -- summon a Trust again when it died in a fight (the ones you had summoned when Hunter started)
    trust_mp = true,      -- release and summon Koru-Moru again when he has run out of MP (//hunter trustmp)
    gui = false,          -- the web GUI is on (//hunter gui on)
    gui_port = 8765,      -- port of the web GUI (this computer only)
    gui_token = '',       -- secret part of the web GUI address (made by hunter)
    gui_redirect = false, -- the bare web GUI address (no secret) sends you on to the full one (//hunter gui redirect on)
    nm = '',              -- priority target: this monster is picked ahead of everything else whenever it is up
    aeonic = false,       -- Aeonic mode: without Aftermath Lv.3, hold TP to 3000 and use aeonic_ws, then go back to normal
    aeonic_ws = '',       -- the weaponskill used for it (the one that gives your Aeonic weapon its Aftermath)
    mws = false,          -- Magian WS mode: hold TP near the end of the fight and land the killing blow with a weaponskill
    mws_hold = 25,        -- target HP % at or under which weaponskills stop and TP is held
    mws_kill = 10,        -- target HP % at or under which the weaponskill goes out again
    melee_range = 3.0,
    on_me_range = 12,
    scan_range = 40,
    leash = 30,
    swing_timeout = 20,   -- engaged and close, but no swing this many seconds: drop the target once and start over (0 = off)
    substring = true,
    display = {
        pos = {x = 20, y = 280},
        text = {size = 10, font = 'Consolas', stroke = {width = 1}},
        bg = {alpha = 140},
        flags = {draggable = true},
        padding = 4,
    },
}
local settings = config.load(defaults)

-- Single place that sends a command to the game's command handler.
-- //hunter movedebug: writes what Hunter decides each step to hunter/move_debug.log (and the chat window)
local move_debug = false
local last_cmd, last_cmd_at = '', 0
local last_branch, last_branch_at = '', 0
local function mdbg(msg)
    if not move_debug then return end
    windower.add_to_chat(207, 'hunter move: ' .. msg)
    pcall(function()
        local f = io.open(windower.addon_path .. 'move_debug.log', 'a')
        if f then f:write(os.date('%H:%M:%S ') .. msg .. '\n') f:close() end
    end)
end
-- Log a movement decision when it changes (or every 3 seconds while it stays the same)
local function branch(name, extra)
    if not move_debug then return end
    local t = os.clock()
    if name ~= last_branch or t - last_branch_at >= 3 then
        last_branch, last_branch_at = name, t
        mdbg(name .. (extra and (' ' .. extra) or ''))
    end
end

local function game_cmd(str)
    last_cmd, last_cmd_at = str, os.clock()
    mdbg('sent ' .. str)
    windower.chat.input(str)
end

-- The table job modules receive. Filled in further down.
-- Every settings file that is loaded is noted here so the web GUI can list and change the settings
local config_reg = {core = {settings = settings, defaults = defaults}}
local config_wrap = setmetatable({load = function(a, b)
    local s = config.load(a, b)
    if type(a) == 'string' then config_reg[a] = {settings = s, defaults = b} end
    return s
end}, {__index = config})
local core = {res = res, settings = settings, config = config_wrap, RC = {}, BUFF = {Silence = 6},
    SC_NAMES = nil, backoff_groups = {}, no_backoff = {}}

-- Compare built-in ids against the resource files and say so if they disagree.
local function reconcile(map, entries, get_id, label)
    local wanted = {}
    for name in pairs(map) do wanted[name:lower()] = name end
    local cand = {}
    for _, v in pairs(entries) do
        local key = v.en and wanted[v.en:lower()]
        local id = key and get_id(v)
        if id then
            cand[key] = cand[key] or {}
            cand[key][id] = true
        end
    end
    for name, ids in pairs(cand) do
        if not ids[map[name]] then
            local only, count = nil, 0
            for id in pairs(ids) do only, count = id, count + 1 end
            if count == 1 then
                print(('hunter: %s for %s is %d in resources (built-in was %d) - using %d')
                    :format(label, name, only, map[name], only))
                map[name] = only
            else
                print(('hunter: %s for %s is ambiguous in resources - keeping built-in %d')
                    :format(label, name, map[name]))
            end
        end
    end
end

-- Job modules register the ability recast ids and buff ids they use; each table is checked against
-- the resource files and merged into the shared ones.
function core.register_ja_recasts(map)
    pcall(reconcile, map, res.job_abilities, function(v) return v.recast_id end, 'recast id')
    for k, v in pairs(map) do core.RC[k] = v end
end

function core.register_buffs(map)
    pcall(reconcile, map, res.buffs, function(v) return v.id end, 'buff id')
    for k, v in pairs(map) do core.BUFF[k] = v end
end

-- Same, but looked up by name in the resource files, for modules that do not want to hard-code ids.
-- Names the resources do not know are skipped (and reported).
function core.register_ja_names(names)
    for _, n in ipairs(names) do
        local found
        for _, v in pairs(res.job_abilities) do
            if v.en == n then found = v break end
        end
        if found and found.recast_id then
            core.RC[n] = found.recast_id
        else
            print('hunter: ability not found in resources: ' .. n)
        end
    end
end

function core.register_buff_names(names)
    for _, n in ipairs(names) do
        local found
        for id, v in pairs(res.buffs) do
            if v.en == n then found = v.id or id break end
        end
        if found then
            core.BUFF[n] = found
        else
            print('hunter: buff not found in resources: ' .. n)
        end
    end
end

core.register_ja_recasts({['Provoke'] = 5})
local RC, BUFF = core.RC, core.BUFF

--------------------------------------------------------------------------
-- Name filter (normalised once, not per mob)
--------------------------------------------------------------------------
local filter_norm = ''
local function refresh_filter()
    local f = (settings.target or ''):lower()
    f = f:gsub('^%s+', '')
    f = f:gsub('%s+$', '')
    filter_norm = f
end
refresh_filter()

local function name_ok(mob_name)
    if filter_norm == '' then return true end
    mob_name = (mob_name or ''):lower()
    if settings.substring then
        return mob_name:find(filter_norm, 1, true) ~= nil
    end
    return mob_name == filter_norm
end

--------------------------------------------------------------------------
-- Log box
--------------------------------------------------------------------------
local log_lines = {}
local log_box = texts.new('${lines}', settings.display, settings)
log_box:hide()
local last_painted = nil

local function paint_log()
    local parts = {}
    parts[1] = string.format('hunter %s  filter="%s"  ws="%s"  wstp=%s  leash=%s',
        running and 'ON' or 'off',
        settings.target or '',
        settings.weaponskill or '',
        tostring(settings.ws_tp or 1000),
        tostring(settings.leash or 30))
    parts[2] = 'lock=' .. tostring(hunt and hunt.name or 'none')
    for _, l in ipairs(log_lines) do parts[#parts + 1] = l end
    local text = table.concat(parts, '\n')
    if text ~= last_painted then
        last_painted = text
        log_box.lines = text
    end
    log_box:show()
end

local hooks = {}   -- hooks.log is set by the web GUI to keep a copy of every line
local function chat(msg)
    if hooks.log then hooks.log(msg) end
    table.insert(log_lines, 1, msg)
    while #log_lines > 10 do
        table.remove(log_lines)
    end
    paint_log()
end

--------------------------------------------------------------------------
-- Scheduling: every queued tick is tied to the generation that queued it
--------------------------------------------------------------------------
local function queue(delay)
    local g = run_gen
    coroutine.schedule(function()
        if g ~= run_gen or not running then return end
        local ok, err = pcall(tick)
        if not ok then
            local msg = tostring(err)
            print('hunt error: ' .. msg)
            if g == run_gen and running then
                chat('ERROR: ' .. msg:sub(1, 90))
                stop()
            end
            return
        end
    end, delay)
end

-- Run fn after delay only if the same run is still active
local function later(delay, fn)
    local g = run_gen
    coroutine.schedule(function()
        if g ~= run_gen or not running then return end
        fn()
    end, delay)
end

--------------------------------------------------------------------------
-- Movement keys
--------------------------------------------------------------------------
-- Back / side-step keys only make sense while engaged and locked on the hunt target (they then circle or back
-- away while still facing it). Without a lock they just walk off in a random direction, so they are refused.
local function locked_on()
    local p = windower.ffxi.get_player()
    if not p or p.status ~= 1 or not hunt then return false end
    if p.target_locked == false then return false end   -- engaged but the lock-on is off: back / side keys go astray
    local t = windower.ffxi.get_mob_by_target('t')
    return t ~= nil and t.id == hunt.id
end

local function hold_move(dir)
    if dir and not locked_on() then dir = nil end
    if move_held == dir then return end
    if move_held then
        windower.send_command('setkey ' .. MOVE_KEYS[move_held] .. ' up')
    end
    move_held = dir
    if dir then
        windower.send_command('setkey ' .. MOVE_KEYS[dir] .. ' down')
    end
end

local function hold_back(on)
    hold_move(on and 'back' or nil)
end

--------------------------------------------------------------------------
-- Geometry / mob helpers
--------------------------------------------------------------------------
local function xy_dist(a, b)
    if not a or not b or not a.x or not b.x then return 999 end
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function dist(mob)
    if not mob or not mob.distance then return 999 end
    return math.sqrt(mob.distance)
end

-- Friendly names that sometimes share monster spawn flags
local NPC_NAMES = {
    ['register of deeds'] = true,
    ['shiftrix'] = true,
    ['temprix'] = true,
    ['emporox'] = true,
    ['coelestrox'] = true,
    ['incantrix'] = true,
    ['ethereal ingress'] = true,
}

local function is_npc_slot(mob)
    -- id % 4096 > 2047 is an NPC slot, not a monster
    return mob.id and (mob.id % 4096) > 2047
end

local function is_monster(mob, player)
    if not mob or not player then return false end
    if mob.id == player.id or mob.index == player.index then return false end
    if is_npc_slot(mob) then return false end
    if NPC_NAMES[(mob.name or ''):lower()] then return false end
    if not mob.valid_target then return false end
    if mob.spawn_type ~= 16 then return false end
    if not mob.hpp or mob.hpp <= 0 then return false end
    if dist(mob) <= 0 then return false end
    return true
end

local function party_ids()
    local ids = {}
    local party = windower.ffxi.get_party()
    if not party then return ids end
    for _, slot in pairs(party) do
        if type(slot) == 'table' and slot.mob and slot.mob.id then
            ids[slot.mob.id] = true
        end
    end
    return ids
end

local function claimed_by_other(mob, player, allies)
    local cid = mob and mob.claim_id
    if not cid or cid == 0 then return false end
    if cid == player.id then return false end
    if allies and allies[cid] then return false end
    return true
end

local function is_ally(mob, player, allies)
    if not mob then return true end
    if mob.id == player.id or mob.index == player.index then return true end
    if allies[mob.id] then return true end
    if mob.in_party or mob.in_alliance then return true end
    -- 1 = PC, 13 = fellow, 14 = Trust / alter ego
    local st = mob.spawn_type or 0
    if st == 1 or st == 13 or st == 14 then return true end
    return false
end

local function hunt_alive(player, allies)
    if not hunt then return nil end
    local mob = windower.ffxi.get_mob_by_id(hunt.id)
        or windower.ffxi.get_mob_by_index(hunt.index)
    if not mob then
        return nil, 'missing'
    end
    if mob.hpp == 0 or mob.status == 2 then
        return nil, 'dead'
    end
    if claimed_by_other(mob, player, allies) then
        return nil, 'stolen'
    end
    return mob
end

--------------------------------------------------------------------------
-- World snapshot: get_mob_array() is walked once per tick, on demand
--------------------------------------------------------------------------
-- A monster entry whose reported distance does not match its own coordinates is a stale entry (left over from before a
-- zone change or portal): a real, current monster always agrees with itself. Such entries are never picked.
local ghost_said = {}
local function stale_entry(m, me)
    if not me or not me.x or not m.x or not m.distance then return false end
    local dx, dy, dz = m.x - me.x, m.y - me.y, (m.z or 0) - (me.z or 0)
    local flat = math.sqrt(dx * dx + dy * dy)
    local full = math.sqrt(dx * dx + dy * dy + dz * dz)
    local rep = math.sqrt(m.distance)
    if rep >= flat - 3 and rep <= full + 3 then return false end
    if move_debug and (ghost_said[m.id] or 0) < os.clock() - 10 then
        ghost_said[m.id] = os.clock()
        mdbg(('ignored stale entry %s id=%s reported %.1fy but its position says %.1fy flat / %.1fy with height'):format(
            tostring(m.name), tostring(m.id), rep, flat, full))
    end
    return true
end

local function get_snap(player, allies)
    if snap_cache then return snap_cache end
    local mobs = {}
    local me = windower.ffxi.get_mob_by_target('me')
    for _, m in pairs(windower.ffxi.get_mob_array()) do
        if m and m.id and m.hpp and m.hpp > 0 and m.spawn_type == 16
            and not stale_entry(m, me)
            and not (ignored[m.id] and ignored[m.id] > os.clock())
            and m.id ~= player.id and m.index ~= player.index
            and not is_npc_slot(m)
            and not NPC_NAMES[(m.name or ''):lower()]
        then
            mobs[#mobs + 1] = m
        end
    end
    snap_cache = {player = player, allies = allies, mobs = mobs, now = os.clock()}
    return snap_cache
end

local function is_on_me(mob, player, now)
    if last_hit[mob.id] and now - last_hit[mob.id] <= 12 then return true end
    -- Claimed you / swinging at you even if the swing missed
    if mob.claim_id == player.id then return true end
    return false
end

local function pick_ascended(snap)
    local best, best_d
    local limit = settings.scan_range + range_bonus
    for _, mob in ipairs(snap.mobs) do
        if (mob.name or ''):lower():find('ascended', 1, true)
            and is_monster(mob, snap.player)
            and not claimed_by_other(mob, snap.player, snap.allies)
        then
            local d = dist(mob)
            if d > 0 and d <= limit and (not best_d or d < best_d) then
                best, best_d = mob, d
            end
        end
    end
    return best
end

-- Priority target (//hunter nm <name>): an exact (not case-sensitive) name match. Left alone if someone else claimed it.
local nm_alerted = nil   -- id of the priority target we already announced
local function pick_nm(snap)
    local want = (settings.nm or ''):lower():gsub('^%s+', ''):gsub('%s+$', '')
    if want == '' then return nil end
    local best, best_d
    local limit = settings.scan_range + range_bonus
    for _, mob in ipairs(snap.mobs) do
        if (mob.name or ''):lower() == want
            and is_monster(mob, snap.player)
            and not claimed_by_other(mob, snap.player, snap.allies)
        then
            local d = dist(mob)
            if d > 0 and d <= limit and (not best_d or d < best_d) then
                best, best_d = mob, d
            end
        end
    end
    return best
end

local function pick_hitter(snap)
    local best, best_d
    for _, mob in ipairs(snap.mobs) do
        if is_on_me(mob, snap.player, snap.now)
            and is_monster(mob, snap.player)
            and not claimed_by_other(mob, snap.player, snap.allies)
            and name_ok(mob.name)
        then
            local d = dist(mob)
            if d > 0 and d <= 20 and (not best_d or d < best_d) then
                best, best_d = mob, d
            end
        end
    end
    return best
end

-- Already in your face. Monsters only (16). No PCs, Trusts, or NPCs.
local function pick_on_me(snap)
    local best, best_d
    for _, mob in ipairs(snap.mobs) do
        if not is_ally(mob, snap.player, snap.allies)
            and name_ok(mob.name)
            and not claimed_by_other(mob, snap.player, snap.allies)
        then
            local d = dist(mob)
            if d > 0 and d <= settings.on_me_range and (not best_d or d < best_d) then
                best, best_d = mob, d
            end
        end
    end
    return best
end

local function pick_closest(snap)
    local best, best_d
    local limit = settings.scan_range + range_bonus
    local leash = (settings.leash or 30) + range_bonus
    for _, mob in ipairs(snap.mobs) do
        if is_monster(mob, snap.player)
            and name_ok(mob.name)
            and not claimed_by_other(mob, snap.player, snap.allies)
        then
            local d = dist(mob)
            if d <= limit and (not home or xy_dist(mob, home) <= leash)
                and (not best_d or d < best_d)
            then
                best, best_d = mob, d
            end
        end
    end
    return best
end

-- Target pickers (and the Trust resummon) in one table: the tick function would otherwise have too many upvalues for Lua 5.1 (limit 60)
local pk = {ascended = pick_ascended, closest = pick_closest, hitter = pick_hitter, nm = pick_nm, on_me = pick_on_me}

--------------------------------------------------------------------------
-- Hunt / movement control
--------------------------------------------------------------------------
local function reset_stuck()
    last_hunt_d = nil
    stuck_since = nil
    unstick_until = 0
    unstick_phase = nil
    hold_move(nil)
end

local function set_hunt(mob, reason)
    mdbg(('set_hunt %s (%.1fy) reason=%s from line %s'):format(tostring(mob.name), dist(mob), tostring(reason),
        tostring(debug.getinfo(2, 'l') and debug.getinfo(2, 'l').currentline)))
    if move_debug then
        -- everything the game reports about the mob, to tell a real monster from a stale list entry
        local me = windower.ffxi.get_mob_by_target('me') or {}
        local f = {}
        for _, k in ipairs({'id', 'index', 'hpp', 'status', 'spawn_type', 'entity_type', 'valid_target', 'claim_id',
            'x', 'y', 'z', 'model_size', 'race', 'is_npc', 'in_party', 'charmed', 'name_color'}) do
            local v = mob[k]
            f[#f + 1] = k .. '=' .. (type(v) == 'number' and ('%.2f'):format(v):gsub('%.00$', '') or tostring(v))
        end
        mdbg(('  mob: %s  | me: x=%.2f y=%.2f z=%.2f'):format(table.concat(f, ' '), me.x or 0, me.y or 0, me.z or 0))
    end
    hunt = {id = mob.id, index = mob.index, name = mob.name, committed = false, reason = reason}
    hunt_misses = 0
    stuck_events, stuck_best_d = 0, nil
    last_mob_dist = nil
    if range_bonus > 0 then
        chat('Scan bonus cleared')
    end
    range_bonus = 0
    range_fails = 0
    wall_swap = false
    reset_stuck()
end

local function stop_follow()
    windower.ffxi.follow()
    pcall(windower.ffxi.follow, 0)
end

local function clear_hunt()
    mdbg('clear_hunt from line ' .. tostring(debug.getinfo(2, 'l') and debug.getinfo(2, 'l').currentline))
    hunt = nil
    hunt_misses = 0
    reset_stuck()
    stop_follow()
    windower.ffxi.run(false)
end

-- Same heading math as the old Lazy TurnToTarget (FFXI ground plane).
local function heading_to(mob)
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not mob then return nil end
    local dx = mob.x - me.x
    local dy = mob.y - me.y
    return math.atan2(dx, dy) - 1.5708
end

local function face_mob(mob)
    local h = heading_to(mob)
    if h then windower.ffxi.turn(h) end
end

local function fix_facing(reason)
    if os.clock() - last_see_fix < 3 then return end
    if not locked_on() then return end   -- backing up unlocked just runs off somewhere
    last_see_fix = os.clock()
    -- Engaged lock ignores turn(). run() is forward. Hold back like the stick.
    see_fix_until = last_see_fix + 1.5
    hold_back(true)
    chat(reason or 'Facing lock')
end

local function maybe_unstick(mob)
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not mob then return false end
    if dist(mob) <= settings.melee_range + 1 then
        reset_stuck()
        return false
    end

    local now = os.clock()
    if not locked_on() then   -- the back / side-step routine needs a lock; without one, just carry on walking
        reset_stuck()
        return false
    end
    if unstick_phase and now < unstick_until then
        stop_follow()
        if unstick_phase == 'side' then
            hold_move(sidestep_sign > 0 and 'right' or 'left')
        else
            hold_move('back')
        end
        return true
    end
    if unstick_phase == 'back' and now >= unstick_until then
        sidestep_sign = -sidestep_sign
        unstick_phase = 'side'
        unstick_until = now + 1.5
        chat('Stuck - stepping aside')
        stop_follow()
        hold_move(sidestep_sign > 0 and 'right' or 'left')
        return true
    end
    if unstick_phase and now >= unstick_until then
        unstick_phase = nil
    end

    local d = dist(mob)
    -- Anchor distance at window start. Tick-to-tick jiggle does not reset.
    if not stuck_since then
        stuck_since = now
        last_hunt_d = d
    elseif last_hunt_d - d >= 1.0 then
        stuck_since = now
        last_hunt_d = d
    elseif now - stuck_since >= 2.5 then
        -- Not getting closer after several tries: it is unreachable (cliff, wall, other level). Skip it and scan again.
        if not stuck_best_d or d < stuck_best_d - 3 then stuck_best_d, stuck_events = d, 0 end
        stuck_events = stuck_events + 1
        if stuck_events >= 4 then
            chat(('Cannot reach %s - skipping it'):format(tostring(mob.name)))
            ignored[mob.id] = now + 60
            clear_hunt()
            return true
        end
        unstick_phase = 'back'
        unstick_until = now + 0.5
        stuck_since = nil
        last_hunt_d = d
        chat('Stuck - backing up')
        stop_follow()
        hold_move('back')
        return true
    end
    return false
end

local function lock_and_engage(player, mob)
    packets.inject(packets.new('incoming', 0x058, {
        ['Player'] = player.id,
        ['Target'] = mob.id,
        ['Player Index'] = player.index,
    }))
    packets.inject(packets.new('outgoing', 0x01A, {
        ['Target'] = mob.id,
        ['Target Index'] = mob.index,
        ['Category'] = 2,
        ['Param'] = 0,
    }))
    game_cmd('/attack on')
    last_engage = os.clock()
    pk.eng_d = dist(mob)
    seen_melee = false
    if hunt then hunt.committed = true end
    face_mob(mob)
end

-- Drop the current attack and re-engage the current hunt target a second later
local function reengage_later()
    later(1.0, function()
        local p = windower.ffxi.get_player()
        local m = hunt and windower.ffxi.get_mob_by_id(hunt.id)
        if p and m and m.hpp and m.hpp > 0 then
            lock_and_engage(p, m)
        end
    end)
end

local function refresh_known_ja()
    local abs = windower.ffxi.get_abilities()
    if abs and abs.job_abilities then
        local set = {}
        for _, id in pairs(abs.job_abilities) do set[id] = true end
        known_ja = set
    end
end

local function knows_ja(action_id)
    if not known_ja then refresh_known_ja() end
    return known_ja ~= nil and known_ja[action_id] == true
end

-- resonating property, closing property -> result (retail skillchain rules)
local CHAIN_PAIRS = {
    {'Impaction', 'Liquefaction', 'Liquefaction'}, {'Scission', 'Liquefaction', 'Liquefaction'},
    {'Reverberation', 'Impaction', 'Impaction'}, {'Induration', 'Impaction', 'Impaction'},
    {'Impaction', 'Detonation', 'Detonation'}, {'Compression', 'Detonation', 'Detonation'},
    {'Scission', 'Detonation', 'Detonation'}, {'Liquefaction', 'Scission', 'Scission'},
    {'Detonation', 'Scission', 'Scission'}, {'Transfixion', 'Reverberation', 'Reverberation'},
    {'Scission', 'Reverberation', 'Reverberation'}, {'Reverberation', 'Induration', 'Induration'},
    {'Induration', 'Compression', 'Compression'}, {'Transfixion', 'Compression', 'Compression'},
    {'Compression', 'Transfixion', 'Transfixion'},
    {'Liquefaction', 'Impaction', 'Fusion'}, {'Distortion', 'Fusion', 'Fusion'},
    {'Induration', 'Reverberation', 'Fragmentation'}, {'Gravitation', 'Fragmentation', 'Fragmentation'},
    {'Detonation', 'Compression', 'Gravitation'}, {'Fusion', 'Gravitation', 'Gravitation'},
    {'Transfixion', 'Scission', 'Distortion'}, {'Fragmentation', 'Distortion', 'Distortion'},
    -- level 3 and 4: order does not matter
    {'Fusion', 'Fragmentation', 'Light', both = true}, {'Gravitation', 'Distortion', 'Darkness', both = true},
    {'Light', 'Light', 'Radiance'}, {'Darkness', 'Darkness', 'Umbra'},
}
local CHAIN_RESULT = {}
for _, r in ipairs(CHAIN_PAIRS) do
    CHAIN_RESULT[r[1] .. '>' .. r[2]] = r[3]
    if r.both then CHAIN_RESULT[r[2] .. '>' .. r[1]] = r[3] end
end
local SC_NAMES = {'Radiance', 'Umbra', 'Light', 'Darkness', 'Fusion', 'Fragmentation', 'Distortion',
    'Gravitation', 'Compression', 'Liquefaction', 'Induration', 'Reverberation', 'Transfixion',
    'Scission', 'Detonation', 'Impaction'}

local chain_pending = nil     -- {fire_at=, expires=, props=, from=, ws=}: a partner weaponskill we may chain on
local chain_last = nil        -- last observed partner weaponskill (for //hunt chaininfo)

local function ws_props(ws)
    local out = {}
    for _, k in ipairs({'skillchain_a', 'skillchain_b', 'skillchain_c'}) do
        local v = ws and ws[k]
        if v and v ~= '' then out[#out + 1] = v end
    end
    return out
end

local WS_BY_NAME = nil
local function ws_by_name(name)
    if not WS_BY_NAME then
        WS_BY_NAME = {}
        for _, v in pairs(res.weapon_skills) do
            if v.en then WS_BY_NAME[v.en:lower()] = v end
        end
    end
    return name and WS_BY_NAME[name:lower()]
end

-- Returns the resulting property if a weaponskill with `mine` can close on `resonating`
local function chain_result(resonating, mine)
    for _, r in ipairs(resonating) do
        for _, m in ipairs(mine) do
            local res_prop = CHAIN_RESULT[r .. '>' .. m]
            if res_prop then return res_prop end
        end
    end
    return nil
end

-- Weaponskills (not job abilities) arrive as category 3 but some abilities do too, so the
-- game's own message text is checked: weaponskill messages contain ${weapon_skill}.
local function chain_observe(act)
    if not settings.chain or act.category ~= 3 or not act.actor_id then return end
    local actor = windower.ffxi.get_mob_by_id(act.actor_id)
    if not actor or not actor.name or not settings.chain_name
        or actor.name:lower() ~= settings.chain_name:lower() then return end
    local tg = act.targets and act.targets[1]
    local a = tg and tg.actions and tg.actions[1]
    local text = a and res.action_messages[a.message] and res.action_messages[a.message].en
    if not (text and text:find('weapon_skill', 1, true)) then return end
    local ws = res.weapon_skills[act.param]
    if not ws then return end

    local props = ws_props(ws)
    local formed = nil
    local sc_msg = a.add_effect_message
    if sc_msg and sc_msg ~= 0 and ((sc_msg >= 288 and sc_msg <= 302) or (sc_msg >= 385 and sc_msg <= 398)) then
        local sc_text = res.action_messages[sc_msg] and res.action_messages[sc_msg].en or ''
        for _, n in ipairs(SC_NAMES) do
            if sc_text:find(n, 1, true) then formed = n break end
        end
    end
    if formed then props = {formed} end

    local now = os.clock()
    chain_last = {ws = ws.en, props = props, formed = formed, at = now}
    chain_pending = {
        fire_at = now + (tonumber(settings.chain_delay) or 2.5),
        expires = now + 8,
        props = props, from = actor.name, ws = ws.en,
    }
end

-- Which of our weaponskills to send right now, or nil
local function chain_pick(player)
    local p = chain_pending
    if not p then return nil end
    local now = os.clock()
    if now > p.expires then
        chain_pending = nil
        return nil
    end
    if now < p.fire_at then return nil end
    if player.vitals.tp < 1000 then return nil end
    for _, name in ipairs({settings.weaponskill, settings.weaponskill2}) do
        if name and name ~= '' then
            local mine = ws_by_name(name)
            local result = mine and chain_result(p.props, ws_props(mine))
            if result then
                chat(('Chain: %s after %s (%s) -> %s'):format(name, p.ws, table.concat(p.props, '/'), result))
                return name
            end
        end
    end
    chat(('No chain: none of my weaponskills fits %s (%s)'):format(p.ws, table.concat(p.props, '/')))
    chain_pending = nil
    return nil
end

core.SC_NAMES = SC_NAMES

local function has_job(player, job)
    return player.main_job == job or player.sub_job == job
end

local function is_disabled(buffs)
    for id in pairs(DISABLE_BUFFS) do
        if buffs[id] then return true end
    end
    return false
end

-- Run one hook on every loaded job module; the first one that returns true wins.
local function job_off(job)
    return job ~= nil and (',' .. (settings.jobs_off or ''):upper() .. ','):find(',' .. job .. ',', 1, true) ~= nil
end
core.job_off = job_off

local function run_hook(name, ...)
    for _, m in ipairs(mods) do
        local f = m[name]
        if f and not job_off(m.job) and f(...) then return true end
    end
    return false
end

-- Magian WS mode: which stage is the target in? 'normal', 'hold' (no weaponskills, TP is saved) or 'kill'
local mws_noted = nil   -- {id=, stage=} so each stage is only announced once per monster
local function mws_stage(mob)
    if not settings.mws or not mob or not mob.hpp then return 'normal' end
    local hold = tonumber(settings.mws_hold) or 25
    local kill = tonumber(settings.mws_kill) or 10
    local stage = 'normal'
    if mob.hpp <= kill then stage = 'kill' elseif mob.hpp <= hold then stage = 'hold' end
    if stage ~= 'normal' and (not mws_noted or mws_noted.id ~= mob.id or mws_noted.stage ~= stage) then
        mws_noted = {id = mob.id, stage = stage}
        chat(('MWS: %s at %d%% HP'):format(stage == 'hold' and 'holding TP' or 'killing blow', mob.hpp))
    end
    return stage
end

-- Aeonic mode: the id of the "Aftermath: Lv.3" buff, from the game's own buff list
local AM3_BUFF = nil
for id, b in pairs(res.buffs) do
    if b.en == 'Aftermath: Lv.3' then AM3_BUFF = b.id or id end
end
local aeonic_noted = false

local function try_ws(player, mob, buffs)
    if settings.weaponskill == '' and not (settings.aeonic and (settings.aeonic_ws or '') ~= '') then return end
    local chain_ws = nil
    local stage = mws_stage(mob)
    if stage == 'hold' then return end
    -- Aeonic mode: no Aftermath Lv.3 on you -> save TP to 3000 and use the aeonic weaponskill; once it is on,
    -- everything below (chain mode or wstp) carries on as normal. Magian WS mode still comes first.
    local aeonic = stage == 'normal' and settings.aeonic and (settings.aeonic_ws or '') ~= ''
        and buffs and AM3_BUFF and not buffs[AM3_BUFF]
    if not aeonic and settings.weaponskill == '' then return end
    if aeonic then
        if player.vitals.tp < 3000 then
            if not aeonic_noted then
                aeonic_noted = true
                chat('Aeonic: no Aftermath Lv.3 - holding TP for 3000')
            end
            return
        end
    elseif stage == 'kill' then
        -- killing blow: first weaponskill only (the one the trial wants), as soon as there is TP for it
        if player.vitals.tp < (settings.ws_tp or 1000) then return end
    elseif settings.chain then
        chain_ws = chain_pick(player)
        if not chain_ws then return end
    elseif player.vitals.tp < (settings.ws_tp or 1000) then
        return
    end
    if dist(mob) > settings.melee_range then return end

    -- Job modules may put up buffs first (WAR: Berserk / Warcry). The weaponskill goes out next tick.
    if buffs and run_hook('pre_ws', player, buffs) then return true end

    local ws = aeonic and settings.aeonic_ws or chain_ws or settings.weaponskill
    if aeonic then aeonic_noted = false end
    if not aeonic and stage ~= 'kill' and not chain_ws and settings.weaponskill2 ~= '' then
        if ws_toggle == 2 then
            ws = settings.weaponskill2
            ws_toggle = 1
        else
            ws_toggle = 2
        end
    end
    game_cmd('/ws "' .. ws .. '" <t>')
    last_ws = os.clock()
    chain_pending = nil
    return true
end

-- Job abilities. Each job module supplies a priority list in mod.ja; the lists are joined (main job
-- first) and the first entry whose condition is true fires, then we stop.
--   {name=, tgt=, need=function(c), gap=2, gate=function(c), after=function(c), para=true}
--   gap  = minimum seconds since the last JA
--   gate = extra condition checked after the timing rules (jumps wait for the first swing)
--   para = still usable while paralyzed (exempt from the timing rules)
local function try_job_abilities(player, buffs)
    local recasts = windower.ffxi.get_ability_recasts()
    if not recasts then return end

    local now = os.clock()
    local c = {
        player = player, buffs = buffs, now = now, tp = player.vitals.tp,
        wstp = settings.ws_tp or 1000,
        has = function(job) return has_job(player, job) end,
        main = function(job) return player.main_job == job end,
    }
    local list = {}
    for _, m in ipairs(mods) do
        if not job_off(m.job) then
            for _, ja in ipairs(m.ja or {}) do list[#list + 1] = ja end
        end
    end

    local paralyzed = buffs[PARALYZE_BUFF]
    if paralyzed then
        for _, ja in ipairs(list) do
            if ja.para and ja.need(c) and RC[ja.name] and recasts[RC[ja.name]] == 0 then
                game_cmd('/ja "' .. ja.name .. '" ' .. ja.tgt)
                last_ja = now
                chat(ja.name .. ' (paralysis)')
                return true
            end
        end
        return
    end
    if now - last_ja < 2 then return end
    if now - last_engage < 2.5 then return end

    for _, ja in ipairs(list) do
        if not ja.para
            and now - last_ja >= (ja.gap or 2)
            and (not ja.gate or ja.gate(c))
            and ja.need(c)
            and RC[ja.name] and recasts[RC[ja.name]] == 0
        then
            game_cmd('/ja "' .. ja.name .. '" ' .. ja.tgt)
            last_ja = now
            if ja.after then ja.after(c) end
            return true
        end
    end
end

-- Only when the locked mob is opening distance: Provoke if you have it, otherwise whatever the job
-- modules offer (mod.running), e.g. Animated Flourish.
local function try_running(player, mob, buffs)
    local d = dist(mob)
    local prev = last_mob_dist
    last_mob_dist = d
    if not prev then return end
    if d <= settings.melee_range then return end
    if d < prev + 0.8 then return end
    if os.clock() - last_ja < 1.5 then return end
    local recasts = windower.ffxi.get_ability_recasts()
    if not recasts then return end

    if knows_ja(PROVOKE_ID) and recasts[RC['Provoke']] == 0 then
        game_cmd('/ja "Provoke" <t>')
        last_ja = os.clock()
        chat('Provoke (mob running)')
        face_mob(mob)
        return
    end
    if run_hook('running', player, mob, buffs, recasts) then face_mob(mob) end
end

--------------------------------------------------------------------------
-- Spell casting (shared by every job module)
--------------------------------------------------------------------------
local function reset_cast()
    cast_pending, casting_id, cast_until = nil, nil, 0
    casting_data = nil
    last_cast_end, cast_pause_until = 0, 0
    spell_fails, spell_next_try, recent_fails = {}, {}, {}
    tick_env = nil
    for _, m in ipairs(mods) do
        if m.reset then m.reset() end
    end
end

-- Spells that are tiers of one another: same name once a trailing " II" / ": Ni" is removed
local family_cache = {}
local function spell_family(id)
    if family_cache[id] then return family_cache[id] end
    local sp = res.spells[id]
    local list = {}
    if sp and sp.en then
        local function stem(n) return (n:gsub(' [IVX]+$', ''):gsub(': %a+$', '')) end
        local key = stem(sp.en)
        for gid, v in pairs(res.spells) do
            if v.en and stem(v.en) == key then list[#list + 1] = gid end
        end
    end
    family_cache[id] = list
    return list
end

-- A cast failed (interrupted, or the game never started it): back off, and
-- if failures pile up, stop trying for a while instead of standing there casting.
local function cast_failed(id, reason)
    local now = os.clock()
    -- Spells a module marks no_backoff (magic bursts) are just missed: no back-off, no retry, no effect
    -- on other casting
    if core.no_backoff[id] then
        local sp = res.spells[id]
        chat(('%s %s - missed'):format(sp and sp.en or ('spell ' .. tostring(id)), reason))
        return
    end
    local n = (spell_fails[id] or 0) + 1
    spell_fails[id] = n
    local delay = math.min(5 * 2 ^ (n - 1), 40)
    spell_next_try[id] = now + delay
    if core.backoff_groups[id] then
        for _, gid in ipairs(core.backoff_groups[id]) do spell_next_try[gid] = now + delay end
    end
    -- Every tier of the same spell waits too (Regen III interrupted: Regen II is not cast in its place,
    -- Regen III is simply tried again later)
    for _, gid in ipairs(spell_family(id)) do spell_next_try[gid] = now + delay end
    local sp = res.spells[id]
    chat(('%s %s - retry in %ds'):format(sp and sp.en or ('spell ' .. tostring(id)), reason, delay))

    recent_fails[#recent_fails + 1] = now
    while recent_fails[1] and now - recent_fails[1] > FAIL_WINDOW do
        table.remove(recent_fails, 1)
    end
    if #recent_fails >= FAIL_LIMIT then
        cast_pause_until = now + CAST_PAUSE
        recent_fails = {}
        chat(('Casting paused %ds (%d failures)'):format(CAST_PAUSE, FAIL_LIMIT))
    end
end

-- True while we should stand still for a cast of ours
local function cast_busy(now)
    if cast_pending and now - cast_pending.at > CAST_START_TIMEOUT then
        local id = cast_pending.id
        cast_pending, cast_until = nil, 0
        last_cast_end = now
        cast_failed(id, 'did not start')
    end
    return now < cast_until
end

local gui = nil    -- web GUI (gui.lua), loaded at the end
local trusts = {   -- replaced by trusts.lua further down; these do nothing if it fails to load
    snapshot = function() end, reset = function() end, resummon = function() return false end,
    note_cast = function() end, command = function() end}
-- Our own spell-casting action packets: begin (cat 8, param 24931), interrupt
-- (cat 8, param 28787) and finish (cat 4).
local function on_cast_event(act)
    local now = os.clock()
    if act.category == 8 then
        if act.param == 24931 then
            if cast_pending then
                casting_id = cast_pending.id
                casting_data = cast_pending.data
                cast_pending = nil
                local sp = res.spells[casting_id]
                cast_until = now + ((sp and sp.cast_time) or 4) + CAST_PAD
            end
        elseif act.param == 28787 then
            local id = (cast_pending and cast_pending.id) or casting_id
            cast_pending, casting_id, cast_until = nil, nil, 0
            casting_data = nil
            last_cast_end = now
            if id then cast_failed(id, 'interrupted') end
        end
    elseif act.category == 4 then
        trusts.note_cast(act.param)
        if casting_id then
            spell_fails[casting_id] = 0
            local delay = 3   -- give the buff list time to update
            for _, m in ipairs(mods) do
                if m.on_cast_finish and not job_off(m.job) then
                    local d = m.on_cast_finish(casting_id, act, casting_data, now)
                    if d then delay = d end
                end
            end
            spell_next_try[casting_id] = now + delay
        end
        cast_pending, casting_id, cast_until = nil, nil, 0
        casting_data = nil
        last_cast_end = now
    end
end

local function known_spell_set()
    if not known_spells then known_spells = windower.ffxi.get_spells() end
    return known_spells or {}
end

-- Shared "is this a good moment to start a cast" checks
-- opts.urgent skips the wait for a quiet moment (healing has to happen while you are being hit)
local function cast_ok(player, buffs, now, job, opts)
    if job and not has_job(player, job) then return false end
    if cast_busy(now) or now < cast_pause_until then return false end
    if buffs[BUFF.Silence] then return false end
    if now - last_ja < 2 or now - last_ws < 2.5 then return false end
    if now - last_cast_end < CAST_GAP then return false end
    if not (opts and opts.urgent) and now - last_hurt < CAST_QUIET then return false end
    return true
end

-- Why cast_ok would say no right now (for the debug commands); nil when casting is allowed
function core.cast_block(player, buffs, now)
    if cast_busy(now) then return 'busy casting (waiting for the game to confirm or finish)' end
    if now < cast_pause_until then return ('casting paused for %ds after failures'):format(cast_pause_until - now) end
    if buffs[BUFF.Silence] then return 'silenced' end
    if now - last_ja < 2 then return 'just used an ability' end
    if now - last_ws < 2.5 then return 'just used a weaponskill' end
    if now - last_cast_end < CAST_GAP then return 'just finished a cast' end
    if now - last_hurt < CAST_QUIET then return 'a monster hit us in the last ' .. CAST_QUIET .. 's' end
    return nil
end

core.running = function() return running end

-- Spell recasts, known spells and MP, fetched at most once per tick
function core.spell_env(player)
    if tick_env then return tick_env end
    local recasts = windower.ffxi.get_spell_recasts()
    if not recasts then return nil end
    tick_env = {recasts = recasts, known = known_spell_set(), mp = player.vitals.mp}
    return tick_env
end

-- Can the character cast this spell with the jobs it has on now? The game's own list of known spells decides what
-- is learned. Tier V spells and job point gift spells are listed above level 99 in the spell data, so for the
-- MAIN job there is deliberately no level limit up to what the list says (a plain level check blocked them).
-- A spell the main job cannot cast at all (or not yet) can still be cast through the sub job, but only up to the
-- sub job's level - that is what stops, for example, Cure V with WHM as the sub job.
local function job_can_cast(sp, job_id, level, gift_ok)
    local need = sp.levels and job_id and sp.levels[job_id]
    if not need then return false end
    return level >= need or (gift_ok and need > 99)
end

function core.usable(env, player, sp)
    if not (os.clock() >= (spell_next_try[sp.id] or 0)
        and env.known[sp.id]
        and env.mp >= (sp.mp_cost or 0)
        and env.recasts[sp.recast_id] == 0) then
        return false
    end
    if not sp.levels or not player.main_job_id then return true end   -- no level data: leave it to the game
    return job_can_cast(sp, player.main_job_id, player.main_job_level or 0, true)
        or job_can_cast(sp, player.sub_job_id, player.sub_job_level or 0, false)
end

-- Send a spell. `data` is handed back to the module's on_cast_finish when the cast completes.
function core.cast_spell(sp, target, data, label)
    -- Walking and casting do not mix: stop moving first, give the game a moment to register it, then send the spell.
    -- (Without this the character kept running until the next tick, and the cast was cancelled by the movement.)
    stop_follow()
    windower.ffxi.run(false)
    hold_move(nil)
    local now = os.clock() + CAST_STOP_DELAY
    local pending = {id = sp.id, at = now, data = data}
    cast_pending = pending
    cast_until = now + CAST_START_TIMEOUT
    local cmd = '/ma "' .. sp.en .. '" ' .. target
    coroutine.schedule(function()
        if cast_pending == pending then game_cmd(cmd) end   -- not if it was cancelled or hunter stopped meanwhile
    end, CAST_STOP_DELAY)
    if label then chat(label) end
end

core.chat = chat
core.say = function(msg)
    if hooks.log then hooks.log(msg) end
    windower.add_to_chat(207, 'hunter: ' .. msg)
end
core.game_cmd = game_cmd
core.dist = dist
core.has_job = has_job
core.knows_ja = knows_ja
core.face_mob = face_mob
core.cast_ok = cast_ok
core.cast_busy = cast_busy
core.known_spells = known_spell_set
core.hunt = function() return hunt end
core.get_last_ja = function() return last_ja end
core.set_last_ja = function(t) last_ja = t end
core.get_last_ws = function() return last_ws end
core.seen_melee = function() return seen_melee end
core.next_try = function(id) return spell_next_try[id] or 0 end


-- Trusts live in trusts.lua
do
    local path = windower.addon_path .. 'trusts.lua'
    local chunk, err = loadfile(path)
    local ok, t
    if chunk then ok, t = pcall(chunk, core, {
        res = res, settings = settings, chat = chat, get_snap = get_snap, pick_hitter = pick_hitter, dist = dist,
        cast_busy = cast_busy, cast_ok = cast_ok, last_hit = function() return last_hit end})
    else ok, t = false, err end
    if ok and type(t) == 'table' then
        trusts = t
    else
        print('hunter: trusts.lua did not load (Trust resummon is off): ' .. tostring(t))
    end
end
pk.trust = trusts.resummon

-- Magic burst lives in mb.lua (one engine for every job; the job files register how they burst).
-- If it does not load, bursting is off and the job files still load.
do
    local path = windower.addon_path .. 'mb.lua'
    local chunk, err = loadfile(path)
    local ok, m
    if chunk then ok, m = pcall(chunk, core) else ok, m = false, err end
    if ok and type(m) == 'table' then
        core.mb = m
        core.mb_module = m
    else
        print('hunter: mb.lua did not load (magic burst is off): ' .. tostring(m))
        core.mb = {register = function() end, busy = function() return false end,
                   nuke_picker = function() return function() return nil end end,
                   standard_names = function() return nil end}
    end
end

-- Assist mode: when the leader is fighting and we are not, /assist them. The target that gives us is then
-- adopted by the normal "<t> is source of truth" step in the tick. Returns true when it sent the command.
local assist_last = 0
local function assist_leader()
    local want = (settings.assist or ''):lower()
    if want == '' then return nil end
    local party = windower.ffxi.get_party()
    if not party then return nil end
    for _, slot in pairs(party) do
        if type(slot) == 'table' and slot.name and slot.name:lower() == want and slot.mob then
            return slot
        end
    end
end
pk.assist = function(player, now)
    if player.status == 1 or hunt or now - assist_last < 2 then return false end
    local slot = assist_leader()
    if slot and slot.mob.status == 1 and slot.mob.distance and slot.mob.distance < 50 * 50 then
        assist_last = now
        game_cmd('/assist ' .. slot.name)
        return true
    end
    return false
end
-- Assist mode: when the leader is no longer in the party (it was seen earlier, and has been gone 5 seconds with
-- no fight going on), equip the Warp Ring, wait 10 seconds, and use it. Returns true while that is under way.
local warp = {seen = nil, gone = nil, busy_until = 0, done = false}
pk.warp = function(player, now)
    if now < warp.busy_until then return true end
    local want = (settings.assist or ''):lower()
    if want == '' or not settings.assist_warp then warp.seen = nil return false end
    if assist_leader() then
        warp.seen, warp.gone, warp.done = want, nil, false
        return false
    end
    if warp.seen ~= want or warp.done then return false end
    local party = windower.ffxi.get_party()
    if not (party and party.p0 and party.p0.name) then return false end   -- no party data (zoning)
    if player.status == 1 or hunt then warp.gone = nil return false end   -- finish the fight first
    warp.gone = warp.gone or now
    if now - warp.gone < 5 then return false end
    warp.done = true
    warp.busy_until = now + 30
    chat('Party disbanded - equipping the Warp Ring, warping home in 10 seconds')
    windower.send_command('gs disable right_ring')   -- keep GearSwap (if loaded) from swapping it back
    game_cmd('/equip ring2 "Warp Ring"')
    later(10, function()
        game_cmd('/item "Warp Ring" <me>')
        later(15, function() windower.send_command('gs enable right_ring') end)
    end)
    return true
end
-- Between fights: walk toward the leader so we are in range when they engage. Returns true while moving.
pk.follow = function(player)
    if not settings.assist_follow or player.status == 1 or hunt then return false end
    local slot = assist_leader()
    if slot and slot.mob.status ~= 1 and slot.mob.distance and slot.mob.distance > 5 * 5 then
        windower.ffxi.follow(slot.mob.index)
        return true
    end
    return false
end

-- Food: when the Food effect is gone, eat the chosen item from the inventory (only the main inventory bag
-- can be used from). Returns true while eating, so Hunter stands still for a moment.
core.register_buff_names({'Food'})
local eat = {id = nil, name = nil, last = 0, until_t = 0, empty = false}
local function food_item_id(name)
    local want = name:lower()
    for id, v in pairs(res.items) do
        if (v.en and v.en:lower() == want) or (v.enl and v.enl:lower() == want) then return v.id or id, v.en end
    end
end
local function food_count(id)
    local bag = windower.ffxi.get_items('inventory')
    local n = 0
    if bag then
        for _, v in ipairs(bag) do
            if type(v) == 'table' and v.id == id then n = n + (v.count or 1) end
        end
    end
    return n
end
pk.food = function(player, buffs, now)
    if now < eat.until_t then return true end
    local want = settings.food or ''
    if want == '' or not core.BUFF['Food'] then return false end
    if buffs[core.BUFF['Food']] then return false end
    if now - eat.last < 20 then return false end
    if eat.name ~= want then eat.id, eat.name, eat.empty, eat.bad = food_item_id(want), want, false, false end
    if eat.bad then return false end
    if not eat.id then
        eat.bad = true
        chat('Food: "' .. want .. '" is not an item the game knows. Check the spelling (//hunter food <name>)')
        return false
    end
    eat.last = now
    if food_count(eat.id) == 0 then
        -- Out of food: say so once, then keep checking quietly every 20 seconds so it starts again after a restock
        if not eat.empty then chat('Food: no ' .. want .. ' left in your inventory') end
        eat.empty = true
        return false
    end
    eat.empty = false
    eat.until_t = now + 4
    game_cmd('/item "' .. want .. '" <me>')
    chat('Eating ' .. want)
    return true
end

--------------------------------------------------------------------------
-- Capacity Point bonus rings
--------------------------------------------------------------------------
-- When no capacity point bonus (Commitment / Dedication) is active and nothing is going on, equip the next ring that is
-- ready in the Ring2 slot, wait out its use delay, use it, and put the ring that was there back. A new bonus replaces
-- the old one, so nothing is used while one is still active. Order: the two rechargeable rings first (Endorsement +200%,
-- Trizek +150%, both once every 2 hours), then the rings with limited charges (Facility +150%, Capacity +50%).
-- The ring numbers (charges, reuse, 5 second use delay) are on bg-wiki. How the game reports charges and reuse comes from
-- Windower's extdata library; //hunter rings prints what it reports for each ring.
local RINGS = {
    {key = 'endorsement', name = 'Endorsement Ring', limited = false},
    {key = 'trizek', name = 'Trizek Ring', limited = false},
    {key = 'facility', name = 'Facility Ring', limited = true},
    {key = 'capacity', name = 'Capacity Ring', limited = true},
}
local RING_BAGS = {'inventory', 'wardrobe', 'wardrobe2', 'wardrobe3', 'wardrobe4', 'wardrobe5', 'wardrobe6',
    'wardrobe7', 'wardrobe8'}   -- the bags an item can be equipped from
-- Windower's extdata reports the reuse time 5 hours (18000 s) early; other addons add this back (MyHome, a Japanese
-- Windower guide). I could not confirm it for other time zones, so //hunter rings prints the raw numbers.
local RING_TIME_FIX = 18000
local RING_WAIT = 8        -- seconds after equipping before it is used (the ring's use delay is 5; 6 was too short, the game refused it)
local ring = {st = nil, next_check = 0, failed = {}, ids = nil, ext = nil}

local function ring_ext()
    if ring.ext == nil then
        local ok, lib = pcall(require, 'extdata')
        ring.ext = ok and lib or false
    end
    return ring.ext or nil
end

local function ring_buff_ids()
    if not ring.ids then
        ring.ids = {}
        for id, v in pairs(res.buffs) do
            if v.en == 'Commitment' or v.en == 'Dedication' then ring.ids[v.id or id] = true end
        end
    end
    return ring.ids
end

local function ring_bonus_active(buffs)
    for id in pairs(ring_buff_ids()) do
        if buffs[id] then return true end
    end
    return false
end

-- Where the ring is: bag name, slot index, item table (only bags it can be equipped from)
local function ring_find(r)
    r.id = r.id or food_item_id(r.name)
    if not r.id then return nil end
    for _, bag in ipairs(RING_BAGS) do
        local ok, items = pcall(windower.ffxi.get_items, bag)
        if ok and type(items) == 'table' then
            for i = 1, (items.max or 80) do
                local v = items[i]
                if type(v) == 'table' and v.id == r.id then return bag, i, v end
            end
        end
    end
    return nil
end

-- charges left (nil = unknown) and seconds until it can be used again (0 = now) from the extdata library
local function ring_state(item)
    local lib = ring_ext()
    if not lib then return nil, 0, nil end
    local ok, e = pcall(lib.decode, item)
    if not ok or type(e) ~= 'table' or e.type ~= 'Enchanted Equipment' then return nil, 0, e end
    local wait = 0
    if e.next_use_time then wait = math.max(0, e.next_use_time + RING_TIME_FIX - os.time()) end
    return e.charges_remaining, wait, e
end

local function ring_worn()   -- name of what is in the Ring2 slot (nil = empty)
    local eq = windower.ffxi.get_items('equipment')
    if not eq or not eq.right_ring or eq.right_ring == 0 then return nil end
    local it = windower.ffxi.get_items(eq.right_ring_bag, eq.right_ring)
    local def = it and it.id and res.items[it.id]
    return def and def.en
end

local function ring_depleted(r)
    settings['ring_' .. r.key] = false
    settings:save()
    chat(r.name .. ' is out of charges - switched off')
end

local function ring_finish(now)
    local st = ring.st
    ring.st = nil
    ring.next_check = now + 5
    if st and st.used and st.r.limited then
        local _, _, item = ring_find(st.r)
        if item then
            local charges = ring_state(item)
            if charges and charges <= 0 then ring_depleted(st.r) end
        end
    end
end

pk.rings = function(player, buffs, now)
    local st = ring.st
    if not st then
        if now < ring.next_check then return false end
        ring.next_check = now + 2
        local any = false
        for _, r in ipairs(RINGS) do any = any or settings['ring_' .. r.key] end
        if not any or player.status ~= 0 or cast_busy(now) or ring_bonus_active(buffs) then return false end
        for _, r in ipairs(RINGS) do
            if settings['ring_' .. r.key] and now - (ring.failed[r.key] or -1e9) > 600 then
                local bag, _, item = ring_find(r)
                if not item then
                    ring.failed[r.key] = now
                    chat(r.name .. ': not in your inventory or wardrobes (it cannot be used from a satchel, sack or case)')
                else
                    local charges, wait = ring_state(item)
                    if charges and charges <= 0 then
                        ring_depleted(r)
                    elseif wait <= RING_WAIT then
                        local orig = ring_worn()
                        ring.st = {r = r, orig = (orig ~= r.name) and orig or nil, at = now, start = now,
                            stage = (orig == r.name) and 'wait' or 'equip'}
                        if ring.st.stage == 'equip' then game_cmd('/equip ring2 "' .. r.name .. '"') end
                        chat('Capacity bonus: using ' .. r.name)
                        return true
                    end
                end
            end
        end
        ring.next_check = now + 30   -- nothing ready: look again in a while
        return false
    end

    -- A monster got to us: put the ring back and let go of the rest
    if (player.status == 1 or last_hurt > st.start) and st.stage ~= 'restore' and st.stage ~= 'restoring' then st.stage, st.at = 'restore', now end

    if st.stage == 'equip' then
        if ring_worn() == st.r.name then st.stage, st.at = 'wait', now
        elseif now - st.at > 8 then
            ring.failed[st.r.key] = now
            chat(st.r.name .. ' could not be equipped (Ring2 holds: ' .. tostring(ring_worn()) .. ') - will try again later')
            st.stage = 'restore'
        end
    elseif st.stage == 'wait' then
        if now - st.at >= RING_WAIT then
            game_cmd('/item "' .. st.r.name .. '" <me>')
            st.stage, st.at = 'use', now
        end
    elseif st.stage == 'use' then
        if ring_bonus_active(buffs) then
            st.used = true
            chat(st.r.name .. ' is active')
            st.stage = 'restore'
        elseif now - st.at > 10 then
            ring.failed[st.r.key] = now
            chat(st.r.name .. ' did not take effect (recharging?) - will try again later')
            st.stage = 'restore'
        end
    end
    if st.stage == 'restore' then
        if st.orig and ring_worn() ~= st.orig then
            game_cmd('/equip ring2 "' .. st.orig .. '"')
            st.stage, st.at = 'restoring', now
        else
            ring_finish(now)
            return false
        end
    elseif st.stage == 'restoring' then
        if ring_worn() == st.orig then
            ring_finish(now)
            return false
        elseif now - st.at > 6 then
            chat('Could not put ' .. tostring(st.orig) .. ' back on - check your ring slot')
            ring_finish(now)
            return false
        end
    end
    return true
end

-- Capacity Point mantle: worn only for the last part of a kill (the bonus is given when the monster dies)
--------------------------------------------------------------------------
local mantle = {on = false, orig = nil, at = 0, tgt = nil, gs = false}

-- Is GearSwap loaded? Windower's addon list (windower.addons.list, from a Windower staff post; if the call does not
-- work here it is assumed to be loaded, which is what the setting alone would say)
local function gearswap_loaded()
    local ok, list = pcall(function() return windower.addons.list() end)
    if not ok or type(list) ~= 'table' then return true end
    for k, v in pairs(list) do
        if tostring(k):lower() == 'gearswap' or tostring(v):lower() == 'gearswap' then return true end
    end
    return false
end

local function back_worn()   -- name of what is in the back slot (nil = empty), then which bag and slot it is in
    local eq = windower.ffxi.get_items('equipment')
    if not eq or not eq.back or eq.back == 0 then return nil end
    local it = windower.ffxi.get_items(eq.back_bag, eq.back)
    local def = it and it.id and res.items[it.id]
    return def and def.en, eq.back_bag, eq.back
end

-- Put the original back piece on again. It is equipped by its exact bag and slot (not by name, so a second cape with
-- the same name, such as one augmented for another job, cannot be picked instead), and checked again afterwards.
local function mantle_put_back()
    local r = mantle.restore
    if not r then return end
    local cur, bag, idx = back_worn()
    if cur == r.name and bag == r.bag and idx == r.idx then mantle.restore = nil return end
    r.tries = (r.tries or 0) + 1
    if r.tries > 4 then
        chat('Could not put ' .. r.name .. ' back on - check your back slot')
        mantle.restore = nil
        return
    end
    local ok = pcall(function() windower.ffxi.set_equip(r.idx, 15, r.bag) end)
    if not ok or r.tries > 2 then game_cmd('/equip back "' .. r.name .. '"') end
    mantle.check_at = os.clock() + 1.5
end

local function mantle_restore()
    if mantle.gs then windower.send_command('gs enable back') end
    if mantle.orig then
        mantle.restore = {name = mantle.orig, bag = mantle.orig_bag, idx = mantle.orig_idx}
        mantle_put_back()
    end
    mantle.on, mantle.orig, mantle.gs, mantle.tgt = false, nil, false, nil
end

pk.mantle_stop = function()
    if mantle.on then mantle_restore() end
end

pk.mantle = function(player, now)
    if mantle.restore and now >= (mantle.check_at or 0) then mantle_put_back() end
    if mantle.on then
        local t = windower.ffxi.get_mob_by_target('t')
        if player.status ~= 1 or not t or t.id ~= mantle.tgt or (t.hpp or 0) <= 0 or now - mantle.at > 180 then
            mantle_restore()
        end
        return
    end
    if not settings.mantle or player.status ~= 1 or cast_busy(now) then return end
    if now < (mantle.retry or 0) then return end
    local t = windower.ffxi.get_mob_by_target('t')
    if not t or t.spawn_type ~= 16 or not t.hpp or t.hpp <= 0 or t.hpp > (settings.mantle_hpp or 15) then return end
    local name = settings.mantle_item
    local cur, cbag, cidx = back_worn()
    if cur == name then mantle.retry = now + 5 return end   -- already wearing it
    if not ring_find({name = name}) then
        mantle.retry = now + 600
        chat(name .. ': not in your inventory or wardrobes - mantle swap skipped for 10 minutes')
        return
    end
    mantle.on, mantle.orig, mantle.at, mantle.tgt = true, cur, now, t.id
    mantle.orig_bag, mantle.orig_idx, mantle.restore = cbag, cidx, nil
    mantle.gs = settings.mantle_gs and gearswap_loaded() or false
    if mantle.gs then windower.send_command('gs disable back') end
    game_cmd('/equip back "' .. name .. '"')
end

local function ring_report()
    local active = ring_bonus_active((function()
        local b, p = {}, windower.ffxi.get_player()
        for _, id in ipairs(p and p.buffs or {}) do b[id] = true end
        return b
    end)())
    chat('Capacity bonus is ' .. (active and 'active' or 'not active') .. ' right now')
    -- every status effect on you with its id, the ones Hunter counts as a capacity bonus marked with *
    local names = {}
    local p = windower.ffxi.get_player()
    for _, id in ipairs(p and p.buffs or {}) do
        if id and id ~= 255 then
            local v = res.buffs[id]
            names[#names + 1] = (ring_buff_ids()[id] and '*' or '') .. (v and v.en or '?') .. ' (' .. id .. ')'
        end
    end
    chat('Status effects: ' .. (#names > 0 and table.concat(names, ', ') or 'none'))
    for _, r in ipairs(RINGS) do
        local bag, _, item = ring_find(r)
        local line = ('%s: %s'):format(r.name, settings['ring_' .. r.key] and 'ON' or 'off')
        if not item then
            line = line .. ' - not in inventory or wardrobes'
        else
            local charges, wait, e = ring_state(item)
            line = line .. (' - in %s, charges %s, ready in %ds'):format(bag, tostring(charges), wait)
            if not e then line = line .. ' (extdata could not read it)'
            elseif e.next_use_time then line = line .. (' [raw next_use_time %d, now %d]'):format(e.next_use_time, os.time()) end
        end
        chat(line)
    end
end

--------------------------------------------------------------------------
-- Job modules
--------------------------------------------------------------------------
local loaded_jobs = {}   -- job -> module table (or false when there is no file)

local function load_job(job)
    if not job or job == '' or job == 'NONE' then return nil end
    if loaded_jobs[job] ~= nil then return loaded_jobs[job] or nil end
    local path = windower.addon_path .. 'jobs/' .. job .. '.lua'
    if not windower.file_exists(path) then
        loaded_jobs[job] = false
        return nil
    end
    local chunk, err = loadfile(path)
    local ok, mod
    if chunk then
        ok, mod = pcall(chunk, core)
    else
        ok, mod = false, err
    end
    if not ok or type(mod) ~= 'table' then
        print('hunter: could not load jobs/' .. job .. '.lua: ' .. tostring(mod))
        loaded_jobs[job] = false
        return nil
    end
    mod.job = job
    loaded_jobs[job] = mod
    return mod
end

local function load_jobs()
    mods = {}
    local p = windower.ffxi.get_player()
    if not p then return end
    local main, sub = load_job(p.main_job), load_job(p.sub_job)
    if main then mods[#mods + 1] = main end
    if sub and sub ~= main then mods[#mods + 1] = sub end
    -- Higher priority first (NIN puts shadows up before other buffs); main job first otherwise
    for i, m in ipairs(mods) do m.order = i end
    table.sort(mods, function(a, b)
        local pa, pb = a.priority or 0, b.priority or 0
        if pa ~= pb then return pa > pb end
        return a.order < b.order
    end)
    if core.mb_module then table.insert(mods, 1, core.mb_module) end   -- the magic burst engine goes first
end

local function job_names()
    local names = {}
    for _, m in ipairs(mods) do names[#names + 1] = m.job end
    return #names > 0 and table.concat(names, ' + ') or 'none'
end

--------------------------------------------------------------------------
-- Death handling (one copy)
--------------------------------------------------------------------------
local function on_death()
    if not running then return end
    chat('Died - stopping.')
    stop()
    windower.send_command(DEATH_KEYS)
end

--------------------------------------------------------------------------
-- Main loop
--------------------------------------------------------------------------
tick = function()
    snap_cache = nil
    tick_env = nil

    local player = windower.ffxi.get_player()
    if not player then
        queue(1)
        return
    end

    local hpp = (player.vitals and player.vitals.hpp) or player.hpp or 1
    if hpp == 0 or player.status == 2 or player.status == 3 then
        on_death()
        return
    end

    -- Buff set, built once per tick
    local buffs = {}
    if player.buffs then
        for _, id in ipairs(player.buffs) do buffs[id] = true end
    end

    if is_disabled(buffs) then
        last_cast_tick = os.clock()   -- asleep/stunned is not a stall: the not-swinging timer restarts on waking
        stop_follow()
        windower.ffxi.run(false)
        queue(1)
        return
    end

    local now = os.clock()

    -- A cast of ours is in progress: stand still and let it finish (moving cancels it)
    if cast_busy(now) then
        last_cast_tick = now       -- casting is not a stall: restart the not-swinging timer
        stop_follow()
        windower.ffxi.run(false)
        hold_move(nil)
        queue(0.4)
        return
    end

    pk.mantle(player, now)

    -- Food: eat again when the Food effect has worn off
    if pk.rings(player, buffs, now) then
        stop_follow()
        windower.ffxi.run(false)
        hold_move(nil)
        queue(0.5)
        return
    end

    if pk.food(player, buffs, now) then
        stop_follow()
        windower.ffxi.run(false)
        hold_move(nil)
        queue(0.5)
        return
    end

    for id, when in pairs(last_hit) do
        if now - when > 12 then last_hit[id] = nil end
    end
    local allies = party_ids()
    -- Assist mode: the leader picks the targets, so none of the automatic picking or walking home applies
    local assisting = (settings.assist or '') ~= ''
    local auto = settings.autotarget and not assisting

    local mob, why = hunt_alive(player, allies)

    if hunt and not mob then
        if why == 'dead' then
            chat('Kill ' .. (hunt.name or '?'))
            clear_hunt()
        elseif why == 'stolen' then
            chat('Lost claim on ' .. (hunt.name or '?'))
            if player.status == 1 then
                game_cmd('/attack off')
            end
            clear_hunt()
        else
            hunt_misses = hunt_misses + 1
            if hunt_misses >= 5 and player.status ~= 1 then   -- also when committed: a mob that vanished after we tried to engage it
                chat('Dropped stale lock on ' .. (hunt.name or '?'))
                clear_hunt()
            end
        end
    elseif mob then
        hunt_misses = 0
    end

    -- Trusts that died in the last fight are summoned again before the next target is picked
    if pk.trust(player, buffs, now, allies) then
        stop_follow()
        windower.ffxi.run(false)
        hold_move(nil)
        queue(0.5)
        return
    end

    -- Game <t> is source of truth when we are fighting or something just tagged us
    do
        local t = windower.ffxi.get_mob_by_target('t')
        if t and t.hpp and t.hpp > 0 and not is_npc_slot(t)
            and t.spawn_type == 16
            and not (ignored[t.id] and ignored[t.id] > os.clock())
            and not claimed_by_other(t, player, allies)
        then
            local adopt = false
            -- Assist mode: only a mob the party has actually claimed (the leader has started the fight, not just targeted it)
            local assist_ok = not assisting or (t.claim_id and t.claim_id ~= 0 and allies[t.claim_id])
            -- Do not steal Lock while engaged; same-name adds change <t> and we freeze
            -- (not for a few seconds after a desync reset: that /attack off makes us "not engaged", but the
            -- monster we were fighting is still on us and the re-engage on it is about to run)
            if player.status ~= 1 and hunt and t.id ~= hunt.id
                and os.clock() - last_reset > 4
                and dist(t) <= settings.on_me_range
                and name_ok(t.name) then
                adopt = true
            elseif player.status ~= 1 and not hunt then
                adopt = name_ok(t.name)
            end
            if not assist_ok then adopt = false end
            if adopt then
                set_hunt(t)
                hunt.committed = (player.status == 1)
                hunt_misses = 0
                reset_stuck()
                hold_move(nil)
                see_fix_until = 0
                mob = t
                chat(('Lock %s (%.1fy)'):format(t.name, dist(t)))
            end
        end
    end

    -- If we drifted out and have no lock, walk back toward the start point
    if home and not hunt and player.status ~= 1 and not assisting then
        local me = windower.ffxi.get_mob_by_target('me')
        if me and xy_dist(me, home) > (settings.leash or 30) then
            local hx = math.atan2(home.x - me.x, home.y - me.y) - 1.5708
            branch('walk home (no lock, past the leash)', ('%.1fy from start'):format(xy_dist(me, home)))
            windower.ffxi.run(hx)
            queue(0.5)
            return
        end
    end

    -- Not engaged yet and the game keeps answering "too far away" to /attack (target on the other side of something,
    -- or otherwise not attackable from here): skip it for a minute and look for another one
    -- (checked against the game right now: we may have engaged since this tick started)
    local now_p = windower.ffxi.get_player()
    if wall_swap and now_p and now_p.status == 1 then
        wall_swap = false
        range_fails = 0
    end
    if wall_swap and hunt and player.status ~= 1 then
        chat(('Cannot engage %s - skipping it'):format(tostring(hunt.name)))
        ignored[hunt.id] = os.clock() + 60
        clear_hunt()
        mob = nil
        wall_swap = false
        range_fails = 0
    end

    -- Through-wall lock: out of range x3 and we are not connecting,
    -- drop it for whatever is actually hitting us.
    if wall_swap and hunt and player.status == 1 then
        local hitter = pk.hitter(get_snap(player, allies))
        if hitter and hitter.id ~= hunt.id then
            chat('Out of range - switch to ' .. (hitter.name or '?'))
            game_cmd('/attack off')
            set_hunt(hitter, 'hitter')
            mob = hitter
            range_fails = 0
            wall_swap = false
            last_reset = os.clock()
            reengage_later()
        else
            wall_swap = false
            range_fails = 0
        end
    end

    -- Hold the current lock while it is still a live fight. Piles were
    -- stealing every tick (hitter / closer / desync /attack off loop).
    local lock_held = false
    if hunt and not wall_swap then
        local held = windower.ffxi.get_mob_by_id(hunt.id)
        if held and held.hpp and held.hpp > 0 and dist(held) <= 20 then
            lock_held = true
            mob = held
        end
    end

    -- Priority target (NM): beats everything else, but like the others only between fights, never while engaged
    if (settings.nm or '') ~= '' then
        local nm = pk.nm(get_snap(player, allies))
        if nm and nm.id ~= nm_alerted then   -- once per spawn, even while still fighting a placeholder
            nm_alerted = nm.id
            chat(('Priority target spotted: %s (%.1fy)'):format(nm.name, dist(nm)))
            if settings.nm_sound then
                pcall(windower.play_sound, windower.addon_path .. 'nm.wav')
            end
        end
    end
    if player.status ~= 1 and auto and (settings.nm or '') ~= '' then
        local nm = pk.nm(get_snap(player, allies))
        if nm and (not hunt or hunt.id ~= nm.id) then
            set_hunt(nm, 'nm')
            reset_stuck()
            hold_move(nil)
            mob = nm
            chat(('Lock %s (%.1fy) - priority target'):format(nm.name, dist(nm)))
        end
    end

    -- Ascended can still steal. Adds cannot.
    if player.status ~= 1 and auto and not (hunt and hunt.reason == 'nm') then
        local asc = pk.ascended(get_snap(player, allies))
        if asc and (not hunt or hunt.id ~= asc.id) then
            set_hunt(asc, 'ascended')
            reset_stuck()
            hold_move(nil)
            mob = asc
            chat(('Lock %s (%.1fy) - Ascended'):format(asc.name, dist(asc)))
        end
    end

    if (not lock_held) and player.status ~= 1 and auto
        and (not hunt or not (hunt.name or ''):lower():find('ascended', 1, true))
        and not (hunt and hunt.reason == 'nm')
    then
        local hitter = pk.hitter(get_snap(player, allies))
        if hitter and (not hunt or hitter.id ~= hunt.id) then
            set_hunt(hitter, 'hitter')
            reset_stuck()
            hold_move(nil)
            mob = hitter
            chat(('Lock %s (%.1fy) - hitting me'):format(hitter.name, dist(hitter)))
        end
    end

    -- Never pick a new mob while the server says we are engaged
    if (not lock_held) and player.status ~= 1 and auto then
        local snap = get_snap(player, allies)
        if not hunt then
            mob = pk.on_me(snap) or pk.closest(snap)
            if mob then
                set_hunt(mob)
                chat(('Lock %s (%.1fy)'):format(mob.name, dist(mob)))
            end
        else
            -- Never steal a "hitting me" lock for a quiet closer mob
            if hunt.reason ~= 'hitter' and hunt.reason ~= 'ascended' and hunt.reason ~= 'nm' then
                local closer = pk.on_me(snap) or pk.hitter(snap)
                if closer and closer.id ~= hunt.id then
                    local cur_mob = windower.ffxi.get_mob_by_id(hunt.id)
                    local d_new, d_old = dist(closer), cur_mob and dist(cur_mob) or 999
                    if d_new + 2 < d_old then
                        set_hunt(closer, 'hitter')
                        mob = closer
                        chat(('Closer lock %s (%.1fy)'):format(closer.name, d_new))
                    end
                end
            end
        end
    end

    -- No lock yet: grow scan anywhere, not only at the tether
    if not hunt and player.status ~= 1 and auto then
        if os.clock() - last_range_bump >= 2 then
            range_bonus = math.min(range_bonus + 5, 40)
            last_range_bump = os.clock()
            chat(('No target - scan %dy'):format((settings.scan_range or 40) + range_bonus))
            local snap = get_snap(player, allies)
            mob = pk.on_me(snap) or pk.closest(snap)
            if mob then
                set_hunt(mob)
                chat(('Lock %s (%.1fy)'):format(mob.name, dist(mob)))
            end
        end
    end

    -- Assist mode: warp home when the party has disbanded
    if assisting and pk.warp(player, now) then
        stop_follow()
        windower.ffxi.run(false)
        hold_move(nil)
        queue(1)
        return
    end

    -- Assist mode: take the leader's target
    if assisting and pk.assist(player, now) then
        queue(0.5)
        return
    end

    -- Job modules: keep buffs up before a pull and between fights, while nothing is close
    if player.status ~= 1 and (not mob or dist(mob) > 12)
        and run_hook('idle', player, mob, buffs, now)
    then
        branch('idle hook acted (a module cast or buff), standing still')
        stop_follow()
        windower.ffxi.run(false)
        hold_move(nil)
        queue(0.5)
        return
    end

    -- Assist mode: catch up with the leader between fights
    if assisting and pk.follow(player) then
        hold_move(nil)
        queue(0.5)
        return
    end

    -- Nothing to fight: walk back to the start point so we find a new pack
    if not hunt and not mob and home and player.status ~= 1 and not assisting then
        local me = windower.ffxi.get_mob_by_target('me')
        if me and xy_dist(me, home) > 2 then
            local hx = math.atan2(home.x - me.x, home.y - me.y) - 1.5708
            branch('walk home (nothing to fight)', ('%.1fy from start'):format(xy_dist(me, home)))
            hold_move(nil)
            windower.ffxi.run(hx)
            queue(0.5)
            return
        end
    end

    if mob then
        if (see_fix_until > 0 or unstick_phase) and not locked_on() then
            see_fix_until = 0
            reset_stuck()
        end
        if os.clock() < see_fix_until then
            stop_follow()
            hold_back(true)
            queue(0.3)
            return
        end
        hold_back(false)
        if unstick_phase and os.clock() < unstick_until then
            stop_follow()
            if unstick_phase == 'side' then
                hold_move(sidestep_sign > 0 and 'right' or 'left')
            else
                hold_move('back')
            end
            queue(0.3)
            return
        elseif maybe_unstick(mob) then
            queue(0.3)
            return
        else
            stop_follow()
            local h = heading_to(mob)
            if dist(mob) > settings.melee_range then
                branch('walk to target', ('%s %.1fy, status %s'):format(tostring(mob.name), dist(mob), tostring(player.status)))
                if h then windower.ffxi.run(h) end
                if player.status == 1 then
                    try_running(player, mob, buffs)
                elseif (os.clock() - last_engage) > 1.5 then
                    -- Do not /attack from farther than the game allowed a moment ago: wait until we are clearly closer
                    -- (and probe again every 4 seconds in case we are not getting closer, e.g. a wall)
                    local tf = pk.toofar
                    local d = dist(mob)
                    if not tf or tf.id ~= mob.id or d <= tf.d - 1 or (os.clock() - last_engage) > 4 then
                        pk.eng_d = d
                        lock_and_engage(player, mob)
                    end
                end
            else
                windower.ffxi.run(false)
                if h then windower.ffxi.turn(h) end
                last_mob_dist = dist(mob)
                local swing_to = tonumber(settings.swing_timeout) or 20
                local stalled = player.status == 1 and hunt and swing_to > 0
                    and not is_disabled(buffs)
                    and os.clock() - last_swing_drop > 45
                    and os.clock() - math.max(last_connect, last_engage, last_cast_tick) > swing_to
                if player.status ~= 1 then
                    lock_and_engage(player, mob)
                elseif stalled then
                    -- Engaged and close, but nothing of ours has landed or missed for a while:
                    -- we are stuck on something we cannot hit (unseen, behind a wall, wrong target).
                    -- A monster we have already fought, or that is claimed by us or the party, is worth engaging again
                    -- instead of walking away from it: once, or up to 3 times when it is claimed (we landed a hit, so
                    -- it is a real fight that glitched). The count starts over for a new fight (ids are reused).
                    local st = pk.stall
                    if not st or st.id ~= hunt.id or os.clock() - st.at > 120 then
                        st = {id = hunt.id, n = 0}
                        pk.stall = st
                    end
                    st.at = os.clock()
                    local claimed = mob.claim_id and mob.claim_id ~= 0
                        and (mob.claim_id == player.id or allies[mob.claim_id])
                    if (seen_melee or claimed) and st.n < (claimed and 3 or 1) then
                        st.n = st.n + 1
                        chat(('Not swinging for %ds - re-engaging %s'):format(swing_to, hunt.name or '?'))
                        last_swing_drop = os.clock()
                        last_connect = os.clock()
                        game_cmd('/attack off')
                        reengage_later()
                        queue(1)
                        return
                    end
                    chat(('Not swinging for %ds - dropping %s'):format(swing_to, hunt.name or '?'))
                    ignored[hunt.id] = os.clock() + 60
                    last_swing_drop = os.clock()
                    game_cmd('/attack off')
                    clear_hunt()
                    last_connect = os.clock()
                    queue(1)
                    return
                else
                    local tnow = windower.ffxi.get_mob_by_target('t')
                    if tnow and hunt and tnow.id ~= hunt.id
                        and (os.clock() - last_reset) > 6 then
                        last_reset = os.clock()
                        chat('Target desync - reset attack on ' .. (hunt.name or '?'))
                        game_cmd('/attack off')
                        reengage_later()
                    else
                        -- First: time-critical module actions (magic burst), then weaponskill, then abilities
                        -- (not in Magian WS mode's last stretch: a magic burst could take the kill)
                        local first_sent = mws_stage(mob) == 'normal' and run_hook('first', player, mob, buffs, os.clock())
                        local ws_sent = (not first_sent) and try_ws(player, mob, buffs)
                        local ja_sent = (not first_sent) and try_job_abilities(player, buffs)
                        -- Buffs and debuffs only in the gaps: nothing else sent this tick, and we have swung this fight
                        if not (ws_sent or ja_sent or first_sent) and seen_melee then
                            run_hook('gap', player, mob, buffs, os.clock())
                        end
                    end
                end
            end
        end
    else
        stop_follow()
        windower.ffxi.run(false)
    end

    queue(unstick_phase and 0.3 or 1)
end

--------------------------------------------------------------------------
-- Start / stop
--------------------------------------------------------------------------
local function start()
    if running then
        chat('Already running.')
        return
    end
    run_gen = run_gen + 1
    running = true
    known_ja = nil
    known_spells = nil
    load_jobs()
    reset_cast()
    range_bonus = 0
    last_range_bump = 0
    clear_hunt()
    local me = windower.ffxi.get_mob_by_target('me')
    if me then
        home = {x = me.x, y = me.y}
        chat(('Anchor set. Leash %dy'):format(settings.leash or 30))
    else
        home = nil
    end
    trusts.snapshot(false)
    chat('Started (' .. job_names() .. '). In-game Auto Target should be OFF. Filter: "' .. (settings.target or '') .. '"')
    game_cmd('/autotarget off')
    queue(0.1)
end

stop = function()
    run_gen = run_gen + 1
    running = false
    trusts.reset()
    pk.mantle_stop()
    home = nil
    reset_cast()
    hold_back(false)
    clear_hunt()
    chat('Stopped.')
    -- leave the log visible so you can read why it stopped
end

--------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------
-- One handler for everything that happens to us: melee connects and incoming hits.
windower.register_event('action', function(act)
    if not act or not act.targets then return end
    if not my_id then
        local p = windower.ffxi.get_player()
        my_id = p and p.id
        if not my_id then return end
    end
    if act.actor_id == my_id then
        if act.category == 1 then  -- melee round
            seen_melee = true
            last_connect = os.clock()
            range_fails = 0
            wall_swap = false
        elseif act.category == 8 or act.category == 4 then
            on_cast_event(act)
        elseif act.category == 3 or act.category == 6 then
            run_hook('on_action', act)
        end
        return
    end
    chain_observe(act)
    run_hook('on_action', act)
    for _, tgt in ipairs(act.targets) do
        if tgt.id == my_id then
            local now = os.clock()
            last_hit[act.actor_id] = now
            -- Hostile actions only: trust cures and buffs aimed at us are not a reason to wait
            local a = windower.ffxi.get_mob_by_id(act.actor_id)
            if a and a.spawn_type == 16 and not a.in_party and not a.in_alliance then
                last_hurt = now
            end
            return
        end
    end
end)

windower.register_event('incoming chunk', function(id, data)
    run_hook('on_chunk', id, data)
end)

windower.register_event('incoming text', function(original)
    run_hook('on_text', original)
    if not running then return end
    local t = (original or ''):lower()
    -- Ignore Hunter's own chat lines: the movedebug echo of a "too far away" message contains that text and would loop forever
    if t:find('hunter move', 1, true) or t:find('hunter: ', 1, true) then return end
    if t:find('unable to see', 1, true) then
        fix_facing('Unable to see - face and back up')
    end
    if t:find('out of range', 1, true) or t:find('too far away', 1, true) then
        mdbg(('"%s" - last command sent: %s (%.1fs ago)'):format(t:gsub('%c', ''), last_cmd, os.clock() - last_cmd_at))
        -- The game just told us how far /attack reaches for this monster: remember the distance we tried from,
        -- and do not send /attack again until we are clearly closer than that (see the walk-to-target branch)
        local ed = pk.eng_d
        if hunt and ed and os.clock() - last_engage < 2.5 then
            local tf = pk.toofar
            if not tf or tf.id ~= hunt.id or ed < tf.d then pk.toofar = {id = hunt.id, d = ed} end
            -- A wall is only suspected when the distance is NOT shrinking between failed attempts: walking up to
            -- a monster that is simply still far away is not a wall
            if pk.fail_d and pk.fail_id == hunt.id and ed > pk.fail_d - 0.5 then
                range_fails = range_fails + 1
            else
                range_fails = 1
            end
            pk.fail_d, pk.fail_id = ed, hunt.id
            if range_fails >= 3 and os.clock() - last_connect > 2.5 then
                wall_swap = true
            end
        end
    end
end)

windower.register_event('addon command', function(...)
    local args = T{...}:map(string.lower)
    local cmd = args[1]

    if cmd == 'start' or cmd == 'on' then
        start()
    elseif cmd == 'stop' or cmd == 'off' then
        stop()
    elseif cmd == 'target' then
        local name = table.concat({select(2, ...)}, ' ')
        settings.target = name or ''
        settings:save()
        refresh_filter()
        clear_hunt()
        local mode = settings.substring and 'substring' or 'exact'
        chat('Name filter: "' .. settings.target .. '" (' .. mode .. ', blank = closest)')
    elseif cmd == 'ws' then
        local name = table.concat({select(2, ...)}, ' ')
        settings.weaponskill = name or ''
        settings:save()
        chat('WS1: "' .. settings.weaponskill .. '"')
    elseif cmd == 'aeonic' then
        local a = args[2]
        if a == 'off' then
            settings.aeonic = false
        elseif a == 'on' then
            if (settings.aeonic_ws or '') == '' then
                chat('Set the weaponskill first: aeonic <weaponskill name>')
                return
            end
            settings.aeonic = true
        elseif a ~= nil then
            local name = table.concat({select(2, ...)}, ' ')
            local w = ws_by_name(name)
            if not w then
                chat('Unknown weaponskill "' .. name .. '"')
                return
            end
            settings.aeonic_ws = w.en
            settings.aeonic = true
        end
        settings:save()
        chat(('Aeonic mode: %s  (weaponskill "%s")'):format(settings.aeonic and 'ON' or 'off', settings.aeonic_ws or ''))
        if not AM3_BUFF then chat('Warning: the "Aftermath: Lv.3" buff was not found in the game data; aeonic mode cannot run') end
    elseif cmd == 'ws2' then
        local name = table.concat({select(2, ...)}, ' ')
        settings.weaponskill2 = name or ''
        settings:save()
        chat('WS2: "' .. settings.weaponskill2 .. '"')
    elseif cmd == 'range' then
        local n = tonumber(args[2])
        if n then
            settings.scan_range = n
            settings:save()
        end
        chat('Scan range: ' .. tostring(settings.scan_range))
    elseif cmd == 'swingtimeout' then
        local n = tonumber(args[2])
        if n and n >= 0 then
            settings.swing_timeout = n
            settings:save()
        end
        local v = tonumber(settings.swing_timeout) or 20
        chat('Swing timeout: ' .. (v > 0 and (v .. ' seconds engaged with no swing, then drop the target') or 'off'))
    elseif cmd == 'leash' then
        local n = tonumber(args[2])
        if n and n >= 5 then
            settings.leash = n
            settings:save()
        end
        chat('Leash: ' .. tostring(settings.leash or 30) .. ' yalms from start point')
    elseif cmd == 'wstp' then
        local n = tonumber(args[2])
        if n and n >= 1000 and n <= 3000 then
            settings.ws_tp = n
            settings:save()
        end
        chat('WS TP threshold: ' .. tostring(settings.ws_tp or 1000))
    elseif cmd == 'chain' then
        local a = args[2]
        if a == 'off' then
            settings.chain = false
        elseif a == 'on' or a == nil then
            settings.chain = (a == 'on') or not settings.chain
        else
            settings.chain_name = a:sub(1, 1):upper() .. a:sub(2)
            settings.chain = true
        end
        chain_pending = nil
        settings:save()
        if settings.chain then
            chat(('Skillchain mode: ON - WS only after %s weaponskills (TP threshold ignored)'):format(settings.chain_name))
        else
            chat('Skillchain mode: off - WS at the TP threshold')
        end
    elseif type(cmd) == 'string' and #cmd == 3 and windower.file_exists(windower.addon_path .. 'jobs/' .. cmd:upper() .. '.lua') then
        -- //hunter nin off : switch one job's logic off or on. Its settings are kept either way.
        local job = cmd:upper()
        local a = args[2]
        if a == 'on' or a == 'off' then
            local list, seen = {}, false
            for j in (settings.jobs_off or ''):upper():gmatch('[^,]+') do
                if j == job then seen = true else list[#list + 1] = j end
            end
            if a == 'off' then list[#list + 1] = job end
            settings.jobs_off = table.concat(list, ',')
            settings:save()
        elseif a ~= nil then
            chat('Usage: ' .. cmd .. ' on|off')
            return
        end
        chat(('%s logic: %s%s'):format(job, job_off(job) and 'OFF' or 'on',
            job_off(job) and ' (its settings are kept)' or ''))
    elseif cmd == 'trusts' then
        trusts.command(args[2])
    elseif cmd == 'trustmp' then
        trusts.mp_command(args)
    elseif cmd == 'gui' then
        if gui then gui.command(args) else chat('gui.lua did not load') end
    elseif cmd == 'food' then
        local name = table.concat({select(2, ...)}, ' ')
        if args[2] == 'off' or args[2] == 'none' then name = '' end
        if name ~= '' or args[2] then
            settings.food = name
            settings:save()
        end
        if (settings.food or '') == '' then
            chat('Food: off  (//hunter food <item name> to eat it whenever the Food effect is gone)')
        else
            chat('Food: ' .. settings.food .. ' (eaten from your inventory whenever the Food effect is gone)')
        end
    elseif cmd == 'mantle' or cmd == 'mantlegs' then
        local key = (cmd == 'mantle') and 'mantle' or 'mantle_gs'
        if args[2] == 'on' then settings[key] = true
        elseif args[2] == 'off' then settings[key] = false
        else settings[key] = not settings[key] end
        settings:save()
        if cmd == 'mantle' then
            chat(('%s just before a kill: %s (at %d%% target HP or less)'):format(settings.mantle_item, settings.mantle and 'on' or 'off', settings.mantle_hpp or 15))
        else
            chat('Mantle: GearSwap told to leave the back slot alone while it is on: ' .. (settings.mantle_gs and 'yes' or 'no'))
        end
    elseif cmd == 'mantlehp' then
        local n = tonumber(args[2])
        if n and n >= 1 and n <= 100 then
            settings.mantle_hpp = math.floor(n)
            settings:save()
        end
        chat('Mantle goes on when the target is at ' .. (settings.mantle_hpp or 15) .. '% HP or less')
    elseif cmd == 'rings' then
        ring_report()
    elseif cmd == 'endorsement' or cmd == 'trizek' or cmd == 'facility' or cmd == 'capacity' then
        local key = 'ring_' .. cmd
        if args[2] == 'on' then settings[key] = true
        elseif args[2] == 'off' then settings[key] = false
        else settings[key] = not settings[key] end
        settings:save()
        chat(cmd:sub(1, 1):upper() .. cmd:sub(2) .. ' Ring: ' .. (settings[key] and 'on' or 'off'))
    elseif cmd == 'assistwarp' then
        local a = args[2]
        if a == 'on' then settings.assist_warp = true
        elseif a == 'off' then settings.assist_warp = false
        else settings.assist_warp = not settings.assist_warp end
        settings:save()
        chat('Assist warp home: ' .. (settings.assist_warp and 'on' or 'off'))
    elseif cmd == 'assistfollow' then
        local a = args[2]
        if a == 'on' then settings.assist_follow = true
        elseif a == 'off' then settings.assist_follow = false
        else settings.assist_follow = not settings.assist_follow end
        settings:save()
        chat('Assist follow: ' .. (settings.assist_follow and 'on' or 'off'))
    elseif cmd == 'assist' then
        local a = args[2]
        if not a then
            chat('Assist: ' .. ((settings.assist or '') ~= '' and ('fighting what ' .. settings.assist .. ' fights') or 'off'))
        elseif a == 'off' or a == 'none' then
            settings.assist = ''
            settings:save()
            chat('Assist: off - picking its own targets')
        else
            settings.assist = a:sub(1, 1):upper() .. a:sub(2):lower()
            settings:save()
            chat('Assist: fighting whatever ' .. settings.assist .. ' fights (no target picking, no walking home)')
        end
    elseif cmd == 'nm' then
        local name = table.concat({select(2, ...)}, ' ')
        if name == '' or name:lower() == 'off' then
            settings.nm = ''
            settings:save()
            chat('Priority target: off')
        else
            settings.nm = name
            nm_alerted = nil
            settings:save()
            chat('Priority target: "' .. name .. '" - taken ahead of anything else as soon as it is up and between fights')
        end
    elseif cmd == 'nmsound' then
        if args[2] == 'on' then settings.nm_sound = true
        elseif args[2] == 'off' then settings.nm_sound = false
        else settings.nm_sound = not settings.nm_sound end
        settings:save()
        chat('Priority target chime: ' .. (settings.nm_sound and 'on' or 'off'))
    elseif cmd == 'mws' then
        local a, b = tonumber(args[2]), tonumber(args[3])
        if args[2] == 'on' then
            settings.mws = true
        elseif args[2] == 'off' then
            settings.mws = false
        elseif a and b then
            if a < 2 or a > 100 or b < 1 or b >= a then
                chat('Usage: mws <hold %> <kill %>   hold (2-100) is higher than kill (1 or more), e.g. mws 25 10')
                return
            end
            settings.mws_hold, settings.mws_kill = a, b
        elseif args[2] ~= nil then
            chat('Usage: mws on|off   or   mws <hold %> <kill %>')
            return
        else
            settings.mws = not settings.mws
        end
        settings:save()
        chat(('Magian WS mode: %s - weaponskills stop at %d%% target HP, killing blow at %d%%'):format(
            settings.mws and 'ON' or 'off', tonumber(settings.mws_hold) or 25, tonumber(settings.mws_kill) or 10))
    elseif cmd == 'chaindelay' then
        local n = tonumber(args[2])
        if n and n >= 0.5 and n <= 5 then
            settings.chain_delay = n
            settings:save()
        elseif args[2] ~= nil then
            chat('Usage: chaindelay <seconds, 0.5-5>')
            return
        end
        chat('Skillchain delay: ' .. tostring(settings.chain_delay or 2.5) .. 's after their weaponskill')
    elseif cmd == 'chaininfo' then
        if not chain_last then
            chat('No weaponskill seen yet from ' .. tostring(settings.chain_name) .. ' (chain mode must be on)')
        else
            chat(('Last: %s - %s%s'):format(chain_last.ws, table.concat(chain_last.props, '/'),
                chain_last.formed and (' (chain formed: ' .. chain_last.formed .. ')') or ''))
            for _, name in ipairs({settings.weaponskill, settings.weaponskill2}) do
                if name and name ~= '' then
                    local mine = ws_by_name(name)
                    local result = mine and chain_result(chain_last.props, ws_props(mine))
                    chat(('  %s [%s]: %s'):format(name, mine and table.concat(ws_props(mine), '/') or 'unknown ws',
                        result and ('chains -> ' .. result) or 'no chain'))
                end
            end
        end
    elseif cmd == 'substr' or cmd == 'substring' or cmd == 'exact' then
        if cmd == 'exact' then
            settings.substring = false
        elseif args[2] == 'off' or args[2] == 'exact' or args[2] == '0' then
            settings.substring = false
        else
            settings.substring = true
        end
        settings:save()
        chat('Name match: ' .. (settings.substring and 'substring' or 'exact'))
    elseif cmd == 'movedebug' then
        move_debug = not move_debug
        windower.add_to_chat(207, 'hunter: move debug ' .. (move_debug and 'on (log: hunter/move_debug.log)' or 'off'))
    elseif cmd == 'show' then
        -- Everything the script can be told, printed to the normal chat window
        local say = core.say
        local function onoff(v) return v and 'on' or 'off' end
        say('---- settings ----')
        say('running: ' .. onoff(running) .. '   locked on: '
            .. (hunt and (tostring(hunt.name) .. ' #' .. tostring(hunt.id)) or 'none'))
        say('job modules: ' .. job_names())
        say('trust resummon: ' .. onoff(settings.trusts) .. '   Koru-Moru out of MP: ' .. onoff(settings.trust_mp))
        say('food: ' .. ((settings.food or '') ~= '' and settings.food or 'off'))
        say('assist: ' .. ((settings.assist or '') ~= '' and settings.assist or 'off') .. '   follow: ' .. onoff(settings.assist_follow) .. '   warp home: ' .. onoff(settings.assist_warp))
        say(('aeonic mode: %s   weaponskill "%s"'):format(onoff(settings.aeonic), tostring(settings.aeonic_ws or '')))
        local offs = {}
        for _, m in ipairs(mods) do
            if job_off(m.job) then offs[#offs + 1] = m.job end
        end
        if #offs > 0 then say('switched off (//hunter <job> on to turn back on): ' .. table.concat(offs, ', ')) end
        say(('target filter: "%s"   name match: %s   auto-target: %s'):format(
            settings.target or '', settings.substring and 'substring' or 'exact', onoff(settings.autotarget)))
        say(('weaponskills: ws1 "%s"   ws2 "%s"   wstp %s'):format(
            settings.weaponskill or '', settings.weaponskill2 or '', tostring(settings.ws_tp or 1000)))
        say(('priority target (nm): "%s"'):format(settings.nm or ''))
        say(('Magian WS mode: %s   hold TP under %s%% target HP   killing blow under %s%%'):format(
            onoff(settings.mws), tostring(settings.mws_hold or 25), tostring(settings.mws_kill or 10)))
        say(('skillchain mode: %s   follow: %s   delay: %ss'):format(
            onoff(settings.chain), tostring(settings.chain_name), tostring(settings.chain_delay or 2.5)))
        say(('distances: leash %s   range (scan) %s   melee %s   on-me %s'):format(
            tostring(settings.leash or 30), tostring(settings.scan_range or 40),
            tostring(settings.melee_range or 3), tostring(settings.on_me_range or 12)))
        for _, m in ipairs(mods) do
            if m.show then m.show(say, onoff) end
        end
    else
        -- A job module may own this command
        for _, m in ipairs(mods) do
            if m.command and m.command(cmd, args, ...) then return end
        end
        -- Help goes to the normal chat window, one command per line
        local help = {
            '---- commands ----',
            '//hunter start | stop   start or stop hunting',
            '//hunter target [name]   only hunt monsters matching this name (blank = closest)',
            '//hunter substr on|off   match names as substrings (on) or exactly (off)',
            '//hunter ws <name>   first weaponskill',
            '//hunter ws2 <name>   second weaponskill (alternates with the first)',
            '//hunter wstp <1000-3000>   TP needed before using a weaponskill',
            '//hunter aeonic <weaponskill>|on|off   without Aftermath Lv.3: hold TP to 3000, use that weaponskill, then back to normal',
            '//hunter food <item>|off   eat this food from your inventory whenever the Food effect wears off',
            '//hunter mantle [on|off]   put on the Aptitude Mantle +1 when the target is nearly dead, swap back after; mantlehp <percent>, mantlegs [on|off]',
            '//hunter endorsement|trizek|facility|capacity [on|off]   use that Capacity Point ring when no bonus is active; //hunter rings shows their state',
            '//hunter assist <name>|off    fight whatever that party member fights instead of picking targets (no walking home either)',
            '//hunter assistwarp [on|off]     in assist mode, warp home with the Warp Ring when the party disbands (default on)',
            '//hunter assistfollow [on|off]   in assist mode, walk toward the leader between fights (default on)',
            '//hunter trusts [on|off|now]   summon a Trust again when it died in a fight (the ones present at start); now = note the current ones',
            '//hunter trustmp [on|off]   release and summon Koru-Moru again when he has run out of MP (default on)',
            '//hunter gui [on|off|port <n>|redirect on|off|newtoken]   web page with your settings and the output window (this computer only)',
            '//hunter nm <name>   priority target: attacked ahead of everything else as soon as it is up (//hunter nm off to clear)',
            '//hunter nmsound [on|off]   chime (hunter/nm.wav) when the priority target is first seen',
            '//hunter mws [on|off]   Magian WS mode: stop weaponskills near the end of a fight and land the killing blow with one',
            '//hunter mws <hold %> <kill %>   target HP % where weaponskills stop and TP is held, then the % where the killing blow goes out (e.g. 25 10)',
            '//hunter chain [on|off|<name>]   close skillchains after a party member\'s weaponskill instead of using the TP threshold',
            '//hunter chaindelay <0.5-5>   seconds to wait after their weaponskill before ours',
            '//hunter chaininfo   what the last followed weaponskill is and which of yours chain with it',
            '//hunter leash <yalms>   how far from the start point to roam',
            '//hunter movedebug   log every movement decision and every "too far away" to hunter/move_debug.log (for troubleshooting)',
            '//hunter swingtimeout <sec>   engaged but not swinging this long: drop the target and pick another (0 = off, default 20)',
            '//hunter range <yalms>   how far away to look for monsters',
        }
        for _, m in ipairs(mods) do
            for _, line in ipairs(m.help or {}) do help[#help + 1] = line end
        end
        help[#help + 1] = '//hunter <job> on|off   switch one job\'s logic off or on, e.g. //hunter nin off (its settings are kept)'
        help[#help + 1] = '//hunter show   list all current settings'
        for _, line in ipairs(help) do
            windower.add_to_chat(207, line)
        end
    end
end)

windower.register_event('status change', function(new_status)
    if running and (new_status == 2 or new_status == 3) then
        on_death()
    end
end)

windower.register_event('zone change', function()
    trusts.reset()
    last_hit = {}
    reset_cast()
    snap_cache = nil
    if running then
        stop()
        chat('Stopped on zone change.')
    end
end)

windower.register_event('job change', function()
    known_ja = nil
    known_spells = nil
    load_jobs()
end)

windower.register_event('login', function()
    my_id = nil
    known_ja = nil
    known_spells = nil
    coroutine.schedule(load_jobs, 3)
end)

windower.register_event('logout', function()
    my_id = nil
    known_ja = nil
    known_spells = nil
    mods = {}
end)

windower.register_event('unload', function()
    run_gen = run_gen + 1
    running = false
    hold_back(false)
    clear_hunt()
end)

-- Web GUI lives in gui.lua (if it does not load, everything else still works)
do
    local chunk, err = loadfile(windower.addon_path .. 'gui.lua')
    local ok, g
    if chunk then ok, g = pcall(chunk, core, {
        settings = settings, chat = chat, config_reg = config_reg,
        get_mods = function() return mods end,
        -- A few settings are also kept in a prepared form or tied to the current hunt; the commands refresh those
        -- after changing the setting, so the web GUI has to do the same
        on_change = function(section, key)
            if section ~= 'core' then return end
            if key == 'target' then refresh_filter() clear_hunt()
            elseif key == 'chain' or key == 'chain_name' then chain_pending = nil
            elseif key == 'nm' then nm_alerted = nil end
        end,
        get_status = function()
            return {running = running, lock = hunt and hunt.name or '', jobs = job_names(),
                    filter = settings.target, ws = settings.weaponskill}
        end})
    else ok, g = false, err end
    if ok and type(g) == 'table' then
        gui = g
        hooks.log = g.log
        if settings.gui then coroutine.schedule(function() pcall(g.start) end, 3) end
    else
        print('hunter: gui.lua did not load (web GUI is off): ' .. tostring(g))
    end
end

-- In case the addon is loaded while already logged in
load_jobs()
windower.add_to_chat(207, 'hunter version .67 loaded. Job modules: ' .. job_names())
