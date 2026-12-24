-- COR module for hunter. Loaded when COR is your main or sub job.
--
--   Corsair's Roll   kept up (extra experience, capacity and exemplar points).
--   Second roll      //hunter roll2 <name> keeps a second roll up as well (COR main only: a COR sub job can only
--                    bestow one roll). //hunter roll2 off leaves it out.
--   Double-Up        right after a roll, Double-Up is used to try for that roll's lucky number. It stops once the
--                    roll reaches the lucky number or passes it, or is at 6 or higher (so it never risks a bust
--                    from a high total). //hunter doubleup off turns it off.
--   Ranged attacks   one ranged attack every 90 seconds (//hunter ranged <seconds>) in a fight, to train
--                    Marksmanship. Needs a ranged weapon and ammo equipped. Sent only in the gaps between other actions.
-- A roll that busts is simply rolled again when Phantom Roll is ready.
local core = ...
local config, res = core.config, core.res
local chat = core.chat

local defaults = {
    roll = true,          -- keep Corsair's Roll up
    roll2 = '',           -- second roll to keep up (the roll's name, '' = none)
    doubleup = true,      -- Double-Up for the lucky number
    ranged = true,        -- an occasional ranged attack to train Marksmanship
    ranged_every = 90,    -- seconds between ranged attacks
}
local settings = config.load('data/COR.xml', defaults)
local mod = {settings = settings}

local STOP_AT = 6   -- a roll at this total or higher is never Doubled-Up

-- Lucky numbers, from bg-wiki's COR page
local LUCKY = {
    ["Corsair's Roll"] = 5, ["Ninja Roll"] = 4, ["Hunter's Roll"] = 4, ["Chaos Roll"] = 4, ["Magus's Roll"] = 2,
    ["Healer's Roll"] = 3, ["Drachen Roll"] = 4, ["Choral Roll"] = 2, ["Monk's Roll"] = 3, ["Beast Roll"] = 4,
    ["Samurai Roll"] = 2, ["Evoker's Roll"] = 5, ["Rogue's Roll"] = 5, ["Warlock's Roll"] = 4, ["Fighter's Roll"] = 5,
    ["Puppet Roll"] = 3, ["Gallant's Roll"] = 3, ["Wizard's Roll"] = 5, ["Dancer's Roll"] = 3, ["Scholar's Roll"] = 2,
    ["Naturalist's Roll"] = 3, ["Runeist's Roll"] = 4, ["Bolter's Roll"] = 3, ["Caster's Roll"] = 2,
    ["Courser's Roll"] = 3, ["Blitzer's Roll"] = 4, ["Tactician's Roll"] = 5, ["Allies' Roll"] = 3,
    ["Miser's Roll"] = 5, ["Companion's Roll"] = 2, ["Avenger's Roll"] = 4,
}

-- Every roll in the game's data: by ability id, and by a short key ("samurai", "fighters", "corsairs")
local ROLL_BY_ID, ROLL_BY_KEY, ROLL_NAMES = {}, {}, {}
local function key_of(name)
    return (name:lower():gsub("%s*roll$", ""):gsub("'s$", ""):gsub("[^%a]", ""))
end
for id, v in pairs(res.job_abilities) do
    if v.type == 'CorsairRoll' then
        ROLL_BY_ID[v.id or id] = v.en
        ROLL_BY_KEY[key_of(v.en)] = v.en
        ROLL_NAMES[#ROLL_NAMES + 1] = v.en
    end
end
table.sort(ROLL_NAMES)

core.register_ja_names({'Double-Up'})
core.register_ja_names(ROLL_NAMES)
core.register_buff_names(ROLL_NAMES)
core.register_buff_names({'Double-Up Chance'})

-- The roll we are working on: {name =, value =}, from the game's own messages
local cur = nil

function mod.on_action(act)
    local me = windower.ffxi.get_player()
    if not me or act.actor_id ~= me.id or act.category ~= 6 then return false end
    local tg = act.targets and act.targets[1]
    local a = tg and tg.actions and tg.actions[1]
    if not a then return false end
    local msg, value = a.message, a.param
    if (msg == 420 or msg == 422) and ROLL_BY_ID[act.param] then     -- "The total comes to N"
        cur = {name = ROLL_BY_ID[act.param], value = value}
        chat(('%s: %d'):format(cur.name, value))
    elseif (msg == 424 or msg == 425) and cur then                    -- Double-Up: "increases to N"
        cur.value = value
        chat(('%s: %d'):format(cur.name, value))
    elseif msg == 426 then                                            -- Double-Up: Bust
        if cur then chat(cur.name .. ': bust') end
        cur = nil
    end
    return false
end

-- Do we Double-Up right now?
local function want_double_up(c)
    if not settings.doubleup or not cur then return false end
    local chance = core.BUFF['Double-Up Chance']
    if not chance or not c.buffs[chance] then return false end
    local lucky = LUCKY[cur.name]
    return lucky ~= nil and cur.value < STOP_AT and cur.value < lucky
end

local function roll_needed(c, name)
    local id = core.BUFF[name]
    return id and not c.buffs[id] and not want_double_up(c)
end

mod.ja = {
    {name = 'Double-Up', tgt = '<me>', need = want_double_up},
    {name = "Corsair's Roll", tgt = '<me>', need = function(c)
        return settings.roll and c.has('COR') and roll_needed(c, "Corsair's Roll")
    end},
}
-- One entry per roll for the second roll; only the chosen one is ever wanted
for _, name in ipairs(ROLL_NAMES) do
    if name ~= "Corsair's Roll" then
        mod.ja[#mod.ja + 1] = {name = name, tgt = '<me>', need = function(c)
            if settings.roll2 ~= name or not c.main('COR') then return false end
            -- Corsair's Roll goes first when it is on
            local first = core.BUFF["Corsair's Roll"]
            if settings.roll and first and not c.buffs[first] then return false end
            return roll_needed(c, name)
        end}
    end
end

-- Ranged attack for Marksmanship, in the gaps
local last_ra = 0
local ra_noted = false
local function ranged_ready()
    local ok, yes = pcall(function()
        local eq = windower.ffxi.get_items().equipment
        return eq.range ~= 0 and eq.ammo ~= 0
    end)
    return ok and yes
end

function mod.gap(player, mob, buffs, now)
    if not settings.ranged or not mob or now - last_ra < (tonumber(settings.ranged_every) or 90) then return false end
    if core.cast_busy(now) or core.dist(mob) > 20 then return false end
    if not ranged_ready() then
        if not ra_noted then
            ra_noted = true
            chat('Ranged attack skipped: no ranged weapon and ammo equipped')
        end
        return false
    end
    ra_noted = false
    last_ra = now
    core.game_cmd('/ra <t>')
    core.set_last_ja(now)
    chat('Ranged attack (Marksmanship)')
    return true
end

function mod.reset() cur = nil end

local function flag(key, label, args)
    if args[2] == 'on' then settings[key] = true
    elseif args[2] == 'off' then settings[key] = false
    elseif args[2] == nil then settings[key] = not settings[key]
    else chat('Usage: ' .. label .. ' [on|off]') return end
    settings:save()
    chat(label .. ': ' .. (settings[key] and 'on' or 'off'))
end

function mod.command(cmd, args)
    if cmd == 'roll' then
        flag('roll', "Corsair's Roll", args)
    elseif cmd == 'doubleup' then
        flag('doubleup', 'Double-Up', args)
    elseif cmd == 'roll2' then
        local text = table.concat(args, ' ', 2)
        if text == '' then
            chat('Second roll: ' .. (settings.roll2 ~= '' and settings.roll2 or 'none'))
        elseif text == 'off' or text == 'none' then
            settings.roll2 = ''
            settings:save()
            chat('Second roll: none')
        else
            local name = ROLL_BY_KEY[key_of(text)]
            if not name then
                chat('Unknown roll "' .. text .. '". Try e.g. roll2 samurai')
            elseif name == "Corsair's Roll" then
                chat("Corsair's Roll is already the first roll")
            else
                settings.roll2 = name
                settings:save()
                chat(('Second roll: %s (lucky number %s)'):format(name, tostring(LUCKY[name] or '?')))
            end
        end
    elseif cmd == 'ranged' then
        local n = tonumber(args[2])
        if n then
            if n < 10 or n > 3600 then chat('Usage: ranged [on|off|<seconds, 10-3600>]') return true end
            settings.ranged_every = n
            settings.ranged = true
            settings:save()
            chat(('Ranged attacks: on, every %d seconds'):format(n))
        else
            flag('ranged', 'Ranged attacks', args)
        end
    else
        return false
    end
    return true
end

function mod.show(say, onoff)
    say(("COR corsair's roll: %s   second roll: %s   Double-Up: %s   ranged: %s (every %ds)"):format(
        onoff(settings.roll), settings.roll2 ~= '' and settings.roll2 or 'none', onoff(settings.doubleup),
        onoff(settings.ranged), tonumber(settings.ranged_every) or 90))
end

mod.help = {
    "//hunter roll [on|off]       COR: keep Corsair's Roll up",
    "//hunter roll2 <name>|off    COR: a second roll to keep up, e.g. roll2 samurai (COR main only)",
    "//hunter doubleup [on|off]   COR: Double-Up for the lucky number (stops at the lucky number or 6+)",
    "//hunter ranged [on|off|<seconds>]   COR: a ranged attack every 90 s to train Marksmanship",
}

return mod
