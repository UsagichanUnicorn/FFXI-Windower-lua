-- Web GUI for hunter. Loaded by hunter.lua (it passes in what it needs). Command: //hunter gui [on|off|port <n>|redirect on|off|newtoken]
--
-- Hunter starts a tiny web server that only listens on this computer (127.0.0.1). Open the address it prints in any
-- browser on this PC: you get the settings for your current jobs (change them with the mouse) and a live copy of the
-- lines shown in the on-screen window. Nothing to install: the web page is the file gui.html in this folder.
--
-- Safety: the server only answers requests from this computer, every request needs the secret token (it is part of
-- the address, stored in data/settings.xml so the address stays the same), and the browser's Host header is checked.
-- If this Windower has no LuaSocket ("socket"), a read-only page (gui_view.html) is written instead, which you can open
-- from the folder; it refreshes itself every 2 seconds.
local core, ctx = ...
local settings, chat = ctx.settings, ctx.chat
local reg = ctx.config_reg

local M = {}

--------------------------------------------------------------------------
-- Log: every line hunter writes to its on-screen window is kept here too
--------------------------------------------------------------------------
local LOG_MAX = 500
local log, log_id = {}, 0

function M.log(msg)
    log_id = log_id + 1
    log[#log + 1] = {id = log_id, t = os.date('%H:%M:%S'), text = tostring(msg)}
    if #log > LOG_MAX then table.remove(log, 1) end
end

--------------------------------------------------------------------------
-- JSON (small encoder: numbers, strings, booleans, arrays, objects)
--------------------------------------------------------------------------
local ESC = {['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
local function jstr(s)
    return '"' .. (tostring(s):gsub('[%c"\\]', function(c) return ESC[c] or string.format('\\u%04x', c:byte()) end)) .. '"'
end

local function jenc(v)
    local t = type(v)
    if t == 'string' then return jstr(v)
    elseif t == 'number' then
        if v ~= v or v == math.huge or v == -math.huge then return 'null' end
        return string.format('%.14g', v)
    elseif t == 'boolean' then return tostring(v)
    elseif t == 'table' then
        local parts = {}
        if v.__arr then
            for i = 1, #v do parts[i] = jenc(v[i]) end
            return '[' .. table.concat(parts, ',') .. ']'
        end
        local keys = {}
        for k in pairs(v) do if k ~= '__arr' then keys[#keys + 1] = tostring(k) end end
        table.sort(keys)
        for _, k in ipairs(keys) do parts[#parts + 1] = jstr(k) .. ':' .. jenc(v[k]) end
        return '{' .. table.concat(parts, ',') .. '}'
    end
    return 'null'
end
local function arr(t) t.__arr = true return t end

--------------------------------------------------------------------------
-- Settings shown in the GUI: the core settings and those of the job modules you have on now
--------------------------------------------------------------------------
-- Help text and order come from the comments in the source file's "local defaults = { ... }" block
local comment_cache = {}
local function source_info(src)
    if comment_cache[src] then return comment_cache[src] end
    local info = {help = {}, order = {}}
    local f = io.open(windower.addon_path .. src, 'r')
    if f then
        local inside = false
        for line in f:lines() do
            if not inside then
                if line:match('^local defaults = {') then inside = true end
            elseif line:match('^}') then
                break
            else
                local k, rest = line:match('^    ([%a_][%w_]*)%s*=(.*)$')
                if k then
                    info.order[#info.order + 1] = k
                    local c = rest:match('%-%-%s*(.-)%s*$')
                    if c and c ~= '' then info.help[k] = c end
                end
            end
        end
        f:close()
    end
    comment_cache[src] = info
    return info
end

local function hidden(key) return key:sub(1, 3) == 'gui' end

-- Settings that only take one of a few words get a dropdown. These are the words each job's own command accepts and
-- stores ('' is shown as "off"). A setting that is not listed here is a plain text or number box.
local EL6 = {'fire', 'ice', 'wind', 'earth', 'thunder', 'water'}
local function with(list, ...) local t = {} for _, v in ipairs(list) do t[#t + 1] = v end for _, v in ipairs({...}) do t[#t + 1] = v end return t end
local OPTIONS = {
    ['data/BRD.xml'] = {threnody_el = {'Fire', 'Ice', 'Wind', 'Earth', 'Ltng.', 'Water', 'Light', 'Dark'}},
    ['data/NIN.xml'] = {stance = {'innin', 'yonin', 'off'}},
    ['data/PLD.xml'] = {enlight_spell = {'I', 'II', 'off'}},
    ['data/RDM.xml'] = {
        dia = {'on', 'only', 'off'},
        stoneskin = {'auto', 'on', 'off'},
        en_element = EL6,
        bar_element = with({''}, unpack(EL6)),
        bar_status = {'', 'sleep', 'poison', 'paralyze', 'blind', 'silence', 'petrify', 'virus', 'amnesia'},
        gain = {'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR', 'off'}},
    ['data/RUN.xml'] = {mode = {'tank', 'melee', 'burst'}, ward = {'Vallation', 'Valiance', 'off'}},
    ['data/SCH.xml'] = {arts = {'dark', 'light', 'off'}, helix = with(EL6, 'light', 'dark', 'off')},
    ['data/PUP.xml'] = {maneuver = {'', 'Fire Maneuver', 'Ice Maneuver', 'Wind Maneuver', 'Earth Maneuver',
                                    'Thunder Maneuver', 'Water Maneuver', 'Light Maneuver', 'Dark Maneuver'}},
}
local function options_for(path, key)
    local o = OPTIONS[path]
    return o and o[key]
end

local function section_items(path, src)
    local r = reg[path]
    if not r or not r.defaults then return nil end
    local info = source_info(src)
    local seen, keys = {}, {}
    for _, k in ipairs(info.order) do
        local d = r.defaults[k]
        if d ~= nil and not seen[k] and not hidden(k) and type(d) ~= 'table' then seen[k] = true keys[#keys + 1] = k end
    end
    local rest = {}
    for k, d in pairs(r.defaults) do
        if type(k) == 'string' and not seen[k] and not hidden(k) and type(d) ~= 'table' then rest[#rest + 1] = k end
    end
    table.sort(rest)
    for _, k in ipairs(rest) do keys[#keys + 1] = k end
    local items = arr{}
    for _, k in ipairs(keys) do
        local d = r.defaults[k]
        local v = r.settings[k]
        if type(v) ~= type(d) then v = d end
        local item = {key = k, type = type(d), value = v, help = info.help[k] or ''}
        local opts = type(d) == 'string' and options_for(path, k)
        if opts then item.options = arr{} for _, o in ipairs(opts) do item.options[#item.options + 1] = o end end
        items[#items + 1] = item
    end
    return items
end

local function sections()
    local out, used = arr{}, {}
    local function add(path, title, src)
        if used[path] then return end
        used[path] = true
        local items = section_items(path, src)
        if items and #items > 0 then out[#out + 1] = {id = path, title = title, items = items} end
    end
    add('core', 'Hunter (all jobs)', 'hunter.lua')
    for _, m in ipairs(ctx.get_mods()) do
        if m == core.mb_module then add('data/MB.xml', 'Magic burst', 'mb.lua')
        elseif m.job then add('data/' .. m.job .. '.xml', m.job, 'jobs/' .. m.job .. '.lua') end
    end
    return out
end

-- Change one setting. Only existing settings of the same type, only in sections that are registered.
local function set_value(section, key, text)
    local r = reg[section]
    if not r or type(key) ~= 'string' or hidden(key) then return false, 'unknown setting' end
    local d = r.defaults[key]
    if d == nil or type(d) == 'table' then return false, 'unknown setting' end
    local v
    if type(d) == 'boolean' then
        if text == 'true' then v = true elseif text == 'false' then v = false else return false, 'expected true or false' end
    elseif type(d) == 'number' then
        v = tonumber(text)
        if not v or v ~= v or v == math.huge or v == -math.huge then return false, 'expected a number' end
    else
        if #text > 200 or text:find('[%c]') then return false, 'text too long or has control characters' end
        local opts = options_for(section, key)
        if opts then
            local ok = false
            for _, o in ipairs(opts) do if o == text then ok = true end end
            if not ok then return false, 'not one of the choices' end
        end
        v = text
    end
    r.settings[key] = v
    r.settings:save()
    if ctx.on_change then pcall(ctx.on_change, section, key, v) end   -- same follow-up as the command would do
    return true, v
end

--------------------------------------------------------------------------
-- HTTP
--------------------------------------------------------------------------
local socket_ok, socket = pcall(require, 'socket')
local server, port, last_poll = nil, nil, 0
local static_at = 0

local function token() return tostring(settings.gui_token or '') end

local function make_token()
    math.randomseed(os.time() + math.floor(os.clock() * 1000000))
    local t = {'k'}
    for _ = 1, 20 do t[#t + 1] = string.format('%x', math.random(0, 15)) end
    settings.gui_token = table.concat(t)   -- starts with a letter: a number-looking value would be saved as a number
    settings:save()
end

local function respond(client, code, ctype, body)
    client:send(('HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nCache-Control: no-store\r\n'
        .. 'X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nConnection: close\r\n\r\n'):format(code, ctype, #body) .. body)
end

local function json_reply(client, code, tbl) respond(client, code, 'application/json; charset=utf-8', jenc(tbl)) end

local function unescape(s)
    s = s:gsub('+', ' ')
    return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end
local function parse_form(s)
    local t = {}
    for k, v in (s or ''):gmatch('([^&=]+)=([^&]*)') do t[unescape(k)] = unescape(v) end
    return t
end

local function state_table(since)
    local st = ctx.get_status()
    local lines = arr{}
    for _, e in ipairs(log) do if e.id > since then lines[#lines + 1] = e end end
    return {ok = true, running = st.running, lock = st.lock or '', jobs = st.jobs or '', filter = st.filter or '',
            ws = st.ws or '', last = log_id, log = lines}
end

local function handle(client)
    client:settimeout(0.25)
    local line = client:receive('*l')
    if not line then return end
    local method, target = line:match('^(%u+) (%S+)')
    if not method then return end
    local headers = {}
    for _ = 1, 60 do
        local h = client:receive('*l')
        if not h or h == '' then break end
        local k, v = h:match('^([^:]+):%s*(.*)$')
        if k then headers[k:lower()] = v end
    end
    local body = ''
    local len = tonumber(headers['content-length']) or 0
    if len > 0 and len <= 4096 then body = client:receive(len) or '' end

    local path, query = target:match('^([^?]*)%??(.*)$')
    local q = parse_form(query)

    -- Only this computer, addressed by its own name; cross-site pages cannot read or change anything
    local host = (headers.host or ''):lower()
    if host ~= '127.0.0.1:' .. port and host ~= 'localhost:' .. port then
        return respond(client, '403 Forbidden', 'text/plain', 'forbidden')
    end
    local origin = headers.origin
    if origin and origin:lower() ~= 'http://127.0.0.1:' .. port and origin:lower() ~= 'http://localhost:' .. port then
        return respond(client, '403 Forbidden', 'text/plain', 'forbidden')
    end
    local given = headers['x-token'] or q.t
    -- Optional (//hunter gui redirect on): the bare address sends you on to the one with the secret in it
    if not given and settings.gui_redirect and method == 'GET' and path == '/' then
        client:send(('HTTP/1.1 302 Found\r\nLocation: /?t=%s\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n'):format(token()))
        return
    end
    if not given or given ~= token() then
        return respond(client, '403 Forbidden', 'text/plain', 'Open the address hunter printed in the game chat (//hunter gui shows it again).')
    end

    if method == 'GET' and (path == '/' or path == '/index.html') then
        local f = io.open(windower.addon_path .. 'gui.html', 'rb')
        if not f then return respond(client, '404 Not Found', 'text/plain', 'gui.html is missing from the hunter folder') end
        local html = f:read('*a')
        f:close()
        return respond(client, '200 OK', 'text/html; charset=utf-8', html)
    elseif method == 'GET' and path == '/api/state' then
        return json_reply(client, '200 OK', state_table(tonumber(q.since) or 0))
    elseif method == 'GET' and path == '/api/settings' then
        return json_reply(client, '200 OK', {ok = true, sections = sections()})
    elseif method == 'POST' and path == '/api/set' then
        local f = parse_form(body)
        local ok, res = set_value(f.section or '', f.key, f.value or '')
        if ok then return json_reply(client, '200 OK', {ok = true, value = res}) end
        return json_reply(client, '400 Bad Request', {ok = false, error = res})
    elseif method == 'POST' and path == '/api/cmd' then
        local f = parse_form(body)
        local text = (f.cmd or ''):match('^%s*(.-)%s*$')
        if text == '' or #text > 120 or text:find('[;\r\n%c]') or text:lower():match('^gui') then
            return json_reply(client, '400 Bad Request', {ok = false, error = 'command not allowed'})
        end
        windower.send_command('hunter ' .. text)
        return json_reply(client, '200 OK', {ok = true})
    end
    respond(client, '404 Not Found', 'text/plain', 'not found')
end

--------------------------------------------------------------------------
-- Read-only page when there is no LuaSocket
--------------------------------------------------------------------------
local function esc(s) return (tostring(s):gsub('[&<>"]', {['&'] = '&amp;', ['<'] = '&lt;', ['>'] = '&gt;', ['"'] = '&quot;'})) end

local function write_static()
    local st = ctx.get_status()
    local out = {'<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="refresh" content="2">',
        '<title>Hunter (read-only)</title><style>body{background:#14161a;color:#d8dde6;font:14px Segoe UI,sans-serif;margin:16px}',
        'h2{margin:14px 0 4px}pre{background:#0d0f12;padding:8px;border-radius:6px;white-space:pre-wrap}',
        'td{padding:2px 12px 2px 0;vertical-align:top}.k{color:#8aa}</style></head><body>',
        ('<h1>Hunter <small>%s</small></h1>'):format(st.running and 'RUNNING' or 'stopped'),
        ('<p>Jobs: %s &nbsp; Lock: %s &nbsp; (read-only view, refreshes every 2 s; this Windower has no LuaSocket)</p>'):format(esc(st.jobs or ''), esc(st.lock or 'none')),
        '<h2>Output</h2><pre>'}
    for i = #log, math.max(1, #log - 60), -1 do out[#out + 1] = esc(log[i].t .. '  ' .. log[i].text) end
    out[#out + 1] = '</pre><h2>Settings</h2>'
    for _, s in ipairs(sections()) do
        out[#out + 1] = '<h3>' .. esc(s.title) .. '</h3><table>'
        for _, it in ipairs(s.items) do
            out[#out + 1] = ('<tr><td class="k">%s</td><td>%s</td><td>%s</td></tr>'):format(esc(it.key), esc(tostring(it.value)), esc(it.help))
        end
        out[#out + 1] = '</table>'
    end
    out[#out + 1] = '</body></html>'
    local f = io.open(windower.addon_path .. 'gui_view.html', 'w')
    if f then f:write(table.concat(out, '\n')) f:close() end
end

--------------------------------------------------------------------------
-- Start / stop
--------------------------------------------------------------------------
local mode = nil   -- 'server', 'static' or nil

local function url() return ('http://127.0.0.1:%d/?t=%s'):format(port or settings.gui_port or 8765, token()) end

local function stop_gui()
    if server then pcall(server.close, server) end
    server, mode = nil, nil
end

local function start_gui(quiet)
    stop_gui()
    if token() == '' then make_token() end
    port = tonumber(settings.gui_port) or 8765
    if socket_ok and socket and socket.bind then
        local s, err = socket.bind('127.0.0.1', port)
        if not s then
            chat('GUI could not start on port ' .. port .. ' (' .. tostring(err) .. '). Try //hunter gui port <number>')
            return false
        end
        s:settimeout(0)
        server, mode = s, 'server'
        if not quiet then chat('GUI open: ' .. url()) end
        windower.add_to_chat(207, 'hunter GUI address: ' .. url())
    else
        mode = 'static'
        write_static()
        local path = windower.addon_path .. 'gui_view.html'
        chat('This Windower has no LuaSocket: read-only page written instead (gui_view.html)')
        windower.add_to_chat(207, 'hunter GUI (read-only) file: ' .. path)
    end
    return true
end

windower.register_event('prerender', function()
    if not mode then return end
    local now = os.clock()
    if mode == 'server' then
        if now - last_poll < 0.1 then return end
        last_poll = now
        for _ = 1, 4 do
            local c = server:accept()
            if not c then break end
            pcall(handle, c)
            pcall(c.close, c)
        end
    elseif now - static_at >= 2 then
        static_at = now
        pcall(write_static)
    end
end)

function M.start() return start_gui(true) end
function M.stop() stop_gui() end

-- //hunter gui [on|off|port <n>|newtoken]; args = all the words (args[1] = "gui")
function M.command(args)
    local a = args[2]
    if a == 'on' then
        settings.gui = true
        settings:save()
        start_gui(false)
    elseif a == 'off' then
        settings.gui = false
        settings:save()
        stop_gui()
        chat('GUI off')
    elseif a == 'port' then
        local n = tonumber(args[3])
        if not n or n < 1024 or n > 65535 or n ~= math.floor(n) then chat('Usage: gui port <1024-65535>') return end
        settings.gui_port = n
        settings:save()
        if mode then start_gui(false) else chat('GUI port: ' .. n) end
    elseif a == 'redirect' and (args[3] == 'on' or args[3] == 'off') then
        settings.gui_redirect = (args[3] == 'on')
        settings:save()
        chat('GUI redirect ' .. args[3] .. (args[3] == 'on' and ': http://127.0.0.1:' .. tostring(settings.gui_port or 8765) .. '/ opens the GUI without the secret' or ''))
    elseif a == 'newtoken' then
        make_token()
        if mode then start_gui(false) else chat('New secret token made. //hunter gui on shows the new address.') end
    elseif a ~= nil then
        chat('Usage: gui [on|off|port <n>|redirect on|off|newtoken]')
    else
        if mode == 'server' then
            chat('GUI on: ' .. url())
            windower.add_to_chat(207, 'hunter GUI address: ' .. url())
        elseif mode == 'static' then chat('GUI (read-only file) on: gui_view.html')
        else chat('GUI is off (//hunter gui on). Port ' .. tostring(settings.gui_port or 8765)) end
    end
end

return M
