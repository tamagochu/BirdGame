-- SurvivalShared: range checks used by both sides. The server uses them to decide whether eating
-- or drinking is allowed; the client uses the same checks only to show the "Eat" / "Drink" prompt.

local CollectionService = game:GetService("CollectionService")
local Tuning = require(script.Parent:WaitForChild("SurvivalTuning"))

local Shared = {}

-- A bush setting: the bush's own attribute if it has one, otherwise the default
function Shared.bushSetting(bush, name)
	local value = bush:GetAttribute(name)
	if type(value) == "number" then return value end
	return Tuning.BUSH_DEFAULTS[name]
end

-- The bounding box of a tagged Part or Model, or nil
local function boxOf(instance)
	if instance:IsA("BasePart") then
		return instance.CFrame, instance.Size
	elseif instance:IsA("Model") then
		local ok, cf, size = pcall(instance.GetBoundingBox, instance)
		if ok then return cf, size end
	end
	return nil
end

-- Distance from a point to the surface of a box (0 inside it)
local function distanceToBox(point, cf, size)
	local p = cf:PointToObjectSpace(point)
	local half = size / 2
	local clamped = Vector3.new(
		math.clamp(p.X, -half.X, half.X),
		math.clamp(p.Y, -half.Y, half.Y),
		math.clamp(p.Z, -half.Z, half.Z)
	)
	return (p - clamped).Magnitude
end

-- The closest bush with servings left within FORAGE_RANGE of pos, or nil
function Shared.findBush(pos)
	local best, bestDist = nil, Tuning.FORAGE_RANGE
	for _, bush in CollectionService:GetTagged(Tuning.BUSH_TAG) do
		if bush:IsDescendantOf(workspace) and (bush:GetAttribute("ServingsLeft") or 0) > 0 then
			local cf, size = boxOf(bush)
			if cf then
				local dist = distanceToBox(pos, cf, size)
				if dist <= bestDist then
					best, bestDist = bush, dist
				end
			end
		end
	end
	return best
end

local waterRayParams = RaycastParams.new()
waterRayParams.FilterType = Enum.RaycastFilterType.Exclude
waterRayParams.IgnoreWater = false

-- True if terrain water is under the bird or within DRINK_RANGE around it
function Shared.waterNear(pos, character)
	waterRayParams.FilterDescendantsInstances = {character}
	local down = Vector3.new(0, -Tuning.WATER_RAY_LENGTH, 0)
	for i = 0, Tuning.WATER_RAY_COUNT do
		local offset = Vector3.zero
		if i > 0 then
			local angle = (i / Tuning.WATER_RAY_COUNT) * math.pi * 2
			offset = Vector3.new(math.cos(angle), 0, math.sin(angle)) * Tuning.DRINK_RANGE
		end
		local hit = workspace:Raycast(pos + offset, down, waterRayParams)
		if hit and hit.Instance == workspace.Terrain and hit.Material == Enum.Material.Water then
			return true
		end
	end
	return false
end

local function hasRoom(player, meter)
	local value = player:GetAttribute(meter) or Tuning.MAX
	return value < Tuning.MAX - Tuning.FULL_MARGIN
end

-- What foraging here would do: "Food" plus the bush, "Water", or nil.
-- A bush wins over water. A full meter doesn't count, so a full bird standing by a lake gets nothing.
function Shared.pickSource(player, character, root)
	local pos = root.Position
	if hasRoom(player, "Food") then
		local bush = Shared.findBush(pos)
		if bush then return "Food", bush end
	end
	if hasRoom(player, "Water") and Shared.waterNear(pos, character) then
		return "Water", nil
	end
	return nil, nil
end

return Shared
