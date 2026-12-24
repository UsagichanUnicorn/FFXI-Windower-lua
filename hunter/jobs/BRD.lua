-- BRD module for hunter. Loaded when BRD is your main or sub job.
--
-- What it does:
--   March    keeps the best Haste song you can sing up: Honor March (only while Marsyas is equipped), else
--            Victory March (BRD 60, main job only), else Advancing March.
--   Minuet   keeps the best Attack song up: Valor Minuet V, IV, III, II, then I (whichever you can sing).
--   Elegy    on the enemy you are fighting: Carnage Elegy (50% slower attacks), else Battlefield Elegy (25%).
--   Requiem  on the enemy: the best Foe Requiem you can sing (damage over time).
--            Both are cast once per enemy, again after about 100 seconds, and not at all below 30% enemy HP or
--            with less than 25% MP. A resisted song is retried up to 3 times, then left alone for that enemy.
-- A song is sung when you do not have that kind of song on you. Without a song instrument you can only hold
-- one song, so with BRD as a SUB job only the march is sung (the minuet is skipped while the march is on).
--   Threnody  (off by default) the chosen element's Threnody II if you have it, else Threnody I.
-- Each part has a switch (//hunter march, minuet, elegy, requiem, threnody). //hunter brd off turns the whole module off.
local core = ...
local config, res = core.config, core.res
local chat = core.chat

local defaults = {
    march = true,
    marches = 1,          -- how many marches to keep up (1 or 2; two need a third song slot)
    minuet = true,
    elegy = true,
    requiem = true,
    threnody = false,     -- Threnody (an element's resistance down) on the enemy
    threnody_el = 'Ice',  -- Fire, Ice, Wind, Earth, Ltng., Water, Light or Dark
}
local settings = config.load('data/BRD.xml', defaults)
local mod = {settings = settings}

local BRD_ID = 10   -- job id of Bard in the game's resource files
local MARCHES = {'Honor March', 'Victory March', 'Advancing March'}
local MINUETS = {'Valor Minuet V', 'Valor Minuet IV', 'Valor Minuet III', 'Valor Minuet II', 'Valor Minuet'}

local ELEGIES = {'Carnage Elegy', 'Battlefield Elegy'}
local REQUIEMS = {'Foe Requiem VIII', 'Foe Requiem VII', 'Foe Requiem VI', 'Foe Requiem V', 'Foe Requiem IV',
    'Foe Requiem III', 'Foe Requiem II', 'Foe Requiem'}
local THRENODY_ELEMENTS = {fire = 'Fire', ice = 'Ice', wind = 'Wind', earth = 'Earth', lightning = 'Ltng.', ltng = 'Ltng.',
    thunder = 'Ltng.', water = 'Water', light = 'Light', dark = 'Dark'}
local function threnodies()   -- the chosen element: Threnody II first, then Threnody
    local e = settings.threnody_el or 'Ice'
    return {e .. ' Threnody II', e .. ' Threnody'}
end
local OPTIONAL = {['Foe Requiem VIII'] = true}      -- not in every version of the game's data
local DEBUFF_DURATION = 100     -- seconds before a landed song is sung again (they last about 2 minutes)
local DEBUFF_MIN_HPP = 30       -- leave a nearly dead enemy alone
local DEBUFF_MP_FLOOR = 25      -- keep this % MP in reserve
local DEBUFF_MAX_RESISTS = 3
local RESISTED = {[66] = true, [85] = true, [284] = true, [653] = true, [654] = true}

local SPELL, BUFF_IDS, KIND_BY_ID = {}, {}, {}
local debuff_state = {}         -- [mob id] = {elegy = {expires=, next_try=, tries=, gave_up=}, requiem = {...}}
pcall(function()
    local wanted = {}
    for _, n in ipairs(MARCHES) do wanted[n] = true end
    for _, n in ipairs(MINUETS) do wanted[n] = true end
    for _, n in ipairs(ELEGIES) do wanted[n] = true end
    for _, n in ipairs(REQUIEMS) do wanted[n] = true end
    for _, el in pairs(THRENODY_ELEMENTS) do wanted[el .. ' Threnody'] = true wanted[el .. ' Threnody II'] = true end
    for _, v in pairs(res.spells) do
        if v.en and wanted[v.en] then SPELL[v.en] = v end
    end
    for name in pairs(wanted) do
        if not SPELL[name] and not OPTIONAL[name] and not name:find('Threnody', 1, true) then print('hunter BRD: spell not found in resources: ' .. name) end
    end
    -- A song that fails is simply tried again at the same tier (no back-off, which would make it drop to a lower tier)
    for _, sp in pairs(SPELL) do core.no_backoff[sp.id] = true end
    for _, n in ipairs(ELEGIES) do if SPELL[n] then KIND_BY_ID[SPELL[n].id] = 'elegy' end end
    for _, n in ipairs(REQUIEMS) do if SPELL[n] then KIND_BY_ID[SPELL[n].id] = 'requiem' end end
    for _, el in pairs(THRENODY_ELEMENTS) do
        for _, n in ipairs({el .. ' Threnody', el .. ' Threnody II'}) do
            if SPELL[n] then KIND_BY_ID[SPELL[n].id] = 'threnody' end
        end
    end
    -- the buffs are called "March" and "Minuet" in the game's data (every song of a kind gives the same buff)
    for id, v in pairs(res.buffs) do
        if v.en == 'March' or v.en == 'Minuet' then
            BUFF_IDS[v.en] = BUFF_IDS[v.en] or {}
            table.insert(BUFF_IDS[v.en], v.id or id)
        end
    end
end)

local function has_buff(buffs, name)
    for _, id in ipairs(BUFF_IDS[name] or {}) do
        if buffs[id] then return true end
    end
    return false
end

-- Marsyas in the ranged slot (needed for Honor March)
local function marsyas_equipped()
    local ok, yes = pcall(function()
        local items = windower.ffxi.get_items()
        local eq = items and items.equipment
        if not eq or not eq.range or eq.range == 0 then return false end
        local bag = items[eq.range_bag == 0 and 'inventory' or ({'safe', 'storage', 'temporary', 'locker', 'satchel', 'sack', 'case', 'wardrobe', 'safe2', 'wardrobe2', 'wardrobe3', 'wardrobe4'})[eq.range_bag] or 'inventory']
        local it = bag and bag[eq.range]
        return it and it.id and res.items[it.id] and res.items[it.id].en == 'Marsyas' or false
    end)
    return ok and yes
end

-- Best song of a list that you can cast right now
local function best(env, player, list)
    local main = player.main_job == 'BRD'
    local lvl = main and (player.main_job_level or 0) or (player.sub_job_level or 0)
    for _, n in ipairs(list) do
        local sp = SPELL[n]
        local need = sp and sp.levels and sp.levels[BRD_ID]
        if need and need > 99 then need = 99 end     -- level 100 spells are unlocked by job point gifts: whether you know it decides
        if sp and (not need or need <= lvl) and (n ~= 'Honor March' or (main and marsyas_equipped()))
            and core.usable(env, player, sp) then
            return sp
        end
    end
    return nil
end

-- How many song effects the equipped instrument allows: 2, plus what its description says it grants
-- ("Grants an additional song effect", "Grants one ...", "Grants two additional song effects"). No instrument, or BRD as a sub job: 1.
local NUMBER_WORDS = {an = 1, one = 1, two = 2, three = 3}
local function song_limit(player)
    if player.main_job ~= 'BRD' then return 1 end
    local ok, n = pcall(function()
        local items = windower.ffxi.get_items()
        local eq = items and items.equipment
        if not eq or not eq.range or eq.range == 0 then return 1 end
        local bags = {[0] = 'inventory', 'safe', 'storage', 'temporary', 'locker', 'satchel', 'sack', 'case',
            'wardrobe', 'safe2', 'wardrobe2', 'wardrobe3', 'wardrobe4'}
        local bag = items[bags[eq.range_bag or 0] or 'inventory']
        local it = bag and bag[eq.range]
        local d = it and it.id and res.item_descriptions and res.item_descriptions[it.id]
        local text = d and (d.en or d.enl) or ''
        local w = text:lower():match('grants (%a+) additional song effect')
        return 2 + (NUMBER_WORDS[w or ''] or 0)
    end)
    return ok and n or 2
end

-- The marches we sang that are still on us, oldest first, so a second march is a different one
local sung = {}

local function count_buff(name)
    local n = 0
    local p = windower.ffxi.get_player()
    for _, id in ipairs(p and p.buffs or {}) do
        for _, want in ipairs(BUFF_IDS[name] or {}) do
            if id == want then n = n + 1 end
        end
    end
    return n
end

local trimmed_noted = false
local function try_songs(player, mob, buffs, now)
    if not core.cast_ok(player, buffs, now, 'BRD') then return false end

    -- How many of each, trimmed to the song slots: march, minuet, then the second march
    local limit = song_limit(player)
    local order = {}
    if settings.march then order[#order + 1] = 'march' end
    if settings.minuet then order[#order + 1] = 'minuet' end
    if settings.march and (tonumber(settings.marches) or 1) >= 2 then order[#order + 1] = 'march' end
    local marches, minuet = 0, 0
    for i = 1, math.min(#order, limit) do
        if order[i] == 'march' then marches = marches + 1 else minuet = 1 end
    end
    if #order > limit and not trimmed_noted then
        trimmed_noted = true
        chat(('Only %d song slot(s) with this instrument - singing %d march(es)%s'):format(
            limit, marches, minuet > 0 and ' and the minuet' or ''))
    end

    local have_march = count_buff('March')
    while #sung > have_march do table.remove(sung, 1) end   -- the oldest one ran out
    local need_march = marches > have_march
    local need_minuet = minuet > 0 and not has_buff(buffs, 'Minuet')
    if not (need_march or need_minuet) then return false end
    local env = core.spell_env(player)
    if not env then return false end

    local sp
    if need_march then
        local skip = {}
        for _, e in ipairs(sung) do skip[e.name] = true end
        local list = {}
        for _, n in ipairs(MARCHES) do if not skip[n] then list[#list + 1] = n end end
        sp = best(env, player, list)
        if sp then sung[#sung + 1] = {name = sp.en, at = now} end
    end
    if not sp and need_minuet then sp = best(env, player, MINUETS) end
    if not sp then return false end
    core.cast_spell(sp, '<me>', nil, 'Sing ' .. sp.en)
    return true
end

-- Debuff songs on the enemy being fought
local function try_debuffs(player, buffs, now)
    if not (settings.elegy or settings.requiem or settings.threnody) or not core.cast_ok(player, buffs, now, 'BRD') then return false end
    local hunt = core.hunt()
    local t = windower.ffxi.get_mob_by_target('t')
    if not (t and hunt and t.id == hunt.id and t.hpp and t.hpp >= DEBUFF_MIN_HPP and core.dist(t) <= 20) then
        return false
    end
    if (player.vitals.mpp or 100) < DEBUFF_MP_FLOOR then return false end
    for id, st in pairs(debuff_state) do          -- forget enemies not touched for a while
        if now - (st.touched or 0) > 300 then debuff_state[id] = nil end
    end
    local st = debuff_state[t.id]
    if not st then st = {} debuff_state[t.id] = st end
    st.touched = now
    local env = core.spell_env(player)
    if not env then return false end
    for _, kind in ipairs({'elegy', 'requiem', 'threnody'}) do
        local d = st[kind]
        if settings[kind] and not (d and (d.gave_up or now < d.expires or now < d.next_try)) then
            local sp = best(env, player, kind == 'elegy' and ELEGIES or kind == 'requiem' and REQUIEMS or threnodies())
            if sp then
                st[kind] = d or {expires = 0, next_try = 0, tries = 0}
                core.cast_spell(sp, '<t>', {mob = t.id}, 'Sing ' .. sp.en)
                return true
            end
        end
    end
    return false
end

-- Read the outcome of one of our debuff songs
function mod.on_cast_finish(id, act, data, now)
    local kind = KIND_BY_ID[id]
    if not kind then return nil end
    local st = data and data.mob and debuff_state[data.mob]
    local d = st and st[kind]
    if not d then return 1 end
    local tg = act and act.targets and act.targets[1]
    local a = tg and tg.actions and tg.actions[1]
    local msg = a and a.message
    if msg and RESISTED[msg] then
        d.tries = d.tries + 1
        d.next_try = now + 3
        if d.tries >= DEBUFF_MAX_RESISTS then
            d.gave_up = true
            chat(('%s resisted x%d - giving up on this enemy'):format(res.spells[id].en, d.tries))
        else
            chat(res.spells[id].en .. ' resisted')
        end
    else
        d.expires = now + DEBUFF_DURATION   -- landed, or at least not resisted: do not spam it
        d.tries = 0
    end
    return 1
end

function mod.reset() debuff_state = {} end

function mod.idle(player, mob, buffs, now) return try_songs(player, mob, buffs, now) end
function mod.gap(player, mob, buffs, now) return try_songs(player, mob, buffs, now) end
function mod.first(player, mob, buffs, now)
    return try_songs(player, mob, buffs, now) or try_debuffs(player, buffs, now)
end

local function flag(key, label, args)
    if args[2] == 'on' then settings[key] = true
    elseif args[2] == 'off' then settings[key] = false
    elseif args[2] == nil then settings[key] = not settings[key]
    else chat('Usage: ' .. label .. ' [on|off]') return end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

function mod.command(cmd, args)
    if cmd == 'march' and (args[2] == '1' or args[2] == '2') then
        settings.march = true
        settings.marches = tonumber(args[2])
        settings:save()
        trimmed_noted = false
        chat(('March (haste song): on, %d march%s'):format(settings.marches, settings.marches == 2 and 'es (needs a third song slot)' or ''))
    elseif cmd == 'march' then flag('march', 'March (haste song)', args)
    elseif cmd == 'minuet' then flag('minuet', 'Minuet (attack song)', args)
    elseif cmd == 'elegy' then flag('elegy', 'Elegy (slow the enemy)', args)
    elseif cmd == 'threnody' then
        local a = args[2]
        local el = a and THRENODY_ELEMENTS[a]
        if el then
            settings.threnody_el = el
            settings.threnody = true
            for _, st in pairs(debuff_state) do st.threnody = nil end   -- a new element: sing it again
            settings:save()
            chat(('Threnody: on, element %s (Threnody II if you have it, else Threnody)'):format(el))
        elseif a == 'on' or a == 'off' or a == nil then
            flag('threnody', 'Threnody (' .. tostring(settings.threnody_el) .. ')', args)
        else
            chat('Usage: threnody [on|off|fire|ice|wind|earth|lightning|water|light|dark]')
        end
    elseif cmd == 'requiem' then flag('requiem', 'Requiem (damage over time)', args)
    else return false end
    return true
end

function mod.show(say, onoff)
    say(('BRD: march %s (x%d)   minuet %s   elegy %s   requiem %s   threnody %s (%s)'):format(onoff(settings.march), tonumber(settings.marches) or 1, onoff(settings.minuet),
        onoff(settings.elegy), onoff(settings.requiem), onoff(settings.threnody), tostring(settings.threnody_el)))
end

mod.help = {
    '//hunter march 1|2   BRD: how many marches (2 needs a third song slot, e.g. Blurred Harp or Daurdabla)',
    '//hunter march [on|off]   BRD: keep the best Haste song up (Honor March with Marsyas, Victory, Advancing)',
    '//hunter minuet [on|off]   BRD: keep the best Attack song up (Valor Minuet V down to I)',
    '//hunter elegy [on|off]   BRD: slow the enemy (Carnage Elegy, else Battlefield Elegy)',
    '//hunter threnody [on|off|<element>]   BRD: Threnody on the enemy, element resistance down (II if you have it, else I)',
    '//hunter requiem [on|off]   BRD: Foe Requiem damage over time on the enemy',
}

return mod
