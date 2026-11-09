-- BirdLanding: finding landing spots, building the bezier approach curve, ground checks and the perch edge guard.

local CollectionService = game:GetService("CollectionService")
local Tuning = require(script.Parent:WaitForChild("BirdTuning"))
local Bird = require(script.Parent:WaitForChild("BirdState"))
local BirdMath = require(script.Parent:WaitForChild("BirdMath"))

local State = Bird.State
local IN_FLIGHT = Bird.IN_FLIGHT
local Land = Tuning.Land
local horizontal, signedYawAngle, damp = BirdMath.horizontal, BirdMath.signedYawAngle, BirdMath.damp
local lerp, smoothstep = BirdMath.lerp, BirdMath.smoothstep

local camera = workspace.CurrentCamera

local standOffset                          -- measured distance from the root to the surface when standing (nil until measured)
local nextTargetTime = 0
local perchHeight                          -- surface height of the Perch being stood on, or nil when not perched
local perchSafePos                         -- last root position that was safely on that Perch
local perchPart                            -- the Perch part being stood on
local perchAxis                            -- horizontal direction of that branch's length, or nil if it isn't branch-shaped
local perchFacing                          -- the direction the bird is turning to face on the branch, or nil

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.RespectCanCollide = true -- invisible non-colliding parts (Perch markers) are not ground

--------------------------------------------------------------------------------
-- Landing targeting
-- While flying, the camera aim picks a landable surface: terrain whose material is in
-- Land.MATERIALS, or any part (or part inside a Model/Folder) tagged Land.TAG. The result is
-- `landTarget` (nil when nothing landable is in aim), shown as a disk: green if a valid approach
-- curve exists from where the bird is now, red if not. Pressing Land with a green target starts the
-- Approaching state, which flies that curve (see the state machine section).
--------------------------------------------------------------------------------

-- Client-side marker disk. CanQuery is off so no ray ever hits it.
local marker = Instance.new("Part")
marker.Name = "LandMarker"
marker.Shape = Enum.PartType.Cylinder
marker.Size = Vector3.new(0.2, 6, 6) -- a cylinder's axis is X, so X is the thickness
marker.Anchored = true
marker.CanCollide = false
marker.CanQuery = false
marker.CanTouch = false
marker.CastShadow = false
marker.Material = Enum.Material.Neon
marker.Color = Land.MARKER_COLOR
marker.Transparency = 1
marker.Parent = camera

local targetFilter = {marker}
-- Targeting rays must SEE the invisible, non-colliding Perch parts
local targetParams = RaycastParams.new()
targetParams.FilterType = Enum.RaycastFilterType.Exclude
targetParams.IgnoreWater = true
targetParams.FilterDescendantsInstances = targetFilter
-- Standing-spot rays want the REAL surface, so non-colliding parts are skipped
local standParams = RaycastParams.new()
standParams.FilterType = Enum.RaycastFilterType.Exclude
standParams.IgnoreWater = true
standParams.RespectCanCollide = true
standParams.FilterDescendantsInstances = targetFilter

local function setRayFilters(character)
	rayParams.FilterDescendantsInstances = {character}
	targetFilter = {character, marker}
	targetParams.FilterDescendantsInstances = targetFilter
	standParams.FilterDescendantsInstances = targetFilter
end

-- Distance from the root to the surface when the character stands, measured once per character
-- while Grounded (works for any rig). Falls back to a guess until measured.
local function getStandOffset()
	return standOffset or (Bird.humanoid.HipHeight + Bird.root.Size.Y / 2)
end

local function tryMeasureStandOffset()
	if standOffset or not Bird.humanoid or not Bird.hasRoot() then return end
	if Bird.humanoid.Health <= 0 or Bird.humanoid.FloorMaterial == Enum.Material.Air then return end
	if math.abs(Bird.root.AssemblyLinearVelocity.Y) > 1 then return end
	local hit = workspace:Raycast(Bird.root.Position, Vector3.new(0, -20, 0), rayParams)
	if hit then
		standOffset = Bird.root.Position.Y - hit.Position.Y
		if Bird.debug then print(string.format("[Land] stand offset measured: %.2f studs", standOffset)) end
	end
end

-- The ground check must reach below the root by more than the standing height, or a tall rig
-- would never register as touching the ground.
local function groundCheckDist()
	return math.max(Tuning.GROUND_CHECK_DIST, getStandOffset() + 1)
end

-- A part's axes as seen from above: long and short (each {length, dir}), then its thickness
local function perchFootprint(part)
	local size, cf = part.Size, part.CFrame
	local axes = {
		{length = size.X, dir = cf.RightVector},
		{length = size.Y, dir = cf.UpVector},
		{length = size.Z, dir = cf.LookVector},
	}
	-- The most vertical axis is the part's thickness; the other two are what you see from above
	table.sort(axes, function(a, b) return math.abs(a.dir.Y) < math.abs(b.dir.Y) end)
	local long, short = axes[1], axes[2]
	if long.length < short.length then long, short = short, long end
	return long, short, axes[3]
end

local function isPerch(instance)
	while instance and instance ~= workspace do
		if CollectionService:HasTag(instance, Land.TAG) then return true end
		instance = instance.Parent
	end
	return false
end

local function isLandable(hit)
	if hit.Instance:IsA("Terrain") then
		return Land.MATERIALS[hit.Material] == true
	end
	return isPerch(hit.Instance)
end

-- Raycast that looks through non-colliding parts (foliage, effects) unless they are Perch markers
local MAX_SKIPPED_PARTS = 5
local function castTarget(origin, direction)
	local filter, found
	for _ = 1, MAX_SKIPPED_PARTS do
		local result = workspace:Raycast(origin, direction, targetParams)
		if not result then break end
		local instance = result.Instance
		if instance.CanCollide or instance:IsA("Terrain") or isPerch(instance) then
			found = result
			break
		end
		filter = filter or table.clone(targetFilter)
		table.insert(filter, instance)
		targetParams.FilterDescendantsInstances = filter
	end
	if filter then targetParams.FilterDescendantsInstances = targetFilter end
	return found
end

-- The real surface to stand on: straight down from just above the aimed point (nudged into the
-- surface, so aiming at the side of a branch still finds its top). Rejects steep surfaces.
local function standingSpotBelow(origin)
	local result = workspace:Raycast(origin, Vector3.new(0, -(Land.SPOT_LIFT + Land.SPOT_DROP), 0), standParams)
	if not result then return nil end
	if math.acos(math.clamp(result.Normal.Y, -1, 1)) > Land.MAX_SLOPE then return nil end
	return result
end

local function findStandingSpot(hit)
	return standingSpotBelow(hit.Position - hit.Normal * 0.1 + Vector3.yAxis * Land.SPOT_LIFT)
end

local function makeTarget(hitPos, spot)
	return {
		hitPos = hitPos,
		spot = spot.Position,
		normal = spot.Normal,
		rootPos = spot.Position + Vector3.yAxis * getStandOffset(), -- where the root ends up when standing
	}
end

-- One aim ray -> a full target, or nil if it does not lead to a valid landing spot
local function evaluateRay(origin, direction)
	local hit = castTarget(origin, direction * Land.TARGET_RANGE)
	if not hit or not isLandable(hit) then return nil end
	local spot = findStandingSpot(hit)
	if not spot then return nil end
	return makeTarget(hit.Position, spot)
end

-- Centre ray first. If it finds nothing landable, aim-snap: rays on two rings around the look
-- vector, and the valid hit closest (in angle) to the look vector wins.
local SNAP_RING_SCALES = {0.5, 1}
local function scanAimRays()
	local origin, look = camera.CFrame.Position, camera.CFrame.LookVector
	local target = evaluateRay(origin, look)
	if target then return target end

	local basis = CFrame.lookAt(Vector3.zero, look, math.abs(look.Y) > 0.99 and Vector3.xAxis or Vector3.yAxis)
	local best, bestAngle
	for _, ringScale in SNAP_RING_SCALES do
		local ringAngle = Land.SNAP_ANGLE * ringScale
		for i = 0, Land.SNAP_RAYS - 1 do
			local phi = i / Land.SNAP_RAYS * 2 * math.pi
			local dir = basis:VectorToWorldSpace(Vector3.new(
				math.sin(ringAngle) * math.cos(phi),
				math.sin(ringAngle) * math.sin(phi),
				-math.cos(ringAngle)
				))
			local candidate = evaluateRay(origin, dir)
			if candidate then
				local angle = math.acos(math.clamp(look:Dot((candidate.hitPos - origin).Unit), -1, 1))
				if not bestAngle or angle < bestAngle then
					best, bestAngle = candidate, angle
				end
			end
		end
	end
	return best
end

--------------------------------------------------------------------------------
-- Landing curve
-- A cubic bezier from the bird to the standing spot. Both ends are tangent-continuous:
--   * it leaves along the bird's current heading (P1 is straight ahead of the bird)
--   * it arrives on a shallow descent (Land.APPROACH_PITCH) pointing the way the bird travels over
--     the ground, so the last stretch is a smooth glide-in instead of a dive
-- The curve is sampled into an arc-length table so the bird can move along it at a given speed.
-- buildLandingPlan returns nil and a short reason when the curve is not flyable: target too close, too far behind the
-- bird, a turn tighter than Land.MAX_TURN_RATE at the current speed, or the path is blocked.
-- Close targets in front of the nose are exempt from the distance and turn-rate limits.
--------------------------------------------------------------------------------

local function bezierPoint(plan, t)
	local u = 1 - t
	return plan.p0 * (u * u * u) + plan.p1 * (3 * u * u * t) + plan.p2 * (3 * u * t * t) + plan.p3 * (t * t * t)
end

local function bezierTangent(plan, t)
	local u = 1 - t
	local d = (plan.p1 - plan.p0) * (3 * u * u) + (plan.p2 - plan.p1) * (6 * u * t) + (plan.p3 - plan.p2) * (3 * t * t)
	if d.Magnitude < 1e-4 then return plan.finalDir end
	return d.Unit
end

-- Position and unit tangent at distance `s` along the curve
local function samplePlan(plan, s)
	local cum = plan.cum
	s = math.clamp(s, 0, plan.total)
	local i = 1
	while i < Land.PLAN_SAMPLES and cum[i + 1] < s do i += 1 end
	local segLen = cum[i + 1] - cum[i]
	local f = segLen > 1e-6 and (s - cum[i]) / segLen or 0
	local t = (i - 1 + f) / Land.PLAN_SAMPLES
	return bezierPoint(plan, t), bezierTangent(plan, t)
end

-- A hop leaves the ground angled up and toward the target, whichever way the bird is facing
local function hopStartDir(offset)
	local flat = horizontal(offset)
	if flat.Magnitude < 1 then flat = horizontal(Bird.root.CFrame.LookVector) end
	return flat.Unit * math.cos(Land.HOP_PITCH) + Vector3.yAxis * math.sin(Land.HOP_PITCH)
end

local function buildLandingPlan(target)
	if not Bird.hasRoot() then return nil end
	local p0, p3 = Bird.root.Position, target.rootPos
	local offset = p3 - p0
	local dist = offset.Magnitude

	-- Not flying = a hop: it starts from standing, so the bird's flight direction and speed don't apply
	local isHop = not IN_FLIGHT[Bird.state]
	local startDir = isHop and hopStartDir(offset) or Bird.currentDir
	local startSpeed = isHop and Tuning.TAKEOFF_START_SPEED or Bird.speed

	local inFront = startDir:Dot(offset.Unit) >= math.cos(Land.FRONT_ANGLE)
	if dist < ((isHop or inFront) and Land.FRONT_MIN_DISTANCE or Land.MIN_DISTANCE) then return nil, "Too close" end
	if not isHop and startDir:Dot(offset.Unit) < math.cos(Land.MAX_TURN_ANGLE) then return nil, "Behind you" end
	local checkTurnRate = not isHop and not (inFront and dist < Land.FRONT_RANGE)

	-- Final approach: travel over the ground in the direction from the bird toward the spot, descending
	-- gently. (Straight above the spot there is no such direction, so fall back to the bird's heading.)
	local flat = horizontal(offset)
	if flat.Magnitude < 1 then flat = horizontal(startDir) end
	if flat.Magnitude < 0.01 then flat = Bird.birdHeading end
	flat = flat.Unit
	local finalDir = flat * math.cos(Land.APPROACH_PITCH) - Vector3.yAxis * math.sin(Land.APPROACH_PITCH)

	-- The farther a hop goes, the faster it flies and the later it starts slowing down
	local hopFarness = isHop and smoothstep(Land.HOP_NEAR_DISTANCE, Land.HOP_FAR_DISTANCE, dist) or 0

	local plan = {
		p0 = p0,
		p1 = p0 + startDir * dist * Land.START_HANDLE,
		p2 = p3 - finalDir * dist * Land.END_HANDLE,
		p3 = p3,
		finalDir = finalDir,
		startDir = startDir,
		entrySpeed = startSpeed,
		cruiseSpeed = lerp(Land.MIN_APPROACH_SPEED, Land.HOP_FAR_SPEED, hopFarness),
		slowdownStart = Land.HOP_FAR_SLOWDOWN_START * hopFarness,
		cum = {0}, -- cum[i + 1] = arc length at t = i / Land.PLAN_SAMPLES
		total = 0,
	}

	-- The sphere must stay smaller than the standing height, or it would touch the landing surface itself
	local pathRadius = math.max(0.25, math.min(Land.PATH_RADIUS, getStandOffset() - 0.25))

	-- Sample the curve: arc length table, obstacle check, and turn-rate check
	local planSpeed = math.max(Bird.speed, Land.MIN_APPROACH_SPEED)
	local prevPos, prevTan = p0, bezierTangent(plan, 0)
	for i = 1, Land.PLAN_SAMPLES do
		local t = i / Land.PLAN_SAMPLES
		local pos, tan = bezierPoint(plan, t), bezierTangent(plan, t)
		local step = pos - prevPos
		local segLen = step.Magnitude
		if segLen > 1e-3 then
			-- Anything solid between two samples blocks the path (the bird's own character is filtered out)
			if workspace:Spherecast(prevPos, pathRadius, step, rayParams) then return nil, "Blocked" end
			local turnRate = math.acos(math.clamp(prevTan:Dot(tan), -1, 1)) / segLen * planSpeed
			if checkTurnRate and turnRate > Land.MAX_TURN_RATE then return nil, "Turn too sharp" end
		end
		plan.total += segLen
		plan.cum[i + 1] = plan.total
		prevPos, prevTan = pos, tan
	end
	return plan
end

-- All parts that count as perches: tagged parts and every part inside a tagged Model or Folder
local perchParts = {}
local nextPerchListTime = 0
local function getPerchParts()
	local now = os.clock()
	if now < nextPerchListTime then return perchParts end
	nextPerchListTime = now + Land.PERCH_LIST_REFRESH
	table.clear(perchParts)
	for _, tagged in CollectionService:GetTagged(Land.TAG) do
		if tagged:IsDescendantOf(workspace) then
			if tagged:IsA("BasePart") then table.insert(perchParts, tagged) end
			for _, descendant in tagged:GetDescendants() do
				if descendant:IsA("BasePart") then table.insert(perchParts, descendant) end
			end
		end
	end
	return perchParts
end

-- The point on a part's top face closest to the aim ray, kept away from its tips and sides.
-- Measured along the whole part, so a thin branch can't slip between rays.
local function closestTopPoint(part, origin, look)
	local long, short, thickness = perchFootprint(part)
	local up = thickness.dir.Y >= 0 and thickness.dir or -thickness.dir
	local center = part.Position + up * (thickness.length / 2)

	-- Along the length: closest approach between the aim ray and the part's centre line
	local toCenter = center - origin
	local alignment = long.dir:Dot(look)
	local denominator = 1 - alignment * alignment
	local along = -long.dir:Dot(toCenter)
	if denominator > 1e-4 then
		along = (alignment * look:Dot(toCenter) - long.dir:Dot(toCenter)) / denominator
	end
	local halfLength = math.max(0, long.length / 2 - Land.PERCH_EDGE_INSET)
	local point = center + long.dir * math.clamp(along, -halfLength, halfLength)

	-- Across the width
	local nearestOnRay = origin + look * math.max(0, (point - origin):Dot(look))
	local halfWidth = math.max(0, short.length / 2 - Land.PERCH_EDGE_INSET)
	return point + short.dir * math.clamp((nearestOnRay - point):Dot(short.dir), -halfWidth, halfWidth)
end

-- Can the camera see this point on the perch? (Something right at the point is the perch itself.)
local function canSeePerchPoint(origin, point, part)
	local hit = castTarget(origin, point - origin)
	return not hit or hit.Instance == part or (hit.Position - point).Magnitude < 2
end

-- The best perch near the aim. Scores every perch by its angle from the aim, then runs the expensive
-- checks on the best few. A reachable perch beats a closer one that isn't. The perch the bird is
-- standing on is skipped: walking covers that, and it would otherwise win whenever you look down.
local function scanPerches()
	local origin, look = camera.CFrame.Position, camera.CFrame.LookVector
	local lastPerch = Bird.landTarget and Bird.landTarget.perch

	local candidates = {}
	for _, part in getPerchParts() do
		local reach = Land.TARGET_RANGE + part.Size.Magnitude / 2
		if part ~= perchPart and part.Parent and (part.Position - origin).Magnitude <= reach then
			local point = closestTopPoint(part, origin, look)
			local toPoint = point - origin
			if toPoint.Magnitude > 0.01 and toPoint.Magnitude <= Land.TARGET_RANGE then
				local angle = math.acos(math.clamp(look:Dot(toPoint.Unit), -1, 1))
				local score = angle - (part == lastPerch and Land.PERCH_STICKY_BONUS or 0)
				if score <= Land.PERCH_SNAP_ANGLE then
					table.insert(candidates, {part = part, point = point, score = score})
				end
			end
		end
	end
	table.sort(candidates, function(a, b) return a.score < b.score end)

	local firstBlocked
	for i = 1, math.min(#candidates, Land.PERCH_MAX_CANDIDATES) do
		local candidate = candidates[i]
		local spot = canSeePerchPoint(origin, candidate.point, candidate.part)
			and standingSpotBelow(candidate.point + Vector3.yAxis * Land.SPOT_LIFT)
		if spot and math.abs(spot.Position.Y - candidate.point.Y) <= Land.PERCH_SPOT_TOLERANCE then
			local target = makeTarget(candidate.point, spot)
			target.perch = candidate.part
			target.plan = buildLandingPlan(target)
			if target.plan then return target end
			firstBlocked = firstBlocked or target
		end
	end
	return firstBlocked
end

-- Perches first. The aim rays cover ground, and are also used if every perch nearby is unreachable.
local function scanForTarget()
	local perchTarget = scanPerches()
	if perchTarget and perchTarget.plan then return perchTarget end

	local aimTarget = scanAimRays()
	if aimTarget then
		aimTarget.plan = buildLandingPlan(aimTarget)
		if aimTarget.plan or not perchTarget then return aimTarget end
	end
	return perchTarget
end

local function setTarget(target)
	Bird.landTarget = target
	if not target then
		marker.Transparency = 1
		return
	end
	local n = target.normal
	local tangent = n:Cross(Vector3.xAxis)
	if tangent.Magnitude < 0.1 then tangent = n:Cross(Vector3.zAxis) end
	marker.CFrame = CFrame.fromMatrix(target.spot + n * 0.15, n, tangent.Unit) -- disk lies on the surface
	marker.Color = target.plan and Land.MARKER_COLOR or Land.MARKER_BLOCKED_COLOR
	marker.Transparency = 0.35
end

local function clearTarget()
	if Bird.landTarget then setTarget(nil) end
	nextTargetTime = 0
end

-- Targeting runs on the ground (hops), in Gliding, and in Takeoff once Land.MIN_AIR_TIME has passed
local function targetingActive()
	if not Bird.hasRoot() or not Bird.humanoid or Bird.humanoid.Health <= 0 then return false end
	if Bird.state == State.Gliding or Bird.state == State.Grounded or Bird.state == State.Landing then return true end
	return Bird.state == State.Takeoff and Bird.stateTime() >= Land.MIN_AIR_TIME
end

local function updateTarget()
	if not targetingActive() then
		clearTarget()
		return
	end
	local now = os.clock()
	if now < nextTargetTime then return end
	nextTargetTime = now + 1 / (IN_FLIGHT[Bird.state] and Land.TARGET_HZ or Land.GROUND_TARGET_HZ)
	setTarget(scanForTarget()) -- a target with no plan shows a red marker, and Land does nothing
end

-- Land pressed: start the approach if there is a reachable target in aim; pressing again during the
-- approach cancels it and returns to Gliding.
function Bird.requestLanding()
	if Bird.state == State.Approaching then
		Bird.setState(State.Gliding)
		return
	end
	if not targetingActive() or not Bird.landTarget then return end

	-- Re-plan from where the bird is right now (the cached plan is up to 1/Land.TARGET_HZ old)
	local plan, reason = buildLandingPlan(Bird.landTarget)
	if not plan then
		if Bird.debug then print("[Land] can't land here: " .. tostring(reason)) end
		return
	end
	if Bird.debug then
		print(string.format("[Land] approach started: %.0f studs of curve to a spot %.0f studs away",
			plan.total, (Bird.landTarget.rootPos - Bird.root.Position).Magnitude))
	end
	Bird.approachPlan = plan
	Bird.setState(State.Approaching)
end

local function groundWithin(distance)
	return workspace:Raycast(Bird.root.Position, Vector3.new(0, -distance, 0), rayParams) ~= nil
end

-- The horizontal direction a part runs along, seen from above, or nil if it isn't long and narrow
local function findBranchAxis(part)
	local long, short = perchFootprint(part)
	if short.length > Tuning.PERCH_MAX_WIDTH or long.length < short.length * Tuning.PERCH_MIN_LENGTH_RATIO then
		return nil
	end
	local flat = horizontal(long.dir)
	return flat.Magnitude > 0.1 and flat.Unit or nil
end

local function setPerchPart(part)
	if part == perchPart then return end
	perchPart = part
	perchAxis = part and findBranchAxis(part) or nil
end

local function hasSurfaceBelow(point)
	return workspace:Raycast(point, Vector3.new(0, -(point.Y - perchHeight + Tuning.PERCH_MAX_DROP), 0), standParams) ~= nil
end

-- At an edge, finds the smallest turn away from moveDir that keeps the bird on the Perch, keeping only the
-- part of its movement that goes that way. Walking straight at the edge is equally open on both sides,
-- so it returns nil and the bird just stops instead of drifting sideways.
local SLIDE_ANGLES = {math.rad(15), math.rad(30), math.rad(45), math.rad(60), math.rad(75)}
local function findEdgeSlide(moveDir, base, moved)
	local function try(angle)
		local dir = CFrame.fromAxisAngle(Vector3.yAxis, angle):VectorToWorldSpace(moveDir)
		local target = base + dir * math.max(0, moved:Dot(dir))
		if hasSurfaceBelow(target + dir * Tuning.PERCH_EDGE_MARGIN) then return dir, target end
		return nil
	end
	for _, angle in SLIDE_ANGLES do
		local leftDir, leftTarget = try(angle)
		local rightDir, rightTarget = try(-angle)
		if leftDir and rightDir then return nil end
		if leftDir then return leftDir, leftTarget end
		if rightDir then return rightDir, rightTarget end
	end
	return nil
end

-- Stops a bird standing on a Perch from going over its edge, sliding it along the edge when it comes in
-- at an angle. Stepping onto other ground at about the same height is still allowed; only a real drop
-- is blocked. Returns true if the bird's movement had to be corrected.
local function guardPerchEdge()
	if not Bird.hasRoot() or not Bird.humanoid or Bird.humanoid.Health <= 0 then return false end
	local pos = Bird.root.Position
	local rootHeight = getStandOffset()

	-- Keeps the last answer while nothing is close below, so jumping on a Perch stays guarded
	local under = castTarget(pos, Vector3.new(0, -(rootHeight + Tuning.PERCH_STAND_MARGIN), 0))
	if under then
		if isPerch(under.Instance) then
			if not perchHeight then perchSafePos = pos end
			perchHeight = pos.Y - rootHeight
			setPerchPart(under.Instance)
		else
			perchHeight = nil
			setPerchPart(nil)
		end
	end
	if not perchHeight then return false end

	local velocity = Bird.root.AssemblyLinearVelocity
	local flatVelocity = horizontal(velocity)
	local probe = pos
	if flatVelocity.Magnitude > 0.5 then
		probe += flatVelocity.Unit * Tuning.PERCH_EDGE_MARGIN
	end
	if hasSurfaceBelow(probe) then
		perchSafePos = pos
		return false
	end

	-- Off the edge: go back to the last safe spot, plus whatever part of the move runs along the edge
	local base = Vector3.new(perchSafePos.X, pos.Y, perchSafePos.Z)
	local slideDir, target
	if flatVelocity.Magnitude > 0.5 then
		slideDir, target = findEdgeSlide(flatVelocity.Unit, base, horizontal(pos - base))
	end
	target = target or base
	local keptVelocity = slideDir and slideDir * math.max(0, flatVelocity:Dot(slideDir)) or Vector3.zero

	Bird.root.CFrame += target - pos
	Bird.root.AssemblyLinearVelocity = keptVelocity + Vector3.new(0, velocity.Y, 0)
	perchSafePos = target
	return true
end

local function stopPerchFacing()
	if perchFacing and Bird.humanoid then Bird.humanoid.AutoRotate = true end
	perchFacing = nil
end

-- On a branch the bird looks straight out from whichever long side the camera points toward. Only the
-- body turns; walking still follows the camera as usual.
local function updatePerchFacing(dt)
	if not perchAxis or not Bird.hasRoot() or not Bird.humanoid or Bird.humanoid.Health <= 0 then
		stopPerchFacing()
		return
	end

	local side = perchAxis:Cross(Vector3.yAxis).Unit
	local cameraFlat = horizontal(Bird.lockedLook or camera.CFrame.LookVector) -- free-look holds the current side
	local cameraDir = cameraFlat.Magnitude > 0.05 and cameraFlat.Unit or side
	if perchFacing then
		local current = perchFacing:Dot(side) >= 0 and side or -side -- the branch may have changed
		perchFacing = cameraDir:Dot(current) < -Tuning.PERCH_FACE_FLIP_MARGIN and -current or current
	else
		perchFacing = cameraDir:Dot(side) >= 0 and side or -side
	end
	Bird.humanoid.AutoRotate = false

	local rootCFrame = Bird.root.CFrame
	local bodyFlat = horizontal(rootCFrame.LookVector)
	if bodyFlat.Magnitude < 0.05 then return end
	local step = signedYawAngle(bodyFlat.Unit, perchFacing) * damp(Tuning.PERCH_TURN_RESPONSE, dt)
	Bird.root.CFrame = CFrame.new(rootCFrame.Position) * CFrame.fromAxisAngle(Vector3.yAxis, step) * rootCFrame.Rotation
end

local function resetPerch()
	perchHeight, perchSafePos = nil, nil
	setPerchPart(nil)
	stopPerchFacing()
end

local function resetStandOffset()
	standOffset = nil
end

return {
	setRayFilters = setRayFilters,
	getStandOffset = getStandOffset,
	tryMeasureStandOffset = tryMeasureStandOffset,
	groundCheckDist = groundCheckDist,
	samplePlan = samplePlan,
	buildLandingPlan = buildLandingPlan,
	clearTarget = clearTarget,
	updateTarget = updateTarget,
	groundWithin = groundWithin,
	guardPerchEdge = guardPerchEdge,
	updatePerchFacing = updatePerchFacing,
	resetPerch = resetPerch,
	resetStandOffset = resetStandOffset,
}