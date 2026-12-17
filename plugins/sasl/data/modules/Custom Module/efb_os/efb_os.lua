-- EFB OS: our own system for the cockpit EFB tablets.
--
-- The stock EFB is a set of panel instruments in tu154.acf that switch on
-- sim/custom/t154_efb/page (t154_efb2 for the first officer's tablet). Page 70
-- is unused by the stock EFB and above its tab bar range (< 59), so on page 70
-- the screen is ours: we draw it here in SASL and take its clicks.
--
-- Apps: SimBrief (fetch the OFP, load the route into GNS 430 / X-Plane FMS,
-- KLN 90B and NVU / PA-3), shortcuts to AviTab and the stock EFB pages, and
-- settings. The OFP weights and fuel are kept in efbos.route for a future
-- loading app.

size = { 4096, 4096 }

addSearchPath(moduleDirectory .. "/Custom Module/efb_os")

efbos_json = require("json")
include("efb_os_route.lua")
include("efb_os_loaders.lua")

EFBOS_PAGE = 70
-- 1 draws a coordinate grid over the tablet screens, for layout work
efbos_debug = createGlobalPropertyi("tu154b2/custom/efb_os/debug", 0)

local SETTINGS_FILE = sasl.getAircraftPath() .. "/efb_os_settings.json"
local ismaster = globalPropertyf("tu154b2/crew/ismaster") -- 0 no SmartCopilot, 1 slave, 2 master

efbos = {
    settings = { simbrief_user = "" },
    route = nil,
    fetch = { state = "idle", msg = "", at = 0 }, -- idle / loading / ok / error
    results = {},                                 -- last load: { {name, ok, msg}, ... }
}

local function load_settings()
    local f = io.open(SETTINGS_FILE, "r")
    if not f then return end
    local ok, data = pcall(efbos_json.decode, f:read("*all"))
    f:close()
    if ok and type(data) == "table" then
        for k, v in pairs(data) do efbos.settings[k] = v end
    end
end

function efbos_save_settings()
    local f = io.open(SETTINGS_FILE, "w")
    if not f then
        sasl.logWarning("EFB OS: cannot write " .. SETTINGS_FILE)
        return
    end
    f:write(efbos_json.encode(efbos.settings))
    f:close()
end

local function urlencode(s)
    return (s:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

function efbos_fetch_simbrief()
    local user = efbos.settings.simbrief_user or ""
    if user == "" then
        efbos.fetch = { state = "error", msg = "Укажите SimBrief Pilot ID или логин в настройках", at = os.time() }
        return
    end
    if efbos.fetch.state == "loading" then return end
    -- a numeric value is the Pilot ID, anything else the username
    local key = user:match("^%d+$") and "userid" or "username"
    local url = "https://www.simbrief.com/api/xml.fetcher.php?json=1&" .. key .. "=" .. urlencode(user)
    efbos.fetch = { state = "loading", msg = "Загрузка OFP…", at = os.time() }
    sasl.net.downloadFileContentsAsync(url, function(_, contents, isOk, err)
        if not isOk or not contents or contents == "" then
            -- SimBrief answers 400 with a JSON reason when the user has no OFP
            local route, perr = nil, nil
            if contents and contents ~= "" then route, perr = efbos_parse_simbrief(contents, efbos_json) end
            efbos.fetch = { state = "error", msg = perr or ("Нет связи с SimBrief: " .. tostring(err)), at = os.time() }
            return
        end
        local route, perr = efbos_parse_simbrief(contents, efbos_json)
        if not route then
            efbos.fetch = { state = "error", msg = perr, at = os.time() }
            return
        end
        efbos.route = route
        efbos.results = {}
        efbos.fetch = {
            state = "ok",
            msg = string.format("OFP %s → %s, %d точек", route.origin.icao, route.destination.icao, #route.fixes),
            at = os.time(),
        }
        sasl.logInfo("EFB OS: SimBrief OFP " .. route.origin.icao .. "-" .. route.destination.icao ..
            ", " .. #route.fixes .. " fixes")
    end)
end

local TARGETS = {
    gns = { name = "GNS 430 / FMS X-Plane", fn = function(r) return efbos_load_xp_fms(r) end },
    kln = { name = "KLN 90B", fn = function(r) return efbos_load_kln(r) end },
    nvu = { name = "НВУ / ПА-3", fn = function(r) return efbos_load_nvu(r, efbos_json) end },
    file = { name = "Файл .fms", fn = function(r) return efbos_save_fms_file(r) end },
}

-- which: "all" or one of the TARGETS keys
function efbos_load_route(which)
    local route = efbos.route
    if not route then return end
    if get(ismaster) == 1 then
        efbos.results = { { name = "SmartCopilot", ok = false, msg = "план загружает ведущий пилот" } }
        return
    end
    local order = which == "all" and { "gns", "kln", "nvu", "file" } or { which }
    efbos.results = {}
    for _, key in ipairs(order) do
        local t = TARGETS[key]
        local ok, res_ok, msg = pcall(t.fn, route)
        if not ok then
            sasl.logWarning("EFB OS: loading into " .. t.name .. " failed: " .. tostring(res_ok))
            res_ok, msg = false, "ошибка, см. SASLLog"
        end
        efbos.results[#efbos.results + 1] = { name = t.name, ok = res_ok, msg = msg }
    end
end

-- For testing without a SimBrief account: reads an OFP saved as
-- efb_os_test_ofp.json in the aircraft folder, as if it came from SimBrief.
local test_cmd = sasl.createCommand("tu154b2/custom/efb_os/load_test_ofp",
    "EFB OS: load efb_os_test_ofp.json as the SimBrief OFP (for testing)")
sasl.registerCommandHandler(test_cmd, 0, function(phase)
    if phase ~= SASL_COMMAND_END then return 0 end
    local f = io.open(sasl.getAircraftPath() .. "/efb_os_test_ofp.json", "r")
    if not f then
        efbos.fetch = { state = "error", msg = "Нет файла efb_os_test_ofp.json", at = os.time() }
        return 0
    end
    local route, err = efbos_parse_simbrief(f:read("*all"), efbos_json)
    f:close()
    if route then
        efbos.route, efbos.results = route, {}
        efbos.fetch = { state = "ok", msg = "Тестовый OFP: " .. #route.fixes .. " точек", at = os.time() }
    else
        efbos.fetch = { state = "error", msg = err, at = os.time() }
    end
    return 0
end)

load_settings()

-- Tablet screens on the panel texture, in panel pixels (where AviTab draws too).
local SCREENS = {
    { 2057, 0, 1013, 707 },
    { 3087, 0, 1013, 707 },
}

-- Each screen registers here: efbos_click[tablet] = function(x, y) -> handler or nil
efbos_click = {}

include("efb_os_touch.lua")
efbos_touch_start(SCREENS, function(tablet, x, y)
    local wants = efbos_click[tablet]
    if get(efbos_debug) == 1 then
        sasl.logInfo(string.format("EFB OS: tablet %d click at %.0f, %.0f", tablet, x, y))
    end
    return wants and wants(x, y)
end)

function onModuleDone()
    efbos_touch_stop()
end

function onModuleShutdown()
    efbos_touch_stop()
end

components = {}
for tablet, r in ipairs(SCREENS) do
    components[tablet] = efb_os_screen { position = { r[1], r[2], r[3], r[4] }, tablet = tablet }
end
