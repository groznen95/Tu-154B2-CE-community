-- EFB OS: puts a route into the aircraft's navigation systems.
-- Each loader returns ok (boolean) and a short status line for the tablet.

local XP_PATH = sasl.getXPlanePath()
local FMS_DIR = XP_PATH .. "/Output/FMS plans"
local KLN_DIR = FMS_DIR .. "/KLN 90B"
local PA3_PLAN = sasl.getAircraftPath() .. "/pa3/gen_plans/simbrief.json"

local nvu_mode = globalPropertyi("tu154b2/custom/nvu/nvu_mode") -- 0 off, 1 ready, 2 counting, 3 correction
local nvu_active = globalPropertyi("tu154b2/custom/nvu/nvu_active")
local nvu_cur_S1 = globalPropertyf("tu154b2/custom/nvu/current_S1")
local nvu_cur_Z1 = globalPropertyf("tu154b2/custom/nvu/current_Z1")
local nvu_nxt_S1 = globalPropertyf("tu154b2/custom/nvu/next_S1")
local nvu_nxt_Z1 = globalPropertyf("tu154b2/custom/nvu/next_Z1")
local nvu_cur_S2 = globalPropertyf("tu154b2/custom/nvu/current_S2")
local nvu_cur_Z2 = globalPropertyf("tu154b2/custom/nvu/current_Z2")
local nvu_nxt_S2 = globalPropertyf("tu154b2/custom/nvu/next_S2")
local nvu_nxt_Z2 = globalPropertyf("tu154b2/custom/nvu/next_Z2")
local nvu_zpu1 = globalPropertyf("tu154b2/custom/nvu/zpu1")
local nvu_zpu2 = globalPropertyf("tu154b2/custom/nvu/zpu2")

local function write_file(path, text)
    local f, err = io.open(path, "w")
    if not f then return false, err end
    f:write(text)
    f:close()
    return true
end

local function dir_exists(path)
    local f = io.open(path .. "/.efb_os_probe", "w")
    if f then
        f:close()
        os.remove(path .. "/.efb_os_probe")
        return true
    end
    return false
end

local IS_WINDOWS = package.config:sub(1, 1) == "\\"

local function mkdir(path)
    if IS_WINDOWS then path = path:gsub("/", "\\") end
    os.execute('mkdir "' .. path .. '"') -- same approach as the KLN 90B plugin
end

-- Output/FMS plans does not exist until something saves a flight plan
local function ensure_dir(path)
    if dir_exists(path) then return true end
    if path ~= FMS_DIR and not dir_exists(FMS_DIR) then mkdir(FMS_DIR) end
    mkdir(path)
    return dir_exists(path)
end

-- XPLMLoadFMSFlightPlan (XPLM 4.1) through FFI, as gns430_route.lua does.
local xplm = nil
do
    local ok, result = pcall(function()
        local ffi = require("ffi")
        -- gns430_route.lua may have declared these already; a repeated cdef throws
        pcall(ffi.cdef, "void XPLMLoadFMSFlightPlan(int, const char *, unsigned int);")
        pcall(ffi.cdef, "int XPLMCountFMSFlightPlanEntries(int);")
        local library = "XPLM_64"
        if ffi.os ~= "Windows" then
            local file = ffi.os == "OSX" and "XPLM.framework/XPLM" or "XPLM_64.so"
            library = XP_PATH .. "/Resources/plugins/" .. file
        end
        local sdk = ffi.load(library)
        return { load = sdk.XPLMLoadFMSFlightPlan, count = sdk.XPLMCountFMSFlightPlanEntries }
    end)
    if ok then
        xplm = result
    else
        sasl.logWarning("EFB OS: XPLMLoadFMSFlightPlan unavailable, using the legacy FMS calls: " .. tostring(result))
    end
end

local PILOT_PRIMARY, COPILOT_PRIMARY = 0, 1

-- X-Plane's FMS: the GNS 430 and the X-Plane GPS read it.
function efbos_load_xp_fms(route)
    local text, count = efbos_build_fms(route, 100)
    if xplm then
        for _, device in ipairs({ PILOT_PRIMARY, COPILOT_PRIMARY }) do
            xplm.load(device, text, #text)
        end
        local loaded = xplm.count(PILOT_PRIMARY)
        if loaded < 2 then
            return false, "X-Plane не принял план (" .. loaded .. " точек)"
        end
        return true, string.format("%d точек", loaded)
    end
    -- older X-Plane: entry by entry, as lat/lon points
    local pts = efbos_simplify(route.fixes, 100, 0)
    while sasl.countFMSEntries() > 0 do sasl.clearFMSEntry(sasl.countFMSEntries() - 1) end
    for i, p in ipairs(pts) do
        sasl.setFMSEntryLatLon(i - 1, p.lat, p.lon, p.alt_ft or 0)
    end
    sasl.setDisplayedFMSEntry(0)
    sasl.setDestinationFMSEntry(math.min(1, #pts - 1))
    return true, string.format("%d точек", #pts)
end

-- KLN 90B keeps its flight plans as Output/FMS plans/KLN 90B/<n>.fms;
-- plan 0 is the active one. It rereads them on custom/KLN90/reload_fpl.
function efbos_load_kln(route)
    if not ensure_dir(KLN_DIR) then
        return false, "нет папки " .. KLN_DIR
    end
    local text, count = efbos_build_fms(route, 30)
    local ok, err = write_file(KLN_DIR .. "/0.fms", text)
    if not ok then return false, tostring(err) end
    local cmd = sasl.findCommand("custom/KLN90/reload_fpl")
    if cmd then sasl.commandOnce(cmd) end
    return true, string.format("FPL 0, %d точек", count)
end

-- A copy for the GNS 430 FPL menu, the KLN 90B import page and other tools.
function efbos_save_fms_file(route)
    if not ensure_dir(FMS_DIR) then
        return false, "нет папки " .. FMS_DIR
    end
    local text = efbos_build_fms(route, 100)
    local name = route.origin.icao .. route.destination.icao .. ".fms"
    local ok, err = write_file(FMS_DIR .. "/" .. name, text)
    if not ok then return false, tostring(err) end
    return true, name
end

-- NVU: the PA-3 route map gets all stages; the NVU counters get the first
-- two stages (S counts up from -length to 0, Z = 0), as the crew would dial
-- them before departure. The counters are left alone while the NVU counts.
function efbos_load_nvu(route, json)
    local plan = efbos_build_nvu_plan(route, 10)
    if #plan.Legs == 0 then return false, "нет этапов" end
    local ok, err = write_file(PA3_PLAN, json.encode(plan))
    if not ok then return false, tostring(err) end
    local cmd = sasl.findCommand("tu154b2/custom/nvu/pa3/load_simbrief")
    if cmd then sasl.commandOnce(cmd) end

    local status = string.format("%d этапов на ПА-3", #plan.Legs)
    if get(nvu_mode) >= 2 then
        return true, status .. ", счётчики НВУ не тронуты (идёт счисление)"
    end
    local leg1, leg2, leg3 = plan.Legs[1], plan.Legs[2], plan.Legs[3]
    set(nvu_active, 1)
    set(nvu_cur_S1, -leg1.S)
    set(nvu_cur_Z1, 0)
    set(nvu_zpu1, leg1.DTK)
    if leg2 then
        set(nvu_nxt_S2, -leg2.S)
        set(nvu_nxt_Z2, 0)
        set(nvu_cur_S2, -leg2.S)
        set(nvu_cur_Z2, 0)
        set(nvu_zpu2, leg2.DTK)
    end
    if leg3 then
        set(nvu_nxt_S1, -leg3.S)
        set(nvu_nxt_Z1, 0)
    end
    return true, status .. ", этапы 1–2 набраны на НВУ"
end
