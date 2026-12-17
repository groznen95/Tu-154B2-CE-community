-- EFB OS: clicks on the tablet screens.
--
-- SASL's 3D panel click events never reach our components here: the tablet
-- screen in the cockpit OBJ only feeds X-Plane's own panel instruments. So we
-- do what AviTab does in its "capture" mode: an invisible full-screen XPLM
-- window in the lowest layer sees every click first; when the cursor is on a
-- tablet screen (sim/graphics/view/click_3d_*_pixels) and our page wants the
-- click, we take it, otherwise we return 0 and X-Plane handles it as usual.
--
-- efbos_touch_start(screens, wants)  screens: { {x, y, w, h}, ... } in panel pixels
--   wants(tablet, x, y) -> handler or nil; handler() runs on mouse down
-- efbos_touch_stop()  must run before the Lua state goes away (onModuleDone)

local ffi = require("ffi")

pcall(ffi.cdef, [[
typedef void * XPLMWindowID;
typedef void (*XPLMDrawWindow_f)(XPLMWindowID, void *);
typedef void (*XPLMHandleKey_f)(XPLMWindowID, char, int, char, void *, int);
typedef int (*XPLMHandleMouseClick_f)(XPLMWindowID, int, int, int, void *);
typedef int (*XPLMHandleCursor_f)(XPLMWindowID, int, int, void *);
typedef int (*XPLMHandleMouseWheel_f)(XPLMWindowID, int, int, int, int, void *);
typedef struct {
    int structSize;
    int left, top, right, bottom;
    int visible;
    XPLMDrawWindow_f drawWindowFunc;
    XPLMHandleMouseClick_f handleMouseClickFunc;
    XPLMHandleKey_f handleKeyFunc;
    XPLMHandleCursor_f handleCursorFunc;
    XPLMHandleMouseWheel_f handleMouseWheelFunc;
    void * refcon;
    int decorateAsFloatingWindow;
    int layer;
    XPLMHandleMouseClick_f handleRightClickFunc;
} XPLMCreateWindow_t;
XPLMWindowID XPLMCreateWindowEx(XPLMCreateWindow_t *);
void XPLMDestroyWindow(XPLMWindowID);
void XPLMGetScreenBoundsGlobal(int *, int *, int *, int *);
void XPLMSetWindowPositioningMode(XPLMWindowID, int, int);
]])

local MOUSE_DOWN, MOUSE_UP = 1, 3
local CURSOR_DEFAULT = 0
local LAYER_FLIGHT_OVERLAY = 0
local DECORATION_NONE = 0
local FULL_SCREEN_ON_ALL_MONITORS = 3

local click_x = globalPropertyf("sim/graphics/view/click_3d_x_pixels")
local click_y = globalPropertyf("sim/graphics/view/click_3d_y_pixels")

local sdk, window, callbacks = nil, nil, {}

function efbos_touch_start(screens, wants)
    local ok, err = pcall(function()
        local library = "XPLM_64"
        if ffi.os ~= "Windows" then
            local file = ffi.os == "OSX" and "XPLM.framework/XPLM" or "XPLM_64.so"
            library = sasl.getXPlanePath() .. "/Resources/plugins/" .. file
        end
        sdk = ffi.load(library)

        local captured = false -- we took the mouse down, so the drag and up are ours too
        local function on_click(_, _, _, status)
            if status ~= MOUSE_DOWN then
                if status == MOUSE_UP then
                    local was = captured
                    captured = false
                    return was and 1 or 0
                end
                return captured and 1 or 0
            end
            if not sasl.getCSMouseIsOnPanel() then return 0 end
            local px, py = get(click_x), get(click_y)
            for tablet, r in ipairs(screens) do
                if px >= r[1] and px <= r[1] + r[3] and py >= r[2] and py <= r[2] + r[4] then
                    local handler = wants(tablet, px - r[1], py - r[2])
                    if handler then
                        captured = true
                        local hok, herr = pcall(handler)
                        if not hok then sasl.logWarning("EFB OS: click handler failed: " .. tostring(herr)) end
                        return 1
                    end
                    return 0
                end
            end
            return 0
        end

        callbacks.draw = ffi.cast("XPLMDrawWindow_f", function() end)
        callbacks.click = ffi.cast("XPLMHandleMouseClick_f", on_click)
        callbacks.cursor = ffi.cast("XPLMHandleCursor_f", function() return CURSOR_DEFAULT end)
        callbacks.wheel = ffi.cast("XPLMHandleMouseWheel_f", function() return 0 end)

        local l, t, r, b = ffi.new("int[1]"), ffi.new("int[1]"), ffi.new("int[1]"), ffi.new("int[1]")
        sdk.XPLMGetScreenBoundsGlobal(l, t, r, b)
        local p = ffi.new("XPLMCreateWindow_t")
        p.structSize = ffi.sizeof("XPLMCreateWindow_t")
        p.left, p.top, p.right, p.bottom = l[0], t[0], r[0], b[0]
        p.visible = 1
        p.drawWindowFunc = callbacks.draw
        p.handleMouseClickFunc = callbacks.click
        p.handleCursorFunc = callbacks.cursor
        p.handleMouseWheelFunc = callbacks.wheel
        p.decorateAsFloatingWindow = DECORATION_NONE
        p.layer = LAYER_FLIGHT_OVERLAY
        window = sdk.XPLMCreateWindowEx(p)
        sdk.XPLMSetWindowPositioningMode(window, FULL_SCREEN_ON_ALL_MONITORS, -1)
    end)
    if not ok then
        sasl.logWarning("EFB OS: no tablet clicks, capture window failed: " .. tostring(err))
        efbos_touch_stop()
    end
end

function efbos_touch_stop()
    if window ~= nil and sdk then sdk.XPLMDestroyWindow(window) end
    window = nil
    for k, cb in pairs(callbacks) do
        cb:free()
        callbacks[k] = nil
    end
end
