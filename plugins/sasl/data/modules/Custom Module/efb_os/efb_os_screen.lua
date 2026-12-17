-- EFB OS: one tablet screen. tablet = 1 is the captain's, 2 the first officer's.
-- Coordinates are the tablet screen's, in panel pixels, origin bottom left.

size = { 1013, 707 }
defineProperty("tablet", 1)

local suffix = get(tablet) == 2 and "2" or ""
local efb_page = globalProperty("sim/custom/t154_efb" .. suffix .. "/page")
local efb_power = globalProperty("sim/custom/t154_efb" .. suffix .. "/power")
local efb_battery = globalProperty("sim/custom/t154_efb" .. suffix .. "/battery_q")
local zulu_sec = globalPropertyf("sim/time/zulu_time_sec")

local font = sasl.gl.loadFont("Verdana.ttf")

local W, H = size[1], size[2]
local BAR = 34 -- status bar height

-- where the "EFB OS" button sits on the stock pages (the stock taskbar)
local LAUNCH = { x = 330, y = 2, w = 150, h = 30 }

local C = {
    bg = { 0.07, 0.09, 0.12, 1 },
    bar = { 0.03, 0.04, 0.06, 1 },
    card = { 0.13, 0.16, 0.21, 1 },
    card2 = { 0.18, 0.22, 0.28, 1 },
    accent = { 0.20, 0.55, 0.95, 1 },
    ok = { 0.25, 0.75, 0.40, 1 },
    err = { 0.92, 0.33, 0.30, 1 },
    warn = { 0.95, 0.70, 0.20, 1 },
    text = { 0.93, 0.95, 0.97, 1 },
    sub = { 0.60, 0.66, 0.74, 1 },
    key = { 0.22, 0.26, 0.33, 1 },
}

local screen = "home"   -- home / simbrief / settings
local list_top = 1      -- first waypoint shown in the SimBrief list
local edit = nil        -- settings text being typed
local hits = {}         -- clickable areas, rebuilt every draw

---------------------------------------------------------------- drawing helpers

local function rect(x, y, w, h, c) sasl.gl.drawRectangle(x, y, w, h, c) end

local function rrect(x, y, w, h, r, c)
    rect(x + r, y, w - 2 * r, h, c)
    rect(x, y + r, r, h - 2 * r, c)
    rect(x + w - r, y + r, r, h - 2 * r, c)
    sasl.gl.drawCircle(x + r, y + r, r, true, c)
    sasl.gl.drawCircle(x + w - r, y + r, r, true, c)
    sasl.gl.drawCircle(x + r, y + h - r, r, true, c)
    sasl.gl.drawCircle(x + w - r, y + h - r, r, true, c)
end

local function text(x, y, s, sz, c, align, bold)
    sasl.gl.drawText(font, x, y, s, sz, bold or false, false, align or TEXT_ALIGN_LEFT, c or C.text)
end

local function text_w(s, sz, bold)
    return sasl.gl.measureText(font, s, sz, bold or false, false)
end

local function wrap(s, sz, max_w, max_lines)
    local lines, cur = {}, ""
    for word in s:gmatch("%S+") do
        local try = cur == "" and word or (cur .. " " .. word)
        if text_w(try, sz) > max_w and cur ~= "" then
            lines[#lines + 1] = cur
            cur = word
        else
            cur = try
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    if max_lines and #lines > max_lines then
        for i = #lines, max_lines + 1, -1 do lines[i] = nil end
        lines[max_lines] = lines[max_lines] .. " …"
    end
    return lines
end

local function hit(x, y, w, h, fn)
    hits[#hits + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

local function button(x, y, w, h, label, c, fn, sz)
    rrect(x, y, w, h, 8, c or C.accent)
    text(x + w / 2, y + h / 2 - (sz or 18) * 0.36, label, sz or 18, C.text, TEXT_ALIGN_CENTER, true)
    hit(x, y, w, h, fn)
end

local function arrow_button(x, y, w, h, up, fn)
    rrect(x, y, w, h, 6, C.card2)
    local cx, cy, s = x + w / 2, y + h / 2, 7
    if up then
        sasl.gl.drawTriangle(cx - s, cy - s / 2, cx + s, cy - s / 2, cx, cy + s / 2 + 2, C.text)
    else
        sasl.gl.drawTriangle(cx - s, cy + s / 2, cx, cy - s / 2 - 2, cx + s, cy + s / 2, C.text)
    end
    hit(x, y, w, h, fn)
end

local function hhmm(sec)
    sec = math.floor(sec or 0)
    return string.format("%02d:%02d", math.floor(sec / 3600) % 24, math.floor(sec / 60) % 60)
end

local function fl(ft)
    if not ft or ft <= 0 then return "—" end
    return string.format("FL%03d", math.floor(ft / 100 + 0.5))
end

---------------------------------------------------------------- common parts

local function status_bar()
    rect(0, H - BAR, W, BAR, C.bar)
    text(14, H - BAR + 9, "EFB OS", 17, C.text, TEXT_ALIGN_LEFT, true)
    text(W / 2, H - BAR + 9, hhmm(get(zulu_sec)) .. " UTC", 17, C.text, TEXT_ALIGN_CENTER)
    local q = get(efb_battery) or 0
    text(W - 14, H - BAR + 9, string.format("%d%%", math.floor(q + 0.5)), 17,
        q < 20 and C.err or C.text, TEXT_ALIGN_RIGHT)
end

local function app_bar(title, right_label, right_fn)
    local y = H - BAR - 52
    rect(0, y, W, 52, C.card)
    button(10, y + 8, 120, 36, "‹ Домой", C.card2, function() screen = "home" end, 17)
    text(W / 2, y + 16, title, 22, C.text, TEXT_ALIGN_CENTER, true)
    if right_label then button(W - 190, y + 8, 180, 36, right_label, C.accent, right_fn, 17) end
    return y
end

---------------------------------------------------------------- home

local function tile(x, y, label, sub, c, glyph, fn)
    local tw, th = 220, 170
    rrect(x, y, tw, th, 14, C.card)
    rrect(x + 20, y + th - 80, 60, 60, 12, c)
    text(x + 50, y + th - 62, glyph, 28, C.text, TEXT_ALIGN_CENTER, true)
    text(x + 20, y + 44, label, 22, C.text, TEXT_ALIGN_LEFT, true)
    text(x + 20, y + 18, sub, 15, C.sub)
    hit(x, y, tw, th, fn)
end

local function draw_home()
    local r = efbos.route
    local top = H - BAR - 20
    if r then
        rrect(24, top - 70, W - 48, 70, 12, C.card)
        text(44, top - 32, string.format("%s   %s — %s", r.callsign ~= "" and r.callsign or r.flight,
            r.origin.icao, r.destination.icao), 24, C.text, TEXT_ALIGN_LEFT, true)
        text(44, top - 58, string.format("%s   %d nm   в пути %s   запасной %s", fl(r.cruise_ft),
            math.floor(r.distance_nm), hhmm(r.ete_sec), r.alternate ~= "" and r.alternate or "—"), 16, C.sub)
    else
        text(W / 2, top - 40, "Добро пожаловать", 28, C.text, TEXT_ALIGN_CENTER, true)
        text(W / 2, top - 66, "Загрузите план полёта из SimBrief", 17, C.sub, TEXT_ALIGN_CENTER)
    end

    local gx = (W - (4 * 220 + 3 * 20)) / 2
    local gy = 150
    tile(gx, gy, "SimBrief", "план полёта", C.accent, "SB", function() screen = "simbrief" end)
    tile(gx + 240, gy, "AviTab", "карты и схемы", C.ok, "AT", function() set(efb_page, 0) end)
    tile(gx + 480, gy, "Штатный EFB", "загрузка, расчёты", C.warn, "EF", function() set(efb_page, 1) end)
    tile(gx + 720, gy, "Настройки", "SimBrief ID", C.card2, "≡", function()
        edit = efbos.settings.simbrief_user or ""
        screen = "settings"
    end)

    text(W / 2, 60, "Кнопка «EFB OS» внизу штатных страниц возвращает сюда", 15, C.sub, TEXT_ALIGN_CENTER)
end

---------------------------------------------------------------- SimBrief

local KIND_LABEL = { apt = "APT", vor = "VOR", ndb = "NDB", wpt = "WPT", latlon = "L/L" }

local function draw_simbrief()
    local y0 = app_bar("SimBrief", "Получить OFP", efbos_fetch_simbrief)
    local r = efbos.route
    local f = efbos.fetch

    -- fetch status line at the bottom
    local sc = f.state == "error" and C.err or (f.state == "loading" and C.warn or C.sub)
    if f.msg ~= "" then text(16, 12, f.msg, 15, sc) end

    if not r then
        local user = efbos.settings.simbrief_user or ""
        local msg = user == "" and "Сначала укажите SimBrief Pilot ID в настройках"
            or ("Нажмите «Получить OFP», чтобы скачать последний план для " .. user)
        text(W / 2, H / 2, msg, 20, C.sub, TEXT_ALIGN_CENTER)
        if user == "" then
            button(W / 2 - 110, H / 2 - 70, 220, 44, "Открыть настройки", C.card2, function()
                edit = ""
                screen = "settings"
            end)
        end
        return
    end

    -- left: summary, route, waypoints
    local lx, lw = 16, 600
    local y = y0 - 12
    rrect(lx, y - 96, lw, 96, 10, C.card)
    text(lx + 16, y - 32, string.format("%s   %s — %s", r.callsign ~= "" and r.callsign or r.flight,
        r.origin.icao, r.destination.icao), 22, C.text, TEXT_ALIGN_LEFT, true)
    text(lx + lw - 16, y - 32, "AIRAC " .. r.airac, 15, C.sub, TEXT_ALIGN_RIGHT)
    text(lx + 16, y - 58, string.format("%s   %d nm   в пути %s   запасной %s", fl(r.cruise_ft),
        math.floor(r.distance_nm), hhmm(r.ete_sec), r.alternate ~= "" and r.alternate or "—"), 16, C.sub)
    local u = r.units == "lbs" and "lb" or "кг"
    text(lx + 16, y - 82, string.format("Топливо %d %s   Пасс. %d   ZFW %d   TOW %d", r.fuel.ramp, u,
        r.weights.pax, r.weights.zfw, r.weights.tow), 16, C.sub)
    y = y - 108

    local lines = wrap(r.route_text, 15, lw - 32, 3)
    local rh = 22 + #lines * 20
    rrect(lx, y - rh, lw, rh, 10, C.card)
    for i, l in ipairs(lines) do text(lx + 16, y - 10 - i * 20, l, 15, C.text) end
    y = y - rh - 12

    -- waypoint list
    local row = 26
    local rows = math.floor((y - 44) / row) - 1
    local fixes = r.fixes
    list_top = math.max(1, math.min(list_top, #fixes - rows + 1))
    rrect(lx, 40, lw, y - 40, 10, C.card)
    text(lx + 16, y - 24, "Точка", 15, C.sub)
    text(lx + 170, y - 24, "Тип", 15, C.sub)
    text(lx + 240, y - 24, "Трасса", 15, C.sub)
    text(lx + 330, y - 24, "Эшелон", 15, C.sub)
    for i = 0, rows - 1 do
        local p = fixes[list_top + i]
        if not p then break end
        local ry = y - 24 - (i + 1) * row
        local c = p.sidstar and C.sub or C.text
        text(lx + 16, ry, p.ident, 16, c, TEXT_ALIGN_LEFT, true)
        text(lx + 170, ry, KIND_LABEL[p.kind] or "", 15, C.sub)
        text(lx + 240, ry, p.airway ~= "" and p.airway or "DCT", 15, c)
        text(lx + 330, ry, p.kind == "apt" and "—" or fl(p.alt_ft), 15, c)
    end
    text(lx + lw - 90, y - 24, string.format("%d–%d из %d", list_top,
        math.min(#fixes, list_top + rows - 1), #fixes), 14, C.sub, TEXT_ALIGN_RIGHT)
    arrow_button(lx + lw - 80, y - 34, 34, 28, true, function() list_top = list_top - rows end)
    arrow_button(lx + lw - 42, y - 34, 34, 28, false, function() list_top = list_top + rows end)

    -- right: loading into the aircraft
    local rx, rw = 632, W - 632 - 16
    y = y0 - 12
    text(rx, y - 24, "Загрузить маршрут", 19, C.text, TEXT_ALIGN_LEFT, true)
    y = y - 40
    button(rx, y - 56, rw, 56, "Во все системы", C.ok, function() efbos_load_route("all") end, 20)
    y = y - 70
    local single = {
        { "gns", "GNS 430 / FMS X-Plane" },
        { "kln", "KLN 90B" },
        { "nvu", "НВУ / ПА-3" },
        { "file", "Сохранить .fms" },
    }
    for _, s in ipairs(single) do
        button(rx, y - 40, rw, 40, s[2], C.card2, function() efbos_load_route(s[1]) end, 16)
        y = y - 48
    end
    y = y - 8
    for _, res in ipairs(efbos.results) do
        text(rx, y - 16, (res.ok and "● " or "× ") .. res.name, 15, res.ok and C.ok or C.err, TEXT_ALIGN_LEFT, true)
        for _, l in ipairs(wrap(res.msg or "", 14, rw - 16, 2)) do
            y = y - 18
            text(rx + 16, y - 16, l, 14, C.sub)
        end
        y = y - 26
    end
end

---------------------------------------------------------------- settings

local KEYS = { "1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm_-." }

local function draw_settings()
    local y0 = app_bar("Настройки", "Сохранить", function()
        efbos.settings.simbrief_user = edit or ""
        efbos_save_settings()
        screen = "home"
    end)
    local y = y0 - 30
    text(40, y - 10, "SimBrief Pilot ID или логин", 18, C.text, TEXT_ALIGN_LEFT, true)
    text(40, y - 34, "Pilot ID — число на simbrief.com в Account Settings. План берётся последний созданный.",
        14, C.sub)
    rrect(40, y - 96, W - 80, 48, 8, C.card)
    local shown = (edit or "") .. ((math.floor(os.clock() * 2) % 2 == 0) and "|" or " ")
    text(56, y - 80, shown, 22, C.text)

    local kw, kh, gap = 78, 54, 8
    local ky = y - 130
    for r, row in ipairs(KEYS) do
        local n = #row
        local x = (W - (n * kw + (n - 1) * gap)) / 2
        for i = 1, n do
            local ch = row:sub(i, i)
            button(x, ky - kh, kw, kh, ch, C.key, function()
                if #(edit or "") < 32 then edit = (edit or "") .. ch end
            end, 22)
            x = x + kw + gap
        end
        ky = ky - kh - gap
    end
    local bx = (W - (3 * 200 + 2 * gap)) / 2
    button(bx, ky - kh, 200, kh, "Стереть", C.card2, function()
        if edit and #edit > 0 then edit = edit:sub(1, -2) end
    end, 18)
    button(bx + 200 + gap, ky - kh, 200, kh, "Очистить", C.card2, function() edit = "" end, 18)
    button(bx + 2 * (200 + gap), ky - kh, 200, kh, "Отмена", C.card2, function() screen = "home" end, 18)
end

---------------------------------------------------------------- debug grid

local function draw_grid()
    for x = 0, W, 50 do
        rect(x, 0, 1, H, x % 100 == 0 and { 1, 0, 0, 0.8 } or { 1, 0, 0, 0.3 })
        if x % 100 == 0 then text(x + 2, H / 2, tostring(x), 14, { 1, 0.2, 0.2, 1 }) end
    end
    for y = 0, H, 50 do
        rect(0, y, W, 1, y % 100 == 0 and { 0, 1, 0, 0.8 } or { 0, 1, 0, 0.3 })
        if y % 100 == 0 then text(W / 2, y + 2, tostring(y), 14, { 0.2, 1, 0.2, 1 }) end
    end
end

---------------------------------------------------------------- component

local function draw_launcher()
    rrect(LAUNCH.x, LAUNCH.y, LAUNCH.w, LAUNCH.h, 8, C.accent)
    text(LAUNCH.x + LAUNCH.w / 2, LAUNCH.y + 8, "EFB OS", 15, C.text, TEXT_ALIGN_CENTER, true)
    hit(LAUNCH.x, LAUNCH.y, LAUNCH.w, LAUNCH.h, function()
        screen = "home"
        set(efb_page, EFBOS_PAGE)
    end)
end

function draw()
    hits = {}
    if (get(efb_power) or 0) < 1 then return end
    local page = get(efb_page) or -1
    if page == EFBOS_PAGE then
        rect(0, 0, W, H, C.bg)
        if screen == "simbrief" then
            draw_simbrief()
        elseif screen == "settings" then
            draw_settings()
        else
            draw_home()
        end
        status_bar()
    elseif page >= 0 and page < 59 then
        draw_launcher()
    end
    if get(efbos_debug) == 1 then draw_grid() end
end

local function nothing() end

-- Asked by efb_os.lua when the left button goes down on this tablet (screen
-- coordinates). Returns what to run, or nil to leave the click to X-Plane.
-- hits are the areas the last draw() laid out.
efbos_click[get(tablet)] = function(x, y)
    if (get(efb_power) or 0) < 1 then return nil end
    for i = #hits, 1, -1 do
        local h = hits[i]
        if x >= h.x and x <= h.x + h.w and y >= h.y and y <= h.y + h.h then
            return h.fn
        end
    end
    -- on our page the whole screen is ours
    if get(efb_page) == EFBOS_PAGE then return nothing end
    return nil
end
