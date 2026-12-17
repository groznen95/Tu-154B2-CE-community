-- Smooth 3D movement of cockpit toggle switches and selectors.
--
-- The switch datarefs are integers that the logic flips in one frame. The 3D
-- objects animate "<name>_anim" floats instead (see tools/gen_switch_anim.py),
-- which follow the real value here. Only the picture is eased: the systems
-- still see the new switch position at once.

defineProperty("frame_time", globalPropertyf("tu154b2/custom/time/frame_time"))

local SPEED = 20     -- 1/s, exponential approach: ~95% of the way in 0.15 s
local SNAP = 0.01     -- closer than this, jump to the exact value
local SETTLE = 2      -- s after load: follow instantly (state restore, panel setup)

local names = dofile(sasl.getAircraftPath() .. "/plugins/sasl/data/modules/Custom Module/animation/switch_anim_list.lua")

local src = {}
local anim = {}
local cur = {}
local count = 0
for _, name in ipairs(names) do
	local s = sasl.findDataRef(name, TYPE_INT, true)
	if s then
		count = count + 1
		src[count] = s
		local v = sasl.getDataRef(s)
		anim[count] = sasl.createDataRef(name .. "_anim", TYPE_FLOAT, false, false, false)
		sasl.setDataRef(anim[count], v)
		cur[count] = v
	else
		sasl.logWarning("switch_anim: " .. name .. " not found")
	end
end

local settle = SETTLE

function update()
	local dt = get(frame_time)
	local k
	if settle > 0 then
		settle = settle - dt
		k = 1
	else
		k = math.min(1, SPEED * dt)
	end
	if k <= 0 then return end
	for i = 1, count do
		local target = sasl.getDataRef(src[i])
		local v = cur[i]
		if v ~= target then
			v = v + (target - v) * k
			if math.abs(target - v) < SNAP then v = target end
			cur[i] = v
			sasl.setDataRef(anim[i], v)
		end
	end
end
