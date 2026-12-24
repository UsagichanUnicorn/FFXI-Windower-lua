_addon.name     = 'limbus'
_addon.author   = 'UsagichanUnicorn'
_addon.version  = '0.1'
_addon.commands = {'limbus'}

-- Shows which Limbus floors you have data for. The window only appears inside Temenos or
-- Apollyon, and shows that zone's sectors and floors. [O] = you hold that floor's
-- Temporary Item, [ ] = you do not.
--
--   //limbus size <number>   text size
--   //limbus show            show the window anywhere (to drag it into place), again to hide
--   //limbus names           print every item in your Temporary Items bag (to check item names)
-- Drag the window to move it; the position is remembered.

local texts  = require('texts')
local config = require('config')
local res    = require('resources')
require('strings')

local defaults = {
    pos_x = 20,
    pos_y = 300,
    font_size = 14,
}
local settings = config.load(defaults)

local function say(msg)
    windower.add_to_chat(207, 'limbus: ' .. msg)
end

--------------------------------------------------------------------------
-- Zones, bag, layouts
--------------------------------------------------------------------------
local ZONE = {}      -- zone id -> 'temenos' | 'apollyon'
for id, z in pairs(res.zones) do
    if z.en == 'Temenos' then ZONE[id] = 'temenos' end
    if z.en == 'Apollyon' then ZONE[id] = 'apollyon' end
end

local TEMP_BAG = 3
for id, b in pairs(res.bags) do
    if b.en == 'Temporary' then TEMP_BAG = b.id or id end
end

-- Rows in display order. key = sector as read from the item name.
local LAYOUT = {
    temenos = {
        title = 'Temenos',
        rows = {
            {key = 'N', label = 'N', floors = 4},
            {key = 'W', label = 'W', floors = 4},
            {key = 'E', label = 'E', floors = 4},
            {key = 'C', label = 'C', floors = 3},
        },
    },
    apollyon = {
        title = 'Apollyon',
        rows = {
            {key = 'NW', label = 'NW', floors = 5},
            {key = 'SW', label = 'SW', floors = 4},
            {key = 'NE', label = 'NE', floors = 5},
            {key = 'SE', label = 'SE', floors = 4},
        },
    },
}

--------------------------------------------------------------------------
-- Reading item names
--   Temenos:  "Tem. N-F1"  /  "Temenos North Tower F1 Data"   (N, W, E, C)
--   Apollyon: "NW Apollyon #1" (NW/SW/NE/SE). The long name is matched loosely as a fallback.
--             //limbus names shows what the game calls your items.
--------------------------------------------------------------------------
local function parse_name(name)
    if not name or name == '' then return nil end

    local sec, fl = name:match('^Tem%.%s*(%u)%-F(%d)')
    if not sec then
        local word
        word, fl = name:match('^Temenos%s+(%a+)%s+Tower%s+F(%d)')
        sec = word and word:sub(1, 1):upper()
    end
    if sec and fl then return 'temenos', sec, tonumber(fl) end

    -- Apollyon: "NW Apollyon #1" (sector, then floor number)
    local asec, afl = name:match('^(%u%u)%s+Apollyon%s*#(%d+)')
    if asec and afl then return 'apollyon', asec, tonumber(afl) end

    local lower = name:lower()
    if lower:find('apo', 1, true) then
        local ns = lower:find('north', 1, true) and 'N' or (lower:find('south', 1, true) and 'S' or nil)
        local we = lower:find('west', 1, true) and 'W' or (lower:find('east', 1, true) and 'E' or nil)
        local sector = (ns and we) and (ns .. we) or name:match('%f[%a]([NS][WE])%f[%A]')
        local floor = name:match('[#F]%-?(%d)')
        if sector and floor then return 'apollyon', sector, tonumber(floor) end
    end
    return nil
end

local parsed = {}    -- item id -> {zone, sector, floor} or false
local function item_info(id)
    local cached = parsed[id]
    if cached ~= nil then return cached or nil end
    local r = res.items[id]
    local z, s, f
    if r then
        z, s, f = parse_name(r.en)
        if not z then z, s, f = parse_name(r.enl) end
    end
    parsed[id] = z and {zone = z, sector = s, floor = f} or false
    return parsed[id] or nil
end

-- Which floors we hold: have['temenos:N:1'] = true
local function scan_floors()
    local have = {}
    local items = windower.ffxi.get_items(TEMP_BAG)
    if type(items) ~= 'table' then return have end
    for i = 1, (items.max or 80) do
        local it = items[i]
        if it and it.id and it.id ~= 0 then
            local info = item_info(it.id)
            if info then
                have[info.zone .. ':' .. info.sector .. ':' .. info.floor] = true
            end
        end
    end
    return have
end

--------------------------------------------------------------------------
-- The window
--------------------------------------------------------------------------
local win = texts.new('', {
    pos = {x = settings.pos_x, y = settings.pos_y},
    bg = {alpha = 160, visible = true},
    text = {font = 'Consolas', size = settings.font_size,
        stroke = {width = 2, alpha = 255, red = 0, green = 0, blue = 0}},
    flags = {draggable = true, bold = false},
    padding = 6,
})
win:hide()

local saved_x, saved_y = settings.pos_x, settings.pos_y
local seen_x, seen_y, moved_at = nil, nil, 0
local force_show = false
local last_text = nil
local last_poll = 0

local GREEN = '\\cs(80,255,80)'
local RESET = '\\cr'

local function build_text(zone, have)
    local layout = LAYOUT[zone]
    local label_w = 0
    for _, row in ipairs(layout.rows) do
        label_w = math.max(label_w, #row.label)
    end

    local width = 0
    local body = {}
    for _, row in ipairs(layout.rows) do
        local cells = {}
        for f = 1, row.floors do
            if have[zone .. ':' .. row.key .. ':' .. f] then
                cells[#cells + 1] = GREEN .. '[O]' .. RESET
            else
                cells[#cells + 1] = '[ ]'
            end
        end
        body[#body + 1] = row.label .. string.rep(' ', label_w - #row.label) .. ' ' .. table.concat(cells)
        width = math.max(width, label_w + 1 + row.floors * 3)
    end

    local title = layout.title
    local pad = math.max(0, math.floor((width - #title) / 2))
    return string.rep(' ', pad) .. title .. '\n\n' .. table.concat(body, '\n')
end

local function current_zone()
    local info = windower.ffxi.get_info()
    if not info or not info.logged_in then return nil end
    return ZONE[info.zone]
end

local function refresh()
    local zone = current_zone()
    if not zone and force_show then zone = 'temenos' end
    if not zone then
        win:hide()
        last_text = nil
        return
    end
    local str = build_text(zone, scan_floors())
    if str ~= last_text then
        win:text(str)
        last_text = str
    end
    win:show()
end

windower.register_event('prerender', function()
    local now = os.clock()
    if now - last_poll >= 0.5 then
        last_poll = now
        refresh()
    end

    -- Remember where the window was dragged to, once it has sat still for a second
    local x, y = win:pos()
    if not x or not y then return end
    if x == saved_x and y == saved_y then
        seen_x, seen_y = nil, nil
    elseif x ~= seen_x or y ~= seen_y then
        seen_x, seen_y, moved_at = x, y, now
    elseif now - moved_at > 1 then
        settings.pos_x, settings.pos_y = x, y
        saved_x, saved_y = x, y
        settings:save()
    end
end)

windower.register_event('zone change', function()
    last_text = nil
    last_poll = 0
end)

windower.register_event('unload', function()
    local x, y = win:pos()
    if x and y and (x ~= saved_x or y ~= saved_y) then
        settings.pos_x, settings.pos_y = x, y
        settings:save()
    end
    win:destroy()
end)

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------
windower.register_event('addon command', function(command, arg)
    command = command and command:lower() or ''
    if command == 'size' then
        local n = tonumber(arg)
        if n and n >= 6 and n <= 72 then
            settings.font_size = math.floor(n)
            win:size(settings.font_size)
            settings:save()
        elseif arg ~= nil then
            say('Size takes a number from 6 to 72.')
            return
        end
        say('Text size: ' .. tostring(settings.font_size))
    elseif command == 'show' then
        force_show = not force_show
        last_poll = 0
        say(force_show and 'Showing the window everywhere. Drag it into place, then //limbus show again.'
            or 'Back to showing only inside Temenos and Apollyon.')
    elseif command == 'names' then
        local items = windower.ffxi.get_items(TEMP_BAG)
        local n = 0
        if type(items) == 'table' then
            for i = 1, (items.max or 80) do
                local it = items[i]
                if it and it.id and it.id ~= 0 then
                    local r = res.items[it.id]
                    local info = item_info(it.id)
                    say(('%s | %s  ->  %s'):format(r and r.en or '?', r and r.enl or '?',
                        info and (info.zone .. ' ' .. info.sector .. ' F' .. info.floor) or 'not recognised'))
                    n = n + 1
                end
            end
        end
        if n == 0 then say('Your Temporary Items bag is empty.') end
    else
        say('//limbus size <number>   text size')
        say('//limbus show   show the window anywhere (to move it), again to hide')
        say('//limbus names  list your Temporary Items and how they were read')
    end
end)
