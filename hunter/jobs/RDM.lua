-- RDM module for hunter. Loaded when RDM is your main or sub job.
-- Keeps self-buffs up, Haste II / Refresh on chosen party slots, an En-spell, enfeebles on the
-- target, and magic-bursts skillchains on the hunt target.
local core = ...
local res, config = core.res, core.config
local chat, game_cmd, dist = core.chat, core.game_cmd, core.dist

--------------------------------------------------------------------------
-- Settings (data/RDM.xml)
--------------------------------------------------------------------------
local defaults = {
    self_buffs = true,    -- keep SELF_BUFFS up
    yoran_skip = true,    -- leave Protect V / Shell V to Yoran-Oran while he is in the party
    debuffs = true,       -- keep ENEMY_DEBUFFS on the target (the switch for all of them)
    slow = true,          -- ...Slow II (//hunter slow)
    paralyze = true,      -- ...Paralyze II (//hunter paralyze)
    distract = true,      -- ...Distract III (//hunter distract)
    dia = 'off',          -- 'on': Dia before the other debuffs, 'only': just Dia, 'off': not used (//hunter dia)
    dia_tier = 3,         -- which Dia: 1 = Dia, 2 = Dia II, 3 = Dia III (//hunter diatier)
    en_spells = true,     -- keep an En-spell up
    bar_status = '',      -- Bar-status spell to keep up: sleep, poison, paralyze, blind, silence, petrify, virus, amnesia ('' = off)
    bar_element = '',     -- Bar-element spell to keep up: fire, ice, wind, earth, thunder, water ('' = off)
    stoneskin = 'auto',   -- 'auto': part of //hunter buffs, 'on': kept up even with buffs off, 'off': never (//hunter stoneskin)
    en_element = 'thunder', -- fire, ice, wind, earth, thunder, water
    mb = true,            -- magic burst the skillchains on the hunt target
    mb_tier = 4,          -- magic burst spell tier: 1, 2, 3, 4 or 5
    mb_follow = 9,        -- at tier 2: start the tier 1 follow-up no later than this many seconds after the chain (0 = off)
    mb_follow_wait = 3.0, -- at tier 2: seconds to wait after the tier 2 cast lands before sending the follow-up
    mb_delay = 1.5,       -- seconds to wait after a skillchain forms before bursting
    mb_stop = 25,         -- magic burst stops when MP falls under this %
    mb_resume = 75,       -- ...and starts again once MP is back to this %
    mb_mpp = 50,          -- under this MP %, only burst the biggest chains
    gain = 'STR',         -- which Gain- spell to keep up: STR, DEX, VIT, AGI, INT, MND, CHR or off (//hunter gain)
    refresh_tier = 3,     -- 0 = no Refresh, 1 = Refresh, 2 = Refresh II, 3 = Refresh III (//hunter refresh [1|2|3|off])
    refresh_time = 150,   -- how long your Refresh lasts (seconds); re-cast a minute early
    buff_time = 480,      -- how long your Haste II lasts (seconds); re-cast a minute early
}
for i = 0, 5 do
    defaults['haste' .. i] = (i == 0)
    defaults['refresh' .. i] = (i == 0)
end
local settings = config.load('data/RDM.xml', defaults)

local mod = {settings = settings}

--------------------------------------------------------------------------
-- Spell lists. Edit these to change what it keeps up.
--------------------------------------------------------------------------
local EN_TOKEN = 'En-spell'   -- placeholder: the En-spell chosen for the current target
local REFRESH_TOKEN = 'Refresh*'   -- placeholder: the Refresh tier chosen with //hunter refresh
local REFRESH_NAMES = {[1] = 'Refresh', [2] = 'Refresh II', [3] = 'Refresh III'}
local GAIN_TOKEN = 'Gain*'   -- placeholder: the Gain- spell chosen with //hunter gain
local BARSTATUS_TOKEN, BARELEMENT_TOKEN = 'Barstatus*', 'Barelement*'   -- placeholders: the Bar spells chosen with //hunter bar
-- One Bar-status and one Bar-element spell can be up at the same time (bg-wiki: "Only one spell from each category can be
-- active at once"); the 8 minute base duration is the same as the other buffs here.
local BAR_STATUS = {sleep = 'Barsleep', poison = 'Barpoison', paralyze = 'Barparalyze', blind = 'Barblind',
    silence = 'Barsilence', petrify = 'Barpetrify', virus = 'Barvirus', amnesia = 'Baramnesia'}
local BAR_ELEMENT = {fire = 'Barfire', ice = 'Barblizzard', blizzard = 'Barblizzard', wind = 'Baraero', aero = 'Baraero',
    earth = 'Barstone', stone = 'Barstone', thunder = 'Barthunder', lightning = 'Barthunder', water = 'Barwater'}
local BAR_ALL = {}
for _, tbl in ipairs({BAR_STATUS, BAR_ELEMENT}) do
    for _, n in pairs(tbl) do BAR_ALL[n] = true end
end
local GAIN_STATS = {'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR'}
local SELF_BUFFS = {'Haste II', REFRESH_TOKEN, EN_TOKEN, 'Temper II', GAIN_TOKEN, 'Protect V', 'Shell V', 'Stoneskin',
    BARSTATUS_TOKEN, BARELEMENT_TOKEN}
local ENEMY_DEBUFFS = {'Slow II', 'Paralyze II', 'Distract III'}
local DEBUFF_FLAG = {['Slow II'] = 'slow', ['Paralyze II'] = 'paralyze', ['Distract III'] = 'distract'}
local DEBUFF_DURATION = 90      -- assumed seconds a debuff lasts once it lands (varies with gear and skill)
local DIA3 = 'Dia III'
local DIA_NAMES = {'Dia', 'Dia II', 'Dia III'}
local DISTRACT3_DURATION = 270   -- Distract III lasts 5 minutes on the wiki; recast a little early
-- Seconds before a Dia is cast again: a little under how long it lasts. bg-wiki: Dia III 180s, Dia II 2 minutes; Dia's 60s is
-- worked out from the wiki's table (20 damage at 1 per 3-second tick), not stated outright. Durations vary with gear.
local DIA_DURATION = {['Dia'] = 45, ['Dia II'] = 100, ['Dia III'] = 150}
local function dia_name()
    local t = math.floor(tonumber(settings.dia_tier) or 3)
    return DIA_NAMES[t] or DIA3
end
local function is_dia(name) return name == 'Dia' or name == 'Dia II' or name == 'Dia III' end
local DEBUFF_MIN_HPP = 30       -- do not debuff a mob that is nearly dead
local DEBUFF_MP_FLOOR = 25      -- keep at least this % MP in reserve
local DEBUFF_MAX_RESISTS = 3    -- give up on a spell for one mob after this many resists
-- Result messages in the spell-finish action (from the Windower wiki message list)
local DEBUFF_LANDED = {[82]=true, [230]=true, [236]=true, [237]=true, [266]=true, [267]=true,
    [268]=true, [269]=true, [270]=true, [271]=true, [272]=true, [277]=true, [278]=true,
    [279]=true, [280]=true}
local DEBUFF_RESISTED = {[66]=true, [85]=true, [284]=true, [653]=true, [654]=true,
    [655]=true, [656]=true}

core.register_ja_recasts({['Composure'] = 50, ['Saboteur'] = 48})
core.register_buffs({Haste = 33, Refresh = 43, Protect = 40, Shell = 41, Stoneskin = 37,
    Composure = 419, Saboteur = 454, ['STR Boost'] = 119,
    ['Enfire'] = 94, ['Enblizzard'] = 95, ['Enaero'] = 96,
    ['Enstone'] = 97, ['Enthunder'] = 98, ['Enwater'] = 99,
    ['Enfire II'] = 277, ['Enblizzard II'] = 278, ['Enaero II'] = 279,
    ['Enstone II'] = 280, ['Enthunder II'] = 281, ['Enwater II'] = 282})
local RC, BUFF = core.RC, core.BUFF

-- En-spells: element -> spell names (tier I only; the II versions only hit on the first swing)
local EN_SPELLS = {
    fire    = {'Enfire'},
    ice     = {'Enblizzard'},
    wind    = {'Enaero'},
    earth   = {'Enstone'},
    thunder = {'Enthunder'},
    water   = {'Enwater'},
}
local EL_ALIAS = {fire = 'fire', ice = 'ice', blizzard = 'ice', wind = 'wind', aero = 'wind',
    earth = 'earth', stone = 'earth', thunder = 'thunder', lightning = 'thunder', water = 'water'}
local EN_BUFFS = {}    -- element -> list of buff ids
for el, names in pairs(EN_SPELLS) do
    EN_BUFFS[el] = {}
    for _, n in ipairs(names) do
        if BUFF[n] then EN_BUFFS[el][#EN_BUFFS[el] + 1] = BUFF[n] end
    end
end

-- Spell resource lines and the buff each one should leave on us
local SPELL = {}
local SPELL_BUFF = {}
local DEBUFF_BY_ID = {}   -- spell id -> debuff name
local SPELL_BUFF_NAME = {['Haste II'] = 'Haste', ['Refresh III'] = 'Refresh',
    ['Protect V'] = 'Protect', ['Shell V'] = 'Shell', ['Stoneskin'] = 'Stoneskin',
    ['Gain-STR'] = 'STR Boost'}   -- Temper II: the buff id comes from the game's spell data
local COMPOSURE_ID, SABOTEUR_ID = nil, nil
pcall(function()
    local wanted = {}
    for _, n in ipairs(SELF_BUFFS) do
        if n ~= EN_TOKEN and n ~= REFRESH_TOKEN and n ~= GAIN_TOKEN and n ~= BARSTATUS_TOKEN and n ~= BARELEMENT_TOKEN then wanted[n:lower()] = n end
    end
    for _, st in ipairs(GAIN_STATS) do wanted[('gain-' .. st):lower()] = 'Gain-' .. st end
    for n in pairs(BAR_ALL) do wanted[n:lower()] = n end
    for _, n in pairs(REFRESH_NAMES) do wanted[n:lower()] = n end
    for _, names in pairs(EN_SPELLS) do
        for _, n in ipairs(names) do wanted[n:lower()] = n end
    end
    for _, n in ipairs(ENEMY_DEBUFFS) do wanted[n:lower()] = n end
    for _, n in ipairs(DIA_NAMES) do wanted[n:lower()] = n end
    for _, v in pairs(res.spells) do
        local key = v.en and wanted[v.en:lower()]
        if key then SPELL[key] = v end
    end
    for _, n in pairs(REFRESH_NAMES) do
        if SPELL[n] then SPELL_BUFF[n] = BUFF.Refresh
        else print('hunter RDM: spell not found in resources: ' .. n) end
    end
    -- Gain- spells leave a stat buff. Seen on a real character: 119 = STR, 120 = DEX, 123 = INT. The ids run 119-125 in the
    -- order STR DEX VIT AGI INT MND CHR (VIT, AGI, MND and CHR follow that order but have not been seen). These are used as
    -- they are: a lookup by name is wrong, because the game has other buffs with the same name (e.g. "INT Boost" is 546).
    local BOOST_ID = {}
    for i, st in ipairs(GAIN_STATS) do BOOST_ID['Gain-' .. st] = 118 + i end
    local to_check = {}
    for _, n in ipairs(SELF_BUFFS) do
        if n ~= EN_TOKEN and n ~= REFRESH_TOKEN and n ~= GAIN_TOKEN and n ~= BARSTATUS_TOKEN and n ~= BARELEMENT_TOKEN then to_check[#to_check + 1] = n end
    end
    for _, st in ipairs(GAIN_STATS) do to_check[#to_check + 1] = 'Gain-' .. st end
    for n in pairs(BAR_ALL) do to_check[#to_check + 1] = n end
    for _, n in ipairs(to_check) do
        do
            local sp = SPELL[n]
            if not sp then
                print('hunter RDM: spell not found in resources: ' .. n)
            else
                local bn = SPELL_BUFF_NAME[n]
                SPELL_BUFF[n] = BOOST_ID[n] or (bn and BUFF[bn]) or sp.status
                if not SPELL_BUFF[n] then print('hunter RDM: no buff id known for ' .. n .. ' - it will be skipped') end
            end
        end
    end
    -- A failed En-spell backs off every tier of the same element
    for _, names in pairs(EN_SPELLS) do
        local ids = {}
        for _, n in ipairs(names) do
            if SPELL[n] then ids[#ids + 1] = SPELL[n].id
            else print('hunter RDM: spell not found in resources: ' .. n) end
        end
        for _, id in ipairs(ids) do core.backoff_groups[id] = ids end
    end
    for _, n in ipairs(ENEMY_DEBUFFS) do
        if SPELL[n] then DEBUFF_BY_ID[SPELL[n].id] = n
        else print('hunter RDM: spell not found in resources: ' .. n) end
    end
    for _, n in ipairs(DIA_NAMES) do
        if SPELL[n] then DEBUFF_BY_ID[SPELL[n].id] = n
        else print('hunter RDM: spell not found in resources: ' .. n) end
    end
    for id, v in pairs(res.job_abilities) do
        if v.en == 'Composure' then COMPOSURE_ID = v.id or id end
        if v.en == 'Saboteur' then SABOTEUR_ID = v.id or id end
    end
end)

-- State
local party_cast = {}       -- 'Spell|Name' -> when we last finished casting it on that member
local party_buffs = {}      -- party member id -> {[buff id]=true}, from the party buff packet
local debuff_state = {}     -- [mob_id] = {touched=, ['Slow II'] = {expires=, next_try=, tries=, gave_up=}}

--------------------------------------------------------------------------
-- Self and party buffs
--------------------------------------------------------------------------
-- Haste II / Refresh III are re-cast this many seconds after the last cast, just before they wear off
local function buff_gap(name)
    if name:find('^Refresh') then
        return (tonumber(settings.refresh_time) or 150) - 60
    end
    return (tonumber(settings.buff_time) or 480) - 60
end

-- The Refresh spell chosen with //hunter refresh (nil when it is off)
local function refresh_name()
    return REFRESH_NAMES[tonumber(settings.refresh_tier)]
end

-- Turn the Refresh placeholder into the chosen spell name; nil means "skip it"
local function gain_name()
    local g = tostring(settings.gain or 'off'):upper()
    for _, st in ipairs(GAIN_STATS) do
        if g == st then return 'Gain-' .. st end
    end
    return nil
end

local function bar_choice(tbl, key)
    return tbl[tostring(key or ''):lower()]
end

local function real_name(name)
    if name == BARSTATUS_TOKEN then return bar_choice(BAR_STATUS, settings.bar_status) end
    if name == BARELEMENT_TOKEN then return bar_choice(BAR_ELEMENT, settings.bar_element) end
    if name == REFRESH_TOKEN then return refresh_name() end
    if name == GAIN_TOKEN then return gain_name() end
    return name
end

-- Yoran-Oran (UC) casts Protectra / Shellra (up to V) on the party, so Protect V / Shell V are skipped while
-- he is in it. Matched on the party member's name containing "yoran".
local function yoran_in_party()
    if not settings.yoran_skip then return false end
    local party = windower.ffxi.get_party()
    if not party then return false end
    for _, slot in pairs(party) do
        if type(slot) == 'table' and slot.name and slot.name:lower():find('yoran', 1, true) then return true end
    end
    return false
end

-- Sends at most one thing (Composure or one spell). Returns true if it sent something.
local function try_self_buffs(player, buffs, now)
    -- //hunter buffs off stops the usual self-buffs; the En-spell has its own switch (//hunter en) and keeps going
    local general = settings.self_buffs
    local ss = tostring(settings.stoneskin or 'auto'):lower()
    local bars = bar_choice(BAR_STATUS, settings.bar_status) or bar_choice(BAR_ELEMENT, settings.bar_element)
    if not general and not settings.en_spells and ss ~= 'on' and not bars then return false end
    if not core.cast_ok(player, buffs, now, 'RDM') then return false end

    -- Composure first: longer durations on everything we cast on ourselves
    if general and player.main_job == 'RDM' and not buffs[BUFF.Composure]
        and (not COMPOSURE_ID or core.knows_ja(COMPOSURE_ID))
    then
        local ar = windower.ffxi.get_ability_recasts()
        if ar and ar[RC['Composure']] == 0 then
            game_cmd('/ja "Composure" <me>')
            core.set_last_ja(now)
            chat('Composure')
            return true
        end
    end

    -- Which En element do we want right now? nil = feature off, or the right one is already up.
    local function en_wanted()
        if not settings.en_spells then return nil end
        local want = EL_ALIAS[(settings.en_element or 'thunder'):lower()] or 'thunder'
        for _, id in ipairs(EN_BUFFS[want] or {}) do
            if buffs[id] then return nil end
        end
        return want
    end

    -- Haste II / Refresh III on yourself: also re-cast when the last cast is nearly a full duration old
    local function self_due(name)
        if name ~= 'Haste II' and not name:find('^Refresh') then return false end
        local last = party_cast[name .. '|' .. player.name]
        return last ~= nil and now - last > buff_gap(name)
    end

    -- The self-buff list with the Refresh placeholder resolved (and dropped when Refresh is off)
    local list = {}
    local yoran = yoran_in_party()
    for _, listed in ipairs(SELF_BUFFS) do
        local n = real_name(listed)
        local allowed = general or n == EN_TOKEN or (n == 'Stoneskin' and ss == 'on') or (n and BAR_ALL[n])
        if n == 'Stoneskin' and ss == 'off' then allowed = false end
        if n and allowed and not (yoran and (n == 'Protect V' or n == 'Shell V')) then list[#list + 1] = n end
    end

    -- Cheap exit when everything is already up
    local need = false
    for _, name in ipairs(list) do
        if name == EN_TOKEN then
            if en_wanted() then need = true break end
        else
            local buff, sp = SPELL_BUFF[name], SPELL[name]
            if buff and sp and (not buffs[buff] or self_due(name)) and now >= core.next_try(sp.id) then
                need = true
                break
            end
        end
    end
    if not need then return false end

    local env = core.spell_env(player)
    if not env then return false end

    for _, name in ipairs(list) do
        local sp
        if name == EN_TOKEN then
            local el = en_wanted()
            if el then
                -- strongest tier we can actually cast right now
                for _, n in ipairs(EN_SPELLS[el]) do
                    local cand = SPELL[n]
                    if cand and core.usable(env, player, cand) then sp = cand break end
                end
            end
        else
            local cand, buff = SPELL[name], SPELL_BUFF[name]
            if cand and buff and (not buffs[buff] or self_due(name)) and core.usable(env, player, cand) then
                sp = cand
            end
        end
        if sp then
            core.cast_spell(sp, '<me>', {target = player.name}, 'Cast ' .. sp.en)
            return true
        end
    end
    return false
end

-- Haste II / Refresh III on other party members, chosen per slot with //hunter haste / refresh.
-- Buffs on other players come from the party buff packet when the game sends them. Trusts do
-- not show up there. Everyone is re-cast a minute before the buffs run out, and whenever your own
-- copy has just been renewed, so the whole party refreshes together.
local PARTY_SPELLS = {{name = 'Haste II', key = 'haste', buff = 33}, {name = REFRESH_TOKEN, key = 'refresh', buff = 43}}

local function party_member_needs(member, ps, now, self_last)
    local id = member.mob and member.mob.id
    local known = id and party_buffs[id]
    if known and not known[ps.buff] then return true end        -- we can see it is gone
    local last = party_cast[ps.name .. '|' .. member.name]
    if not last then return not known end                       -- never buffed by us (trusts: assume not)
    if now - last > buff_gap(ps.name) then return true end      -- about to wear off
    -- your own copy was just renewed: do everyone else in turn
    return self_last ~= nil and last < self_last
end

local function try_party_buffs(player, buffs, now)
    if not settings.self_buffs then return false end   -- //hunter buffs off stops the party buffs too
    if not core.cast_ok(player, buffs, now, 'RDM') then return false end
    local party = windower.ffxi.get_party()
    if not party then return false end
    local env
    for _, listed in ipairs(PARTY_SPELLS) do
        local ps = {name = real_name(listed.name), key = listed.key, buff = listed.buff}
        local sp = ps.name and SPELL[ps.name]
        if sp then
            for i = 1, 5 do
                local m = party['p' .. i]
                if settings[ps.key .. i] and m and m.name and m.mob and (m.hpp or 0) > 0
                    and dist(m.mob) <= 20 and party_member_needs(m, ps, now, party_cast[ps.name .. '|' .. player.name])
                then
                    env = env or core.spell_env(player)
                    if env and core.usable(env, player, sp) then
                        core.cast_spell(sp, '<p' .. i .. '>', {target = m.name}, 'Cast ' .. sp.en .. ' on ' .. m.name)
                        return true
                    end
                end
            end
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Enfeebles on the locked enemy
--------------------------------------------------------------------------
-- Read the outcome of one of our debuff casts from the finish action
-- Which debuffs to keep up, in order
-- Dia III follows //hunter dia, the others follow //hunter debuffs: with debuffs off, dia on/only still casts Dia III
local function debuff_list()
    local mode = tostring(settings.dia or 'off'):lower()
    if mode == 'only' then return {dia_name()} end
    local l = {}
    if mode == 'on' then l[1] = dia_name() end
    if settings.debuffs then
        for _, n in ipairs(ENEMY_DEBUFFS) do
            if settings[DEBUFF_FLAG[n]] ~= false then l[#l + 1] = n end
        end
    end
    return l
end

local function debuff_result(act, mob_id, name, now)
    local st = mob_id and debuff_state[mob_id]
    local d = st and st[name]
    if not d then return end
    local tg = act.targets and act.targets[1]
    if tg and tg.id ~= mob_id then return end   -- target changed under us; ignore
    local a = tg and tg.actions and tg.actions[1]
    local msg = a and a.message
    -- Dia III also does 10 damage when it lands, so its finish message is the plain damage message (2)
    if msg and (DEBUFF_LANDED[msg] or (is_dia(name) and msg == 2)) then
        d.expires = now + (DIA_DURATION[name] or name == 'Distract III' and DISTRACT3_DURATION or DEBUFF_DURATION)
        d.tries = 0
        chat(name .. ' landed')
    elseif msg and DEBUFF_RESISTED[msg] then
        d.tries = d.tries + 1
        d.next_try = now + 3
        if d.tries >= DEBUFF_MAX_RESISTS then
            d.gave_up = true
            chat(('%s resisted x%d - giving up on this mob'):format(name, d.tries))
        else
            chat(name .. ' resisted')
        end
    else
        -- no effect / already has it / immune: do not keep trying on this mob
        d.gave_up = true
        chat(('%s no effect (msg %s)'):format(name, tostring(msg)))
    end
end

-- Only called in melee, in the gaps, after self-buffs.
local function try_debuffs(player, buffs, now)
    if #debuff_list() == 0 or not core.cast_ok(player, buffs, now, 'RDM') then return false end
    local hunt = core.hunt()
    local t = windower.ffxi.get_mob_by_target('t')
    if not (t and hunt and t.id == hunt.id and t.hpp and t.hpp >= DEBUFF_MIN_HPP and dist(t) <= 20) then
        return false
    end
    if (player.vitals.mpp or 100) < DEBUFF_MP_FLOOR then return false end

    for id, st in pairs(debuff_state) do          -- forget mobs we have not touched for a while
        if now - (st.touched or 0) > 300 then debuff_state[id] = nil end
    end
    local st = debuff_state[t.id]
    if not st then
        st = {}
        debuff_state[t.id] = st
    end
    st.touched = now

    local function pending(name)   -- true if this debuff should not be cast right now
        local d = st[name]
        return d and (d.gave_up or now < d.expires or now < d.next_try)
    end

    local list = debuff_list()
    local need = false
    for _, name in ipairs(list) do
        if SPELL[name] and not pending(name) then need = true break end
    end
    if not need then return false end

    local env = core.spell_env(player)
    if not env then return false end

    for _, name in ipairs(list) do
        local sp = SPELL[name]
        if sp and not pending(name) and core.usable(env, player, sp) then
            -- Saboteur first when it is ready: 60 seconds of stronger, more accurate enfeebles (not for Dia III, which
            -- cannot be resisted)
            if not is_dia(name) and player.main_job == 'RDM' and not buffs[BUFF.Saboteur]
                and (not SABOTEUR_ID or core.knows_ja(SABOTEUR_ID))
            then
                local ar = windower.ffxi.get_ability_recasts()
                if ar and ar[RC['Saboteur']] == 0 then
                    game_cmd('/ja "Saboteur" <me>')
                    core.set_last_ja(now)
                    chat('Saboteur')
                    return true
                end
            end
            st[name] = st[name] or {expires = 0, next_try = 0, tries = 0}
            core.cast_spell(sp, '<t>', {mob = t.id}, 'Cast ' .. name)
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Magic burst
--------------------------------------------------------------------------
-- When a skillchain lands on the hunt target, cast a nuke of a matching element. At low MP only
-- Light / Darkness (and Radiance / Umbra) chains are worth it.
local TIER_NAMES = {fire = 'Fire', ice = 'Blizzard', wind = 'Aero',
                    earth = 'Stone', thunder = 'Thunder', water = 'Water'}
-- [tier][element] = spell resource. Tier 1 can be chosen with //hunter mbtier 1 and is also the follow-up
-- cast after a tier 2 burst.
local TIER_SPELLS = {[1] = {}, [2] = {}, [3] = {}, [4] = {}, [5] = {}}
pcall(function()
    local by = {}
    for _, v in pairs(res.spells) do
        if v.en then by[v.en] = v end
    end
    for el, base in pairs(TIER_NAMES) do
        for tier, numeral in pairs({[1] = '', [2] = ' II', [3] = ' III', [4] = ' IV', [5] = ' V'}) do
            local sp = by[base .. numeral]
            TIER_SPELLS[tier][el] = sp
            if sp then core.no_backoff[sp.id] = true end   -- a missed burst is just missed
        end
    end
end)

-- Elements that burst each skillchain (light and dark have no Tier V, so they are left out)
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
-- The magic burst window lasts 10 seconds (bg-wiki: Magic Burst) and a spell has to land inside it. The follow-up
-- is allowed to start up to settings.mb_follow seconds (default 9) after the chain; a tier 1 cast is short.
local mb_follow = nil         -- {sp=, chain_at=}: tier 1 spell to cast right after a tier 2 burst
local mb_paused = false        -- true between the stop and resume MP levels
local mb_debug = false
local mb_cast_at = 0
local mb_pending = nil         -- {prop=, at=}: a skillchain on the target that we may burst

local function mbd(msg)
    if not mb_debug then return end
    chat('MB: ' .. msg)
    pcall(function()
        local f = io.open(windower.addon_path .. 'mb_debug.log', 'a')
        if f then f:write(os.date('%H:%M:%S ') .. msg .. '\n') f:close() end
    end)
end

local function mb_set(prop, how)
    local now = os.clock()
    if mb_pending and now - mb_pending.at < 1.5 then return end   -- already noted this chain
    mb_pending = {prop = prop, at = now}
    chat('Skillchain: ' .. prop)
    mbd('detected via ' .. how)
end

local function sc_name_from(text)
    for _, n in ipairs(core.SC_NAMES) do
        if text:find(n, 1, true) then return n end
    end
end

-- Any skillchain landing on the hunt target, whoever closed it
function mod.on_action(act)
    local hunt = core.hunt()
    if not settings.mb or not hunt then return false end
    local pl = windower.ffxi.get_player()
    if pl and pl.main_job == 'DRK' then return false end   -- the DRK module bursts
    for _, tg in ipairs(act.targets or {}) do
        if tg.id == hunt.id then
            for _, a in ipairs(tg.actions or {}) do
                local m = a.add_effect_message
                if m and m ~= 0 and ((m >= 288 and m <= 302) or (m >= 385 and m <= 398)) then
                    local n = sc_name_from(res.action_messages[m] and res.action_messages[m].en or '')
                    if n then mb_set(n, 'packet') return false end
                end
            end
            if mb_debug and act.category == 3 then
                local a1 = tg.actions and tg.actions[1]
                mbd('WS on target, add_effect_message=' .. tostring(a1 and a1.add_effect_message))
            end
        end
    end
    return false
end

-- Debug: record what the game says right after we send a burst cast
function mod.on_text(original)
    if mb_debug and original and os.clock() - mb_cast_at < 4 then
        mbd('game: ' .. original:gsub('[%c]', ''))
    end
    return false
end

local function try_mb(player, buffs, now)
    -- Stop at mb_stop % MP, start again at mb_resume % (checked every tick, not only after a chain)
    if settings.mb and player.vitals and player.vitals.mpp then
        local mpp_now = player.vitals.mpp
        if not mb_paused and mpp_now < (tonumber(settings.mb_stop) or 25) then
            mb_paused = true
            chat(('MP %d%% - magic burst paused until %d%%'):format(mpp_now, tonumber(settings.mb_resume) or 75))
        elseif mb_paused and mpp_now >= (tonumber(settings.mb_resume) or 75) then
            mb_paused = false
            chat(('MP %d%% - magic burst back on'):format(mpp_now))
        end
    end
    -- Tier 2 burst done: cast the tier 1 spell of the same element while the window is still open
    local f = mb_follow
    if f then
        local elapsed = now - f.chain_at
        local latest = tonumber(settings.mb_follow) or 9
        if mb_paused or not settings.mb or not core.hunt() or latest <= 0 or elapsed >= latest then
            -- say why, so a follow-up that does not go off can be tuned (//hunter mbfollow)
            chat(('No follow-up: %.1fs after the chain (limit %.1fs)%s'):format(
                elapsed, latest, (mb_paused or not core.hunt()) and ', paused or no target' or ''))
            mb_follow = nil
        elseif now < (f.ready_at or 0) then
            -- too soon after the tier 2 cast landed: the game refuses a spell sent this early
            mbd(('follow-up waiting %.1fs more'):format(f.ready_at - now))
        elseif not core.cast_busy(now) and not buffs[BUFF.Silence] then
            local env = core.spell_env(player)
            if env then
                if not env.known[f.sp.id] then
                    chat(f.sp.en .. ' not known - no follow-up')
                    mb_follow = nil
                elseif core.usable(env, player, f.sp) then
                    mb_follow = nil
                    mb_cast_at = now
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
    local p = mb_pending
    if not p then return false end
    if mb_paused then
        mb_pending = nil
        return false
    end
    if now - p.at > MB_START_WITHIN then
        mb_pending = nil
        return false
    end
    if not settings.mb or not core.has_job(player, 'RDM') or player.main_job == 'DRK' then mbd('mb off or not RDM') return false end
    if now - p.at < (tonumber(settings.mb_delay) or 1.5) then return false end
    if core.cast_busy(now) or buffs[BUFF.Silence] then mbd('waiting: busy/silenced') return false end
    if now - core.get_last_ws() < 2.0 or now - core.get_last_ja() < 1.0 then mbd('waiting: just used WS/JA') return false end

    local mpp = (player.vitals and player.vitals.mpp) or 100
    if mpp < (settings.mb_mpp or 50) and not BIG_CHAINS[p.prop] then
        chat(('MP %d%% - skipping %s burst'):format(mpp, p.prop))
        mb_pending = nil
        return false
    end

    local tier = tonumber(settings.mb_tier)
    if tier ~= 1 and tier ~= 2 and tier ~= 3 and tier ~= 5 then tier = 4 end
    local fits = {}
    for _, el in ipairs(BURST[p.prop] or {}) do fits[el] = true end
    local env = core.spell_env(player)
    if not env then return false end
    for _, el in ipairs(MB_ORDER) do
        local sp = fits[el] and TIER_SPELLS[tier][el]
        if sp and core.usable(env, player, sp) then
            mb_cast_at = now
            mb_pending = nil
            -- At tier 2 the tier 1 spell of the same element follows when this cast finishes
            local data = nil
            if tier == 2 and TIER_SPELLS[1][el] and (tonumber(settings.mb_follow) or 9) > 0 then
                data = {mb_follow_el = el, mb_chain_at = p.at}
            end
            core.cast_spell(sp, '<t>', data, ('Burst %s with %s'):format(p.prop, sp.en))
            return true
        end
    end
    for _, el in ipairs(MB_ORDER) do
        local sp = fits[el] and TIER_SPELLS[tier][el]
        if sp then
            mbd(('%s: id=%s known=%s mp=%d/%d recast=%s'):format(sp.en, tostring(sp.id),
                tostring(env.known[sp.id]), env.mp, sp.mp_cost or 0, tostring(env.recasts[sp.recast_id])))
        end
    end
    return false
end

--------------------------------------------------------------------------
-- Hooks called by the core
--------------------------------------------------------------------------
-- Before a pull and between fights, while nothing is close
function mod.idle(player, mob, buffs, now)
    return try_self_buffs(player, buffs, now) or try_party_buffs(player, buffs, now)
end

-- In melee: the magic burst gets the first move
function mod.first(player, mob, buffs, now)
    return try_mb(player, buffs, now)
end

-- In melee, in the gaps between weaponskills and abilities
function mod.gap(player, mob, buffs, now)
    if try_self_buffs(player, buffs, now) or try_party_buffs(player, buffs, now) then return true end
    return try_debuffs(player, buffs, now)
end

-- A cast of ours finished: remember when buffs were cast, and read debuff results
function mod.on_cast_finish(id, act, data, now)
    local sp = res.spells[id]
    if data and data.target and sp then
        party_cast[sp.en .. '|' .. data.target] = now
    end
    if data and data.mb_follow_el and settings.mb then
        local sp1 = TIER_SPELLS[1][data.mb_follow_el]
        if sp1 then
            mb_follow = {sp = sp1, chain_at = data.mb_chain_at or now,
                         ready_at = now + (tonumber(settings.mb_follow_wait) or 3.0)}
        end
    end
    if DEBUFF_BY_ID[id] then
        debuff_result(act, data and data.mob, DEBUFF_BY_ID[id], now)
        return 1
    end
    return nil
end

function mod.reset()
    debuff_state = {}
    mb_pending = nil
    mb_follow = nil
end

-- Party buff packet (0x076): five other members, 48 bytes each. 8 bytes of ids at +4, then
-- 2 high bits per buff at +12, then the low 8 bits of 32 buffs at +20.
function mod.on_chunk(id, data)
    if id ~= 0x076 then return false end
    pcall(function()
        for slot = 0, 4 do
            local base = slot * 48 + 4
            local pid = data:byte(base + 1) + data:byte(base + 2) * 256
                + data:byte(base + 3) * 65536 + data:byte(base + 4) * 16777216
            if pid ~= 0 then
                local set = {}
                for n = 1, 32 do
                    local low = data:byte(base + 16 + n)
                    local hi_byte = data:byte(base + 8 + math.floor((n - 1) / 4) + 1)
                    local high = math.floor(hi_byte / 4 ^ ((n - 1) % 4)) % 4
                    local buff = low + 256 * high
                    if buff ~= 255 and buff ~= 0 then set[buff] = true end
                end
                party_buffs[pid] = set
            end
        end
    end)
    return false
end

--------------------------------------------------------------------------
-- Commands, settings display, help
--------------------------------------------------------------------------
local function toggle(key, args2, label)
    if args2 == 'off' then
        settings[key] = false
    elseif args2 == 'on' then
        settings[key] = true
    else
        settings[key] = not settings[key]
    end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

local function set_number(key, text, lo, hi, usage, show)
    local n = tonumber(text)
    if n and n >= lo and n <= hi then
        settings[key] = n
        settings:save()
    elseif text ~= nil then
        chat(usage)
        return false
    end
    chat(show())
    return true
end

function mod.command(cmd, args)
    if cmd == 'en' then
        local a2 = args[2]
        if a2 == 'off' then
            settings.en_spells = false
        elseif a2 == 'on' then
            settings.en_spells = true
        elseif a2 == nil then
            settings.en_spells = not settings.en_spells
        elseif EL_ALIAS[a2] then
            settings.en_element = EL_ALIAS[a2]
            settings.en_spells = true
        else
            chat('Usage: en [on|off] | en <fire|ice|wind|earth|thunder|water>')
            return true
        end
        settings:save()
        chat('RDM En-spell: ' .. (settings.en_spells and 'on' or 'off') .. ' (' .. tostring(settings.en_element) .. ')')
    elseif cmd == 'dia' then
        local a = args[2]
        if a == 'on' or a == 'only' or a == 'off' then
            settings.dia = a
            settings:save()
        elseif a then
            chat('Usage: dia [on|only|off]')
            return true
        end
        chat(dia_name() .. ': ' .. tostring(settings.dia))
    elseif cmd == 'diatier' then
        local n = tonumber(args[2])
        if n and (n == 1 or n == 2 or n == 3) then
            settings.dia_tier = n
            settings:save()
        elseif args[2] then
            chat('Usage: diatier 1|2|3   (1 = Dia, 2 = Dia II, 3 = Dia III)')
            return true
        end
        chat('Dia tier: ' .. dia_name() .. '  (//hunter dia on|only|off decides whether it is used)')
    elseif cmd == 'debuffs' then
        toggle('debuffs', args[2], 'RDM debuffs')
    elseif cmd == 'slow' then
        toggle('slow', args[2], 'Slow II')
    elseif cmd == 'paralyze' then
        toggle('paralyze', args[2], 'Paralyze II')
    elseif cmd == 'distract' then
        toggle('distract', args[2], 'Distract III')
    elseif cmd == 'yoran' then
        toggle('yoran_skip', args[2], 'Skip Protect V / Shell V when Yoran-Oran is in the party')
    elseif cmd == 'bar' then
        -- //hunter bar sleep      //hunter bar fire      //hunter bar sleep off      //hunter bar off (clears both)
        local a = args[2] and args[2]:lower()
        if a == 'off' or a == 'none' then
            settings.bar_status, settings.bar_element = '', ''
        elseif a then
            local off = args[3] and args[3]:lower() == 'off'
            if BAR_STATUS[a] then settings.bar_status = off and '' or a
            elseif BAR_ELEMENT[a] then settings.bar_element = off and '' or a
            else
                chat('Usage: bar <sleep|poison|paralyze|blind|silence|petrify|virus|amnesia|fire|ice|wind|earth|thunder|water> [off]  or  bar off')
                return true
            end
        end
        settings:save()
        chat(('Bar spells: status %s, element %s  (kept up even with buffs off)'):format(
            bar_choice(BAR_STATUS, settings.bar_status) or 'off', bar_choice(BAR_ELEMENT, settings.bar_element) or 'off'))
    elseif cmd == 'stoneskin' then
        local a = args[2] and args[2]:lower()
        if a == 'on' or a == 'off' or a == 'auto' then
            settings.stoneskin = a
            settings:save()
        elseif a then
            chat('Usage: stoneskin [on|off|auto]   (auto = part of //hunter buffs, on = kept up even with buffs off, off = never)')
            return true
        end
        chat('Stoneskin: ' .. tostring(settings.stoneskin))
    elseif cmd == 'buffs' then
        toggle('self_buffs', args[2], 'RDM self-buffs')
    elseif cmd == 'gaininfo' then
        -- debug: which buff Hunter expects for the chosen Gain spell, and every buff that is on you right now
        local player = windower.ffxi.get_player()
        if not player then chat('no player') return true end
        local name = gain_name()
        if not name then chat('Gain spell is off') return true end
        local bid = SPELL_BUFF[name]
        local have = {}
        for _, b in ipairs(player.buffs or {}) do have[b] = true end
        core.say(('%s: spell id %s, expects buff id %s (%s), on you: %s, spell status field: %s'):format(
            name, tostring(SPELL[name] and SPELL[name].id), tostring(bid),
            tostring(bid and res.buffs[bid] and res.buffs[bid].en), tostring(bid and have[bid] or false),
            tostring(SPELL[name] and SPELL[name].status)))
        local list = {}
        for _, b in ipairs(player.buffs or {}) do
            if b ~= 255 then list[#list + 1] = ('%d=%s'):format(b, tostring(res.buffs[b] and res.buffs[b].en)) end
        end
        core.say('buffs on you: ' .. table.concat(list, ', '))
    elseif cmd == 'gain' then
        local a = args[2] and args[2]:upper()
        if a == 'OFF' or a == '0' then
            settings.gain = 'off'
        elseif a then
            local ok = false
            for _, st in ipairs(GAIN_STATS) do if a == st then ok = true end end
            if not ok then
                chat('Usage: gain [str|dex|vit|agi|int|mnd|chr|off]')
                return true
            end
            settings.gain = a
        end
        settings:save()
        chat('Gain spell: ' .. (gain_name() or 'off'))
    elseif cmd == 'refresh' then
        local a = args[2]
        if #args > 2 then
            -- the old form (six 0/1 values) now belongs to refreshslots; do not read it as a tier
            chat('Refresh slots are set with //hunter refreshslots ' .. table.concat(args, ' ', 2) ..
                '   (//hunter refresh only picks the tier: 1, 2, 3 or off)')
            return true
        end
        if a == '1' or a == '2' or a == '3' then
            settings.refresh_tier = tonumber(a)
        elseif a == 'off' or a == '0' then
            settings.refresh_tier = 0
        elseif a ~= nil then
            chat('Usage: refresh [1|2|3|off]   (slots: refreshslots)')
            return true
        end
        settings:save()
        chat('Refresh: ' .. (refresh_name() or 'off'))
    elseif cmd == 'haste' or cmd == 'refreshslots' then
        local key = (cmd == 'haste') and 'haste' or 'refresh'
        local name = (cmd == 'haste') and 'Haste II' or 'Refresh'
        if #args >= 2 then
            local vals = {}
            for i = 2, math.min(#args, 7) do
                local a = tostring(args[i]):lower()
                if a == '1' or a == 'on' then vals[#vals + 1] = true
                elseif a == '0' or a == 'off' then vals[#vals + 1] = false
                else
                    chat('Usage: ' .. cmd .. ' [0|1] x6   slots p0 (you) to p5, e.g. //hunter ' .. cmd .. ' 1 0 0 1 0 0')
                    return true
                end
            end
            for i, v in ipairs(vals) do settings[key .. (i - 1)] = v end
        end
        settings[key .. '0'] = true     -- you always keep it up
        settings:save()
        local shown = {}
        for i = 0, 5 do shown[#shown + 1] = (settings[key .. i] and '1' or '0') end
        chat(name .. ' on slots p0-p5: ' .. table.concat(shown, ' '))
    elseif cmd == 'mb' then
        if args[2] ~= nil and args[2] ~= 'on' and args[2] ~= 'off' then
            chat('Usage: mb [on|off]')
            return true
        end
        toggle('mb', args[2], 'Magic burst')
        mb_pending = nil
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
        chat(('Magic burst spells: tier %d'):format((t == 1 or t == 2 or t == 3 or t == 5) and t or 4))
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
        mb_debug = not mb_debug
        chat('MB debug: ' .. (mb_debug and 'on' or 'off'))
    elseif cmd == 'mbstop' or cmd == 'mbresume' then
        local key = (cmd == 'mbstop') and 'mb_stop' or 'mb_resume'
        local n = tonumber(args[2])
        if n and n >= 0 and n <= 100 then
            settings[key] = n
            mb_paused = false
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
    elseif cmd == 'bufftime' then
        set_number('buff_time', args[2], 120, 1800, 'Usage: bufftime <seconds, 120-1800>', function()
            return ('Haste II lasts %ds; re-cast after %ds'):format(settings.buff_time or 480, buff_gap('Haste II'))
        end)
    elseif cmd == 'refreshtime' then
        set_number('refresh_time', args[2], 60, 600, 'Usage: refreshtime <seconds, 60-600>', function()
            return ('Refresh lasts %ds; re-cast after %ds'):format(settings.refresh_time or 150, buff_gap('Refresh III'))
        end)
    elseif cmd == 'rdmstatus' then
        -- Why is (or is not) Refresh III being cast? Run this while it is not casting.
        local player = windower.ffxi.get_player()
        if not player then core.say('no player') return true end
        local now = os.clock()
        local buffs = {}
        for _, b in ipairs(player.buffs or {}) do buffs[b] = true end
        local name = refresh_name() or 'Refresh III'
        local sp, bid = SPELL[name], SPELL_BUFF[name]
        core.say(('running: %s   self_buffs: %s   refresh_time: %s   buff gap: %ds'):format(
            tostring(core.running()), tostring(settings.self_buffs), tostring(settings.refresh_time), buff_gap(name)))
        if not sp then core.say(name .. ': NOT FOUND in resources') return true end
        local env = core.spell_env(player)
        local known = env and env.known[sp.id]
        local last = party_cast[name .. '|' .. player.name]
        core.say(('%s id=%s buff id=%s  on you: %s  known: %s'):format(
            name, tostring(sp.id), tostring(bid), tostring(bid and buffs[bid] or false),
            tostring(known)))
        core.say(('MP %d/%d   recast: %s   retry wait: %.0fs   last cast: %s'):format(
            player.vitals.mp, sp.mp_cost or 0, tostring(env and env.recasts[sp.recast_id]),
            math.max(0, core.next_try(sp.id) - now), last and ('%.0fs ago'):format(now - last) or 'never'))
        core.say('casting blocked by: ' .. tostring(core.cast_block(player, buffs, now)))
        local party = windower.ffxi.get_party()
        for i = 1, 5 do
            local m = party and party['p' .. i]
            if m and m.name then
                local l = party_cast[name .. '|' .. m.name]
                core.say(('p%d %s: slot %s, in range: %s, last cast: %s'):format(i, m.name,
                    settings['refresh' .. i] and 'on' or 'off', tostring(m.mob and dist(m.mob) <= 20),
                    l and ('%.0fs ago'):format(now - l) or 'never'))
            end
        end
    elseif cmd == 'partybuffs' then
        local party = windower.ffxi.get_party()
        for i = 1, 5 do
            local m = party and party['p' .. i]
            if m and m.name then
                local set = m.mob and party_buffs[m.mob.id]
                local list = {}
                for b in pairs(set or {}) do list[#list + 1] = tostring(b) end
                table.sort(list)
                chat(('p%d %s: %s'):format(i, m.name, set and ('buffs ' .. table.concat(list, ',')) or 'no buff data (timer used)'))
            end
        end
    elseif cmd == 'rdmfile' then
        -- Debug: what is in memory, and what the saved file says about the same settings
        core.say(('in memory: debuffs=%s refresh tier=%s refresh slots=%s%s%s%s%s%s'):format(
            tostring(settings.debuffs), tostring(settings.refresh_tier),
            tostring(settings.refresh0), tostring(settings.refresh1), tostring(settings.refresh2),
            tostring(settings.refresh3), tostring(settings.refresh4), tostring(settings.refresh5)))
        local path = windower.addon_path .. 'data/RDM.xml'
        local f = io.open(path, 'r')
        if not f then core.say('no file at ' .. path) return true end
        core.say('file: ' .. path)
        for line in f:lines() do
            if line:find('debuffs') or line:find('refresh') or line:find('<[%w_]+>%s*$') or line:find('</[%w_]+>%s*$') then
                core.say('  ' .. line:gsub('^%s+', ''))
            end
        end
        f:close()
    else
        return false
    end
    return true
end

function mod.show(say, onoff)
    local function slots(key)
        local t = {}
        for i = 0, 5 do t[#t + 1] = settings[key .. i] and '1' or '0' end
        return table.concat(t, ' ')
    end
    say(('RDM: buffs %s   debuffs %s (Slow II %s, Paralyze II %s, Distract III %s)   En-spell %s (%s)'):format(
        onoff(settings.self_buffs), onoff(settings.debuffs), onoff(settings.slow ~= false), onoff(settings.paralyze ~= false),
        onoff(settings.distract ~= false), onoff(settings.en_spells), tostring(settings.en_element)))
    say(('RDM: skip Protect V / Shell V when Yoran-Oran is in the party: %s   Gain spell: %s   Dia: %s (%s)'):format(onoff(settings.yoran_skip), gain_name() or 'off', tostring(settings.dia), dia_name()))
    say(('Haste II slots p0-p5: %s   Refresh (%s) slots p0-p5: %s   Haste lasts %ss, Refresh %ss'):format(
        slots('haste'), refresh_name() or 'off', slots('refresh'), tostring(settings.buff_time or 480), tostring(settings.refresh_time or 150)))
    say(('RDM magic burst: %s   big chains only under %d%% MP   stops under %d%% MP, resumes at %d%%'):format(
        onoff(settings.mb), settings.mb_mpp or 50, tonumber(settings.mb_stop) or 25, tonumber(settings.mb_resume) or 75))
end

mod.help = {
    '//hunter yoran [on|off]   RDM: skip Protect V / Shell V while Yoran-Oran is in the party (default on)',
    '//hunter mb [on|off]   RDM: magic burst the skillchains on the target',
    '//hunter mbtier <1|2|3|4|5>   magic burst spell tier (default 4); at 2 the tier 1 spell follows right after',
    '//hunter mbdelay <seconds>   wait this long after a skillchain forms before bursting (default 1.5)',
    '//hunter mbstop <percent>   magic burst stops under this MP % (default 25)',
    '//hunter mbresume <percent>   ...and starts again at this MP % (default 75)',
    '//hunter mbmp <percent>   under this MP %, only burst Light / Darkness chains (default 50)',
    '//hunter bar <sleep|poison|...|fire|ice|...> [off]   RDM: keep a Bar-status and/or Bar-element spell up; bar off clears both',
    '//hunter stoneskin [on|off|auto]   RDM: auto = part of //hunter buffs, on = kept up even with buffs off, off = never',
    '//hunter buffs [on|off]   RDM: keep self-buffs and the party Haste II / Refresh up (off stops them; the En-spell has its own switch, //hunter en)',
    '//hunter debuffs [on|off]   RDM: keep debuffs on the target (the switch for all of them)',
    '//hunter slow|paralyze|distract [on|off]   RDM: Slow II / Paralyze II / Distract III on its own (while debuffs is on)',
    '//hunter mbfollow <seconds>   tier 2 follow-up: latest start after the chain (default 9, 0 = off)',
    '//hunter mbfollowwait <seconds>   tier 2 follow-up: pause after the tier 2 cast lands (default 3.0)',
    '//hunter rdmfile   debug: show the saved RDM settings next to what is in memory',
    '//hunter en [on|off|<element>]   RDM: En-spell on/off, or pick fire, ice, wind, earth, thunder, water',
    '//hunter haste [0|1 x6]   Haste II on party slots p0-p5, e.g. //hunter haste 1 1 0 1 0 1',
    '//hunter gain [str|dex|vit|agi|int|mnd|chr|off]   RDM: which Gain- spell to keep up (default STR)',
    '//hunter dia [on|only|off]   RDM: Dia as a debuff, separate from //hunter debuffs (on = also, only = instead of Slow II / Paralyze II / Distract III)',
    '//hunter diatier [1|2|3]    RDM: which Dia to use: 1 = Dia, 2 = Dia II, 3 = Dia III (default 3)',
    '//hunter gaininfo   debug: the buff id expected for the Gain spell, and every buff on you',
    '//hunter refresh [1|2|3|off]   RDM: which Refresh to keep up (1 = Refresh, 2 = II, 3 = III)',
    '//hunter refreshslots [0|1 x6]   Refresh on party slots p0-p5',
    '//hunter bufftime <sec>   how long your Haste II lasts (default 480)',
    '//hunter refreshtime <sec>   how long your Refresh lasts (default 150)',
    '//hunter partybuffs   show the buffs the script can see on your party',
    '//hunter rdmstatus   why Refresh III is or is not being cast right now',
}

return mod
