-- Trusts for hunter: the Trusts you had summoned when Hunter started are summoned again if they die in a fight.
-- Loaded by hunter.lua (it passes in what it needs). Commands: //hunter trusts [on|off|now]
local core, ctx = ...
local res, settings, chat = ctx.res, ctx.settings, ctx.chat
local get_snap, pick_hitter, dist = ctx.get_snap, ctx.pick_hitter, ctx.dist
local cast_busy, cast_ok = ctx.cast_busy, ctx.cast_ok
local next_hit = ctx.last_hit    -- function returning the table of mobs that hit us recently

local trust_roster = {}      -- [party name] = {spell = id or nil, dead = bool, tries = n}
local trust_cast_by_name = {}-- [party name] = id of the Trust spell you last cast for it
local trust_fight_seen = 0   -- last time a fight was going on
local trust_wait_until = 0   -- after sending a summon: give the Trust a moment to appear
local people = nil         -- names of the real players in the party last time we looked
local people_changed = -1e9 -- when that list last changed
local trust_msg_at = {}      -- throttle for chat lines

local trust_by_name, trust_by_id = nil, nil
local function trust_tables()
    if trust_by_name then return end
    trust_by_name, trust_by_id = {}, {}
    for id, sp in pairs(res.spells) do
        if sp.type == 'Trust' and sp.party_name then
            local k = sp.party_name:lower()
            trust_by_name[k] = trust_by_name[k] or {}
            table.insert(trust_by_name[k], sp)
            trust_by_id[sp.id or id] = sp
        end
    end
end

local function trust_note_cast(spell_id)
    trust_tables()
    local sp = trust_by_id[spell_id]
    if sp then trust_cast_by_name[sp.party_name:lower()] = sp.id end
end

-- Names (lower case) of the Trusts in your party right now: {name = true}
local function trusts_present()
    trust_tables()
    local out = {}
    local party = windower.ffxi.get_party()
    if not party then return out end
    for i = 1, 5 do
        local slot = party['p' .. i]
        if slot and slot.name then
            local st = slot.mob and slot.mob.spawn_type
            local k = slot.name:lower()
            if (st == 14 or (st == nil and trust_by_name[k])) then
                out[k] = {name = slot.name, hpp = slot.hpp, mp = slot.mp}
            end
        end
    end
    return out
end

-- A player joining or leaving the party dismisses every Trust, so that is not a death
local function note_people(now)
    local party = windower.ffxi.get_party()
    if not party then return end
    local set = {}
    for i = 0, 5 do
        local slot = party['p' .. i]
        if slot and slot.name and not (slot.mob and slot.mob.spawn_type == 14) and not trust_by_name[slot.name:lower()] then
            set[slot.name] = true
        end
    end
    if people then
        for n in pairs(set) do if not people[n] then people_changed = now end end
        for n in pairs(people) do if not set[n] then people_changed = now end end
    end
    people = set
end

local function trust_snapshot(quiet)
    trust_roster = {}
    local names = {}
    for k, v in pairs(trusts_present()) do
        trust_roster[k] = {name = v.name, dead = false, tries = 0}
        names[#names + 1] = v.name
    end
    table.sort(names)
    if not quiet then
        chat(#names > 0 and ('Trusts noted: ' .. table.concat(names, ', ')) or 'No Trusts in the party.')
    end
end

local function trust_reset()
    trust_roster = {}
    trust_wait_until = 0
    people = nil
end

-- Which spell brings this Trust back: the one you last cast for it, else the newest version you know
local function trust_spell_for(key, env)
    local noted = trust_cast_by_name[key]
    if noted and trust_by_id[noted] then return trust_by_id[noted] end
    local best
    for _, sp in ipairs(trust_by_name[key] or {}) do
        if env.known[sp.id] and (not best or sp.id > best.id) then best = sp end
    end
    return best
end

-- Only this Trust is checked for running out of MP (the others are left alone)
local MP_TRUST = 'koru-moru'

local function trust_note(key, text)
    if os.clock() - (trust_msg_at[key] or 0) > 30 then
        trust_msg_at[key] = os.clock()
        chat(text)
    end
end

-- Called every tick between fights. True when it did something that needs you to stand still.
local function trust_resummon(player, buffs, now, allies)
    if not settings.trusts or not next(trust_roster) then return false end
    trust_tables()

    if player.status == 1 or next(next_hit()) then trust_fight_seen = now end

    -- Who is still there? One missing during or just after a fight died; one missing otherwise was dismissed.
    note_people(now)
    local present = trusts_present()
    for key, t in pairs(trust_roster) do
        local p = present[key]
        if p and (p.hpp or 1) > 0 then
            if not t.releasing then t.dead = false end
        elseif not t.dead then
            if now - people_changed < 20 then
                trust_roster[key] = nil
                chat(t.name .. ' was dismissed (party members changed) - no longer tracked')
            elseif now - trust_fight_seen < 20 then
                t.dead = true
                t.tries = 0
                chat(t.name .. ' died - will summon it again after the fight')
            elseif now >= trust_wait_until then
                trust_roster[key] = nil
                chat(t.name .. ' left the party - no longer tracked')
            end
        end
    end

    -- A Trust that has had 0 MP for a few seconds is useless: after the fight it is released and summoned again.
    if settings.trust_mp then
        for key, t in pairs(trust_roster) do
            local p = present[key]
            if key == MP_TRUST and p and not t.dead then
                if type(p.mp) == 'number' and p.mp == 0 then
                    t.mp_zero_since = t.mp_zero_since or now
                    if now - t.mp_zero_since >= 5 then
                        t.dead, t.releasing, t.tries, t.rel_tries, t.rel_stage = true, true, 0, 0, nil
                        chat(t.name .. ' is out of MP - will release and summon it again after the fight')
                    end
                else
                    t.mp_zero_since = nil
                end
            end
        end
    end

    local pending = {}
    for key, t in pairs(trust_roster) do
        if t.dead then pending[#pending + 1] = key end
    end
    if #pending == 0 then return false end
    table.sort(pending)

    -- Only when nothing is attacking us or our party
    if player.status == 1 or cast_busy(now) then return false end
    local snap = get_snap(player, allies)
    if pick_hitter(snap) then return false end
    for _, m in ipairs(snap.mobs) do
        if m.status == 1 and (m.claim_id == player.id or (m.claim_id and allies[m.claim_id])) and dist(m) <= 30 then
            return false
        end
    end

    -- A summon was just sent: stand still while the Trust appears
    if now < trust_wait_until then return true end
    if not cast_ok(player, buffs, now, nil, {urgent = true}) then return false end

    local env = core.spell_env(player)
    if not env then return false end
    for _, key in ipairs(pending) do
        local t = trust_roster[key]
        local sp = trust_spell_for(key, env)
        if t.releasing then
            if present[key] then
                -- still there: target it, then dismiss the targeted Trust (/returntrust works on the target, weapon sheathed, within 30 yalms)
                if t.rel_tries >= 3 then
                    chat(('Could not release %s - no longer tracked'):format(t.name))
                    trust_roster[key] = nil
                    return false
                end
                if t.rel_stage == nil then
                    t.rel_tries = t.rel_tries + 1
                    core.game_cmd('/target "' .. t.name .. '"')
                    t.rel_stage, t.rel_at = 'target', now
                elseif t.rel_stage == 'target' and now - t.rel_at >= 0.8 then
                    core.game_cmd('/returntrust')
                    t.rel_stage, t.rel_at = 'retr', now
                elseif t.rel_stage == 'retr' and now - t.rel_at >= 3 then
                    t.rel_stage = nil   -- still there: try again
                end
                return true
            end
            t.releasing = false   -- it is gone: summon it again below
            t.rel_stage = nil
        end
        if not sp then
            trust_note(key, ('Cannot summon %s again: no Trust spell found for it'):format(t.name))
        elseif t.tries >= 3 then
            chat(('Gave up summoning %s after 3 tries'):format(t.name))
            trust_roster[key] = nil
        elseif core.usable(env, player, sp) then
            t.tries = t.tries + 1
            trust_wait_until = now + 7
            core.cast_spell(sp, '<me>', nil, 'Summon ' .. sp.en)
            return true
        else
            trust_note(key, ('%s is not ready (recast or unavailable) - hunting on, will try again'):format(sp.en))
        end
    end
    return false
end

local T = {}
T.snapshot = trust_snapshot
T.reset = trust_reset
T.resummon = trust_resummon
T.note_cast = trust_note_cast

-- //hunter trusts [on|off|now]; args = the words after "trusts"
function T.command(a)
    if a == 'on' or a == 'off' then
        settings.trusts = (a == 'on')
        settings:save()
        chat('Trust resummon: ' .. a)
    elseif a == 'now' then
        trust_snapshot(false)
    elseif a ~= nil then
        chat('Usage: trusts [on|off|now]')
        return
    end
    local names = {}
    for _, t in pairs(trust_roster) do names[#names + 1] = t.name .. (t.dead and ' (dead)' or '') end
    table.sort(names)
    chat(('Trust resummon: %s. Tracking: %s'):format(settings.trusts and 'on' or 'off',
        #names > 0 and table.concat(names, ', ') or 'none'))
end

-- //hunter trustmp [on|off]; args = all the words (args[1] = "trustmp")
function T.mp_command(args)
    local a = args[2]
    if a == 'on' or a == 'off' then
        settings.trust_mp = (a == 'on')
        settings:save()
    elseif a ~= nil then
        chat('Usage: trustmp [on|off]')
        return
    end
    -- show what the game reports for him, so you can see that the MP is really being read
    local p = trusts_present()[MP_TRUST]
    chat(('Koru-Moru out of MP: %s. %s'):format(settings.trust_mp and 'on' or 'off',
        p and ('Koru-Moru is in the party, MP reads ' .. tostring(p.mp)) or 'Koru-Moru is not in the party'))
end

return T
