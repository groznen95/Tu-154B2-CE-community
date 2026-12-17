-- EFB OS: route model, SimBrief OFP parsing and route maths.
-- Pure Lua (no SASL calls), so it can be tested outside the sim.
--
-- A route is:
--   { origin = {icao, name, lat, lon, rwy}, destination = {...}, alternate = "ICAO",
--     fixes = { {ident, kind, lat, lon, alt_ft, airway, sidstar}, ... },  -- origin first, destination last
--     callsign, flight, route_text, cruise_ft, distance_nm, ete_sec, airac, units,
--     fuel = {ramp, takeoff, landing, burn}, weights = {pax, payload, cargo, zfw, tow, lw} }
-- kind is one of "apt", "vor", "ndb", "wpt", "latlon".

local EARTH_KM = 6371.0

local function rad(d) return d * math.pi / 180 end
local function deg(r) return r * 180 / math.pi end

function efbos_distance_km(lat1, lon1, lat2, lon2)
    local p1, p2 = rad(lat1), rad(lat2)
    local dp, dl = p2 - p1, rad(lon2 - lon1)
    local a = math.sin(dp / 2) ^ 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ^ 2
    return 2 * EARTH_KM * math.atan2(math.sqrt(a), math.sqrt(1 - a))
end

-- initial true course of the great circle from point 1 to point 2, 0..360
function efbos_course_true(lat1, lon1, lat2, lon2)
    local p1, p2, dl = rad(lat1), rad(lat2), rad(lon2 - lon1)
    local y = math.sin(dl) * math.cos(p2)
    local x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl)
    return (deg(math.atan2(y, x)) + 360) % 360
end

-- distance of point p from the great circle through a and b, km
local function cross_track_km(p, a, b)
    local d13 = efbos_distance_km(a.lat, a.lon, p.lat, p.lon) / EARTH_KM
    local t13 = rad(efbos_course_true(a.lat, a.lon, p.lat, p.lon))
    local t12 = rad(efbos_course_true(a.lat, a.lon, b.lat, b.lon))
    return math.abs(math.asin(math.sin(d13) * math.sin(t13 - t12)) * EARTH_KM)
end

-- Drop interior points, least significant first (the one closest to the line
-- between its neighbours), until at most max_points remain and every
-- remaining interior point deviates more than tol_km. First and last stay.
function efbos_simplify(points, max_points, tol_km)
    local pts = {}
    for i, p in ipairs(points) do pts[i] = p end
    tol_km = tol_km or 0
    while #pts > 2 do
        local best, best_err = nil, math.huge
        for i = 2, #pts - 1 do
            local err = cross_track_km(pts[i], pts[i - 1], pts[i + 1])
            if err < best_err then best, best_err = i, err end
        end
        if #pts > max_points or best_err < tol_km then
            table.remove(pts, best)
        else
            break
        end
    end
    return pts
end

local function round(x, n)
    local m = 10 ^ (n or 0)
    return math.floor(x * m + 0.5) / m
end

local function num(v)
    return tonumber(v) or 0
end

local function as_list(v)
    if type(v) ~= "table" then return {} end
    if v[1] ~= nil then return v end
    return { v } -- a single element comes as an object, not an array
end

local KIND = { apt = "apt", vor = "vor", ndb = "ndb", wpt = "wpt", ltlg = "latlon" }

local function airport(a)
    if type(a) ~= "table" then return nil end
    return {
        icao = a.icao_code or "????",
        name = a.name or "",
        lat = num(a.pos_lat),
        lon = num(a.pos_long),
        rwy = a.plan_rwy or "",
        elev = num(a.elevation),
    }
end

-- Parses the JSON text of a SimBrief OFP (xml.fetcher.php?...&json=1).
-- Returns route or nil, error message.
function efbos_parse_simbrief(text, json)
    local ok, data = pcall(json.decode, text)
    if not ok or type(data) ~= "table" then
        return nil, "Не удалось разобрать ответ SimBrief"
    end
    local fetch = data.fetch
    if type(fetch) == "table" and fetch.status and fetch.status ~= "Success" then
        return nil, "SimBrief: " .. tostring(fetch.status)
    end

    local origin, destination = airport(data.origin), airport(data.destination)
    if not origin or not destination then
        return nil, "В OFP нет аэропортов вылета и назначения"
    end

    local general = data.general or {}
    local params = data.params or {}
    local fuel = data.fuel or {}
    local weights = data.weights or {}
    local times = data.times or {}
    local atc = data.atc or {}
    local navlog = data.navlog or {}

    local route = {
        origin = origin,
        destination = destination,
        alternate = type(data.alternate) == "table" and data.alternate.icao_code or "",
        callsign = atc.callsign or "",
        flight = (general.icao_airline or "") .. (general.flight_number or ""),
        route_text = general.route or "",
        cruise_ft = num(general.initial_altitude),
        distance_nm = num(general.route_distance),
        ete_sec = num(times.est_time_enroute),
        airac = params.airac or "",
        units = params.units or "kgs",
        generated = num(params.time_generated),
        aircraft = type(data.aircraft) == "table" and (data.aircraft.icaocode or "") or "",
        fuel = {
            ramp = num(fuel.plan_ramp), takeoff = num(fuel.plan_takeoff),
            landing = num(fuel.plan_landing), burn = num(fuel.est_burn),
        },
        weights = {
            pax = num(weights.pax_count), payload = num(weights.payload), cargo = num(weights.cargo),
            zfw = num(weights.est_zfw), tow = num(weights.est_tow), lw = num(weights.est_ldw),
        },
        fixes = {},
    }

    local fixes = route.fixes
    fixes[1] = { ident = origin.icao, kind = "apt", lat = origin.lat, lon = origin.lon, alt_ft = 0, airway = "", sidstar = false }
    for _, f in ipairs(as_list(navlog.fix)) do
        local ident = f.ident or ""
        -- TOC/TOD are SimBrief's own markers, not navigation points
        if ident ~= "" and ident ~= "TOC" and ident ~= "TOD" and f.pos_lat and f.pos_long then
            fixes[#fixes + 1] = {
                ident = ident,
                kind = KIND[f.type] or "wpt",
                lat = num(f.pos_lat),
                lon = num(f.pos_long),
                alt_ft = num(f.altitude_feet),
                airway = f.via_airway or "",
                sidstar = f.is_sid_star == "1" or f.is_sid_star == 1,
            }
        end
    end
    local last = fixes[#fixes]
    if last.ident ~= destination.icao or last.kind ~= "apt" then
        fixes[#fixes + 1] = { ident = destination.icao, kind = "apt", lat = destination.lat, lon = destination.lon, alt_ft = 0, airway = "", sidstar = false }
    else
        last.alt_ft = 0
    end
    if #fixes < 2 then
        return nil, "В OFP нет маршрута"
    end
    return route
end

local FMS_TYPE = { apt = 1, ndb = 2, vor = 3, wpt = 11, latlon = 28 }

-- X-Plane 11+ .fms (version 1100) text. max_points thins the route
-- (KLN 90B holds 30 points per flight plan).
function efbos_build_fms(route, max_points)
    local pts = route.fixes
    if max_points and #pts > max_points then
        pts = efbos_simplify(pts, max_points, 0)
    end
    local lines = {
        "I",
        "1100 Version",
        "CYCLE " .. (route.airac ~= "" and route.airac or "0000"),
        "ADEP " .. route.origin.icao,
        "ADES " .. route.destination.icao,
        "NUMENR " .. #pts,
    }
    for i, p in ipairs(pts) do
        local via = "DRCT"
        if i == 1 then via = "ADEP" elseif i == #pts then via = "ADES" end
        local ident = p.ident
        if p.kind == "latlon" then
            ident = string.format("%+07.3f_%+08.3f", p.lat, p.lon)
        end
        lines[#lines + 1] = string.format("%d %s %s %.6f %.6f %.6f",
            FMS_TYPE[p.kind] or 11, ident, via, p.alt_ft or 0, p.lat, p.lon)
    end
    return table.concat(lines, "\n") .. "\n", #pts
end

-- NVU / PA-3 stages: the enroute part (no SID/STAR) simplified to at most
-- max_legs orthodromic stages. Same shape as pa3/gen_plans/*.json.
function efbos_build_nvu_plan(route, max_legs)
    local pts = {}
    for i, p in ipairs(route.fixes) do
        if i == 1 or i == #route.fixes or not p.sidstar then pts[#pts + 1] = p end
    end
    pts = efbos_simplify(pts, (max_legs or 10) + 1, 10)
    local legs = {}
    for i = 1, #pts - 1 do
        local a, b = pts[i], pts[i + 1]
        legs[i] = {
            NAME = a.ident .. "-" .. b.ident,
            S = round(efbos_distance_km(a.lat, a.lon, b.lat, b.lon), 1),
            Z = 0,
            DTK = round(efbos_course_true(a.lat, a.lon, b.lat, b.lon), 1),
        }
    end
    return {
        Name = route.origin.icao .. "-" .. route.destination.icao,
        ShortDesc = "SimBrief " .. (route.flight ~= "" and route.flight or route.callsign),
        LongDesc = "",
        Legs = legs,
    }
end
