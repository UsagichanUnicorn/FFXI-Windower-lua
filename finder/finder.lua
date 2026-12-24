_addon.name     = 'finder'
_addon.author   = 'UsagichanUnicorn'
_addon.version  = '0.2'
_addon.commands = {'finder'}

-- Shows distance and direction to a Sortie boss using the game's widescan tracking (the same trick
-- the Sortie addon uses), so it works from across the whole map. Defaults to Abject Obdella.
--   //finder                 show what is being tracked
--   //finder a .. h          track that sector's boss (a = Abject Obdella, b = Biune Porxie, ...)
--   //finder <number>        track any entity by its index
--   //finder on | off        show / hide the window
-- Only one thing can be tracked at a time, so unload the Sortie addon (//lua u sortie) while using this.

local packets = require('packets')
local texts   = require('texts')
local config  = require('config')

local BOSSES = {
    a = {'Abject Obdella', 144},        b = {'Biune Porxie', 223},
    c = {'Cachaemic Bhoot', 285},       d = {'Demisang Deleterious', 373},
    e = {'Esurient Botulus', 427},      f = {'Fetid Ixion', 498},
    g = {'Gyvewrapped Naraka', 552},    h = {'Haughty Tulittia', 622},
}

local defaults = {pos_x = 400, pos_y = 200, font_size = 16, index = 144, label = 'Abject Obdella'}
local settings = config.load(defaults)

local win = texts.new('', {
    pos = {x = settings.pos_x, y = settings.pos_y},
    bg = {alpha = 190, visible = true},
    text = {font = 'Consolas', size = settings.font_size,
        stroke = {width = 2, alpha = 255, red = 0, green = 0, blue = 0}},
    flags = {draggable = true},
    padding = 6,
})

local enabled = true
local last_poll, last_request = 0, -100
local target_x, target_y, target_at = nil, nil, 0
local saved_x, saved_y = settings.pos_x, settings.pos_y

local function say(msg) windower.add_to_chat(207, 'finder: ' .. msg) end

local function request_track()
    local ok = pcall(function()
        packets.inject(packets.new('outgoing', 0x0F5, {['Index'] = settings.index, ['_junk1'] = 0}))
    end)
    last_request = os.clock()
    return ok
end

windower.register_event('incoming chunk', function(id, original)
    if id ~= 0x0F5 then return end
    local p = packets.parse('incoming', original)
    if p and p['Index'] == settings.index and p['X'] and p['Y'] then
        target_x, target_y, target_at = p['X'], p['Y'], os.clock()
    end
end)

local COMPASS = {'E', 'NE', 'N', 'NW', 'W', 'SW', 'S', 'SE'}
local function compass(a)
    local idx = math.floor(((a * 180 / math.pi) % 360 + 22.5) / 45) % 8
    return COMPASS[idx + 1]
end

local function turn_text(rel)   -- positive = to your left
    local d = math.floor(math.abs(rel) * 180 / math.pi + 0.5)
    if d <= 15 then return 'straight ahead' end
    if d >= 165 then return 'directly behind you' end
    return ('%d deg to your %s'):format(d, rel > 0 and 'left' or 'right')
end

local function refresh()
    local info = windower.ffxi.get_info()
    local me = windower.ffxi.get_mob_by_target('me')
    if not enabled or not info or not info.logged_in or not me then
        win:hide()
        return
    end
    local now = os.clock()
    if now - last_request > 15 then request_track() end

    local lines = {'Tracking: ' .. settings.label}
    local m = windower.ffxi.get_mob_by_index(settings.index)
    if m and (m.status == 2 or m.status == 3) then
        lines[#lines + 1] = 'Dead'
    else
        local x, y = target_x, target_y
        if m and m.x and m.y and m.name and m.name ~= '' then x, y = m.x, m.y end   -- exact when it is loaded
        if not x then
            lines[#lines + 1] = 'Waiting for widescan...'
        else
            local dx, dy = x - me.x, y - me.y
            local a = math.atan2(dy, dx)
            local rel = (a + (me.facing or 0) + math.pi) % (2 * math.pi) - math.pi
            lines[#lines + 1] = ('%dy  %s'):format(math.floor(math.sqrt(dx * dx + dy * dy) + 0.5), compass(a))
            lines[#lines + 1] = turn_text(rel)
            if not (m and m.name and m.name ~= '') and now - target_at > 10 then
                lines[#lines + 1] = '(position is ' .. math.floor(now - target_at) .. 's old)'
            end
        end
    end
    win:text(table.concat(lines, '\n'))
    win:show()
end

windower.register_event('prerender', function()
    local now = os.clock()
    if now - last_poll >= 0.2 then
        last_poll = now
        refresh()
    end
    local x, y = win:pos()
    if x and y and (x ~= saved_x or y ~= saved_y) then
        settings.pos_x, settings.pos_y = x, y
        saved_x, saved_y = x, y
        settings:save()
    end
end)

windower.register_event('zone change', function()
    target_x, target_y = nil, nil
    last_request = -100
end)
windower.register_event('unload', function() win:destroy() end)

windower.register_event('addon command', function(cmd)
    cmd = cmd and cmd:lower() or ''
    if cmd == 'off' then
        enabled = false
        win:hide()
        say('hidden (//finder on to show)')
    elseif cmd == 'on' then
        enabled = true
        say('showing')
    elseif BOSSES[cmd] then
        settings.label, settings.index = BOSSES[cmd][1], BOSSES[cmd][2]
        settings:save()
        target_x, target_y = nil, nil
        enabled = true
        request_track()
        say('tracking ' .. settings.label)
    elseif tonumber(cmd) then
        settings.index = tonumber(cmd)
        settings.label = 'entity ' .. settings.index
        settings:save()
        target_x, target_y = nil, nil
        enabled = true
        request_track()
        say('tracking ' .. settings.label)
    else
        say(('tracking %s (index %d).  //finder a-h, //finder <index>, //finder on/off'):format(settings.label, settings.index))
    end
end)
