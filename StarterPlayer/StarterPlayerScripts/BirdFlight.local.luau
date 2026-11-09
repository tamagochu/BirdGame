--!nolint LocalShadow
-- BirdFlight.client.lua (LocalScript)
-- Press F to take off. The bird steers toward where the camera looks.
--
-- The bird is always in exactly one state:
--   Grounded -> Takeoff -> Gliding <-> Looping -> Landing -> Grounded
-- Each state has enter / exit / update hooks (see the state machine section). Anything that
-- depends on the phase of flight checks `state`, not scattered flags and timers.
--
-- Sections: services, tuning, state, input, math helpers, steering, speed, flight objects,
--           landing targeting, state machine, HUD, character lifecycle.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local ContextActionService = game:GetService("ContextActionService")
local CollectionService = game:GetService("CollectionService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

-- Keys (gamepad / touch equivalents are bound in the input section)
local TOGGLE_KEY = Enum.KeyCode.F
local FREELOOK_KEY = Enum.KeyCode.C -- hold to look around without steering the bird

-- Speed
local CRUISE_SPEED = 40      -- normal glide speed
local BOOST_SPEED = 60       -- speed while boosting
local MIN_SPEED = 10         -- slowest the bird can glide (while not braking)
local BRAKE_MIN_SPEED = 5    -- braking slows the bird down to this and no further (it keeps gliding forward, never stands still)
local MAX_SPEED = 140
local GRAVITY_ACCEL = 35     -- acceleration (studs/s^2) along the flight path when diving straight down; climbing slows you by the same rule
local DIVE_TERMINAL_SPEED = 140 -- terminal velocity of a straight vertical dive (shallower dives top out lower)
local ACCEL = 0.5            -- how quickly speed approaches the cruise/boost speed
local BRAKE_ACCEL = 1        -- how quickly braking slows you toward BRAKE_MIN_SPEED

-- Steering
local TURN_RESPONSE = 4      -- how strongly the bird turns toward the camera (higher = snappier)
local MAX_PITCH_RATE = math.rad(110) -- fastest the bird can pitch (rad/s); a half loop takes about 180/110 s
local MAX_YAW_RATE = math.rad(90)    -- fastest the bird can yaw (rad/s)
local MIN_TURN_AUTHORITY = 0.5       -- turning is sluggish at low speed (stall feel): authority = speed/CRUISE_SPEED, never below this
local SIDE_STEER_ANGLE = math.rad(70) -- how far A/D (left stick / thumbstick) swing the heading

-- Loops. Gliding becomes Looping only when the camera faces the OPPOSITE way (heading) AND is well
-- above or below the nose. Anything else is a plain turn or push-over, so flying up and down while
-- looking the same way never loops.
local LOOP_HEADING_ANGLE = math.rad(110)   -- camera heading must differ from the bird's heading by more than this...
local LOOP_ELEVATION_ANGLE = math.rad(60)  -- ...and the camera must be this far above/below the nose (otherwise it's a flat U-turn)
local LOOP_EXIT_ANGLE = math.rad(40)       -- Looping ends once the nose is this close to the camera target
local LOOP_CANCEL_ANGLE = math.rad(60)     -- ...or if the camera heading comes back to within this of the heading the loop started in
local LOOP_PULL_THRESHOLD = math.rad(110)  -- during a loop, a target more than this far below the nose is reached by pulling through, not pushing over
local LOOP_MAX_TIME = 6        -- safety net: a loop never lasts longer than this (seconds)...
local LOOP_COOLDOWN = 1.5      -- ...and then can't restart for this long

-- Leveling and banking
local LEVEL_RESPONSE = 2             -- how quickly the wings level out after turning/looping
local MAX_ROLL_RECOVER_RATE = math.rad(200) -- fastest the bird rolls back feet-down after a loop (rad/s)
local INVERTED_HOLD_ERROR = math.rad(45)    -- the bird may stay upside down only while it is still pulling through a turn this far from its target
local MAX_BANK = math.rad(30)
local BANK_PER_TURN_RATE = 0.6       -- radians of bank per (rad/s) of turning; raise for more lean

-- Camera
local NORMAL_FOV = 70
local BOOST_FOV = 75
local FOV_RETURN_TIME = 0.8   -- seconds for the FOV to ease back to normal after landing

-- Takeoff and landing
local GROUND_CHECK_DIST = 4   -- how far below the bird counts as "ground" (raise if it doesn't land, lower if it lands too early)
local TAKEOFF_GRACE = 1.5     -- length of the Takeoff state in seconds: no landing check and no loops until it ends (must cover the slow climb)
local TAKEOFF_PITCH = 0.5     -- minimum upward pitch of the takeoff direction
local TAKEOFF_FORWARD_TIME = 1.0 -- seconds into Takeoff during which the camera can't pull the bird below the horizon (keep below TAKEOFF_GRACE)
local TAKEOFF_START_SPEED = 8 -- speed right when pressing F
local TAKEOFF_RAMP_TIME = 0.5 -- seconds to accelerate from the start speed up to cruise speed (keep below TAKEOFF_GRACE)
local SKID_TIME = 0.6         -- length of the Landing state: seconds the bird slides after landing
local SKID_SPEED_FACTOR = 0.5 -- fraction of landing speed kept as skid speed (raise for a longer skid)

-- Landing targeting (aim at a landable surface; the Land action itself comes in a later step)
local LAND_TAG = "Perch"             -- CollectionService tag for landable parts (a Part, or a Model/Folder holding parts)
local LAND_MATERIALS = {             -- terrain materials that count as landable
	[Enum.Material.Grass] = true,
	[Enum.Material.Mud] = true,
	[Enum.Material.Sand] = true,
	[Enum.Material.Ground] = true,
	[Enum.Material.Rock] = true,
	[Enum.Material.Snow] = true,
}
local LAND_TARGET_RANGE = 300        -- max aim distance in studs
local LAND_MAX_SLOPE = math.rad(35)  -- max surface tilt from flat
local LAND_SNAP_ANGLE = math.rad(12) -- aim-snap cone half-angle around the camera look vector
local LAND_SNAP_RAYS = 8             -- extra rays per snap ring (two rings: half angle and full angle)
local LAND_TARGET_HZ = 20            -- how often the targeting raycasts run
local LAND_MIN_AIR_TIME = 0.3        -- Land is ignored (and no marker shown) this long after takeoff starts
local LAND_SPOT_LIFT = 3             -- the standing-spot ray starts this far above the aimed point...
local LAND_SPOT_DROP = 30            -- ...and looks this far below it
local LAND_MARKER_COLOR = Color3.fromRGB(90, 220, 110)
local LAND_DEBUG = true              -- prints (stand offset, Land presses); set to false when done testing

local SEA_LEVEL = 0           -- world Y that counts as height 0 on the HUD (set to your water level's Y)

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local State = {
	Grounded = "Grounded",
	Takeoff = "Takeoff",
	Gliding = "Gliding",
	Looping = "Looping",
	Landing = "Landing",
}
local IN_FLIGHT = {[State.Takeoff] = true, [State.Gliding] = true, [State.Looping] = true}

local state = State.Grounded
local stateEnteredAt = os.clock()
local states = {}          -- state name -> {enter, exit, update}; filled in the state machine section
local setState             -- defined in the state machine section
local requestLanding       -- defined in the landing targeting section
local requestTakeoff       -- defined in the state machine section

local function stateTime() -- seconds spent in the current state
	return os.clock() - stateEnteredAt
end

local humanoid, root
local attachment, linearVelocity, alignOrientation
local fovTween

local orient = CFrame.identity               -- the bird's full 3D attitude (rotation only)
local currentDir = Vector3.new(0, 0, -1)     -- orient.LookVector
local speed = 0
local bank = 0
local takeoffFlat = Vector3.new(0, 0, -1)    -- horizontal heading chosen at takeoff
local birdHeading = Vector3.new(0, 0, -1)    -- last reliable horizontal heading of the nose
local lockedLook                             -- heading kept while free-look is held
local loopStartHeading = Vector3.new(0, 0, -1)
local loopCooldownUntil = 0
local landTarget                           -- current landing target {hitPos, spot, normal, instance, rootPos}, or nil
local standOffset                          -- measured distance from the root to the surface when standing (nil until measured)
local nextTargetTime = 0
local skidVelocity = Vector3.zero            -- horizontal velocity the Landing state fades out

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.RespectCanCollide = true -- invisible non-colliding parts (Perch markers) are not ground

--------------------------------------------------------------------------------
-- Input
-- Keyboard, gamepad and touch buttons all go through ContextActionService and write into
-- inputState; the flight code only reads inputState. A/D swing comes from the default PlayerModule
-- move vector, so it works the same on keyboard (A/D), gamepad (left stick) and mobile (thumbstick).
--------------------------------------------------------------------------------

local LAND_ACTION = "BirdLand"
local TAKEOFF_ACTION = "BirdTakeoff"
local BOOST_ACTION = "BirdBoost"
local BRAKE_ACTION = "BirdBrake"
local FREELOOK_ACTION = "BirdFreeLook"
local ACTION_PRIORITY = Enum.ContextActionPriority.High.Value

-- Touch button layout (guesses; tweak to taste). Only shown on touch devices.
local TAKEOFF_BUTTON_POS = UDim2.new(1, -180, 1, -150)
local BOOST_BUTTON_POS = UDim2.new(1, -180, 1, -150)
local BRAKE_BUTTON_POS = UDim2.new(1, -260, 1, -90)
local LAND_BUTTON_POS = UDim2.new(1, -260, 1, -250) -- must not overlap Boost (Fly and Boost share a spot)
local FREELOOK_BUTTON_POS = UDim2.new(1, -260, 1, -170)

local inputState = {boost = false, brake = false, freeLook = false}
local controls -- PlayerModule controls, loaded in the background

task.spawn(function()
	local ok, result = pcall(function()
		return require(player:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule")):GetControls()
	end)
	if ok then controls = result end
end)

-- -1 (left) .. +1 (right)
local function getSwingInput()
	if controls then
		return math.clamp(controls:GetMoveVector().X, -1, 1)
	end
	local x = 0 -- fallback until the controls have loaded
	if UserInputService:IsKeyDown(Enum.KeyCode.D) then x += 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.A) then x -= 1 end
	return x
end

local function holdHandler(key)
	return function(_, actionState)
		-- Begin = held; End/Cancel (including being unbound while held) = released
		inputState[key] = actionState == Enum.UserInputState.Begin
		return Enum.ContextActionResult.Pass
	end
end

local function configureButton(name, title, position)
	ContextActionService:SetTitle(name, title)
	ContextActionService:SetPosition(name, position)
end

local function unbindTakeoff()
	ContextActionService:UnbindAction(TAKEOFF_ACTION)
end

local function bindTakeoff()
	ContextActionService:BindActionAtPriority(TAKEOFF_ACTION, function(_, actionState)
		if actionState == Enum.UserInputState.Begin then
			requestTakeoff()
		end
		return Enum.ContextActionResult.Sink -- also keeps gamepad A from jumping
	end, true, ACTION_PRIORITY, TOGGLE_KEY, Enum.KeyCode.ButtonA)
	configureButton(TAKEOFF_ACTION, "Fly", TAKEOFF_BUTTON_POS)
end

local function unbindFlightActions()
	ContextActionService:UnbindAction(LAND_ACTION)
	ContextActionService:UnbindAction(BOOST_ACTION)
	ContextActionService:UnbindAction(BRAKE_ACTION)
	ContextActionService:UnbindAction(FREELOOK_ACTION)
	inputState.boost, inputState.brake, inputState.freeLook = false, false, false
end

local function bindFlightActions()
	inputState.boost, inputState.brake, inputState.freeLook = false, false, false
	ContextActionService:BindActionAtPriority(BOOST_ACTION, holdHandler("boost"), true, ACTION_PRIORITY,
		Enum.KeyCode.LeftShift, Enum.KeyCode.W, Enum.KeyCode.ButtonR2)
	ContextActionService:BindActionAtPriority(BRAKE_ACTION, holdHandler("brake"), true, ACTION_PRIORITY,
		Enum.KeyCode.LeftControl, Enum.KeyCode.ButtonL2)
	ContextActionService:BindActionAtPriority(FREELOOK_ACTION, holdHandler("freeLook"), true, ACTION_PRIORITY,
		FREELOOK_KEY, Enum.KeyCode.ButtonR3)
	configureButton(BOOST_ACTION, "Boost", BOOST_BUTTON_POS)

	-- Land: same keys as takeoff (which is unbound while flying). Always sinks the input so gamepad A
	-- never jumps; requestLanding decides whether the press does anything.
	ContextActionService:BindActionAtPriority(LAND_ACTION, function(_, actionState)
		if actionState == Enum.UserInputState.Begin then
			requestLanding()
		end
		return Enum.ContextActionResult.Sink
	end, true, ACTION_PRIORITY, TOGGLE_KEY, Enum.KeyCode.ButtonA)
	configureButton(LAND_ACTION, "Land", LAND_BUTTON_POS)
	configureButton(BRAKE_ACTION, "Brake", BRAKE_BUTTON_POS)
	configureButton(FREELOOK_ACTION, "Look", FREELOOK_BUTTON_POS)
end

--------------------------------------------------------------------------------
-- Math helpers
--------------------------------------------------------------------------------

local function clamp01(x)
	return math.clamp(x, 0, 1)
end

local function horizontal(v)
	return Vector3.new(v.X, 0, v.Z)
end

-- Signed angle between two horizontal unit vectors; positive = b is to the left of a.
local function signedYawAngle(a, b)
	return math.atan2(a.Z * b.X - a.X * b.Z, a:Dot(b))
end

local function elevation(v)
	return math.asin(math.clamp(v.Y, -1, 1))
end

--------------------------------------------------------------------------------
-- Steering
-- The bird has a full 3D attitude (orient), so it can loop and fly inverted. The error to the
-- camera target is measured two ways and blended:
--   * bird frame (own axes): needed for loops, inverted and near-vertical flight
--   * world frame (heading + elevation): used in normal upright flight, so A/D and looking
--     backwards while level are just turns and never pitch the bird
--------------------------------------------------------------------------------

-- Gliding -> Looping when the camera faces the opposite way (and is well above/below the nose).
-- Looping -> Gliding when the nose is near the target, the camera turns back, or the loop times out.
-- Being a state (a latch), it can't flip-flop at the boundary. Takeoff never loops.
local function updateLoopTransitions(targetDir, look0)
	local targetFlat = horizontal(targetDir)
	local headingKnown = targetFlat.Magnitude > 0.2 -- looking almost straight up/down has no usable heading
	local targetHeading = headingKnown and targetFlat.Unit or nil

	if state == State.Gliding then
		if targetHeading and os.clock() >= loopCooldownUntil then
			local headingDiff = math.abs(signedYawAngle(birdHeading, targetHeading))
			local elevDiff = math.abs(elevation(targetDir) - elevation(look0))
			if headingDiff > LOOP_HEADING_ANGLE and elevDiff > LOOP_ELEVATION_ANGLE then
				setState(State.Looping)
			end
		end
	elseif state == State.Looping then
		local angleToTarget = math.acos(math.clamp(look0:Dot(targetDir), -1, 1))
		local backOnCourse = targetHeading ~= nil
			and math.abs(signedYawAngle(loopStartHeading, targetHeading)) < LOOP_CANCEL_ANGLE
		local timedOut = stateTime() > LOOP_MAX_TIME
		if angleToTarget < LOOP_EXIT_ANGLE or backOnCourse or timedOut then
			if timedOut then loopCooldownUntil = os.clock() + LOOP_COOLDOWN end
			setState(State.Gliding)
		end
	end
end

-- Rotates `orient` toward targetDir. Returns the yaw rate (rad/s, positive = left) for banking.
local function updateAttitude(dt, targetDir)
	local lv = orient:VectorToObjectSpace(targetDir) -- target in bird space: +X right, +Y up, -Z forward
	local look0, up0 = orient.LookVector, orient.UpVector
	local lookFlat = horizontal(look0)
	local targetFlat = horizontal(targetDir)

	if lookFlat.Magnitude > 0.15 then birdHeading = lookFlat.Unit end
	updateLoopTransitions(targetDir, look0)
	local looping = state == State.Looping

	-- Bird-frame errors
	local pitchErrBird = math.atan2(lv.Y, -lv.Z)
	-- Only during a loop: a target far below the nose is reached by pulling through, not pushing over
	if looping and pitchErrBird < -LOOP_PULL_THRESHOLD then
		pitchErrBird += 2 * math.pi
	end
	if looping then
		-- In a loop the pull must not fade just because the target is off to one side (that made the
		-- bird circle upward in a spiral): pitch until the target is in front, THEN yaw toward it.
		pitchErrBird *= clamp01((1 - math.abs(lv.X)) / 0.15)
	else
		-- Only pitch when the target is roughly in the bird's pitch plane. If it is mostly to the side,
		-- just yaw toward it, so a small height difference never reads as a huge pitch error.
		pitchErrBird *= clamp01(1 - (math.abs(lv.X) - 0.3) / 0.5)
	end
	local yawErrBird = -math.asin(math.clamp(lv.X, -1, 1)) -- negative = turn right
	if looping then
		-- Little yaw while the target is still behind the bird; full yaw once it is ahead
		yawErrBird *= 0.25 + 0.75 * clamp01(-lv.Z / 0.3)
	end

	-- World-frame errors (positive yaw = turn left)
	local pitchErrWorld = elevation(targetDir) - elevation(look0)
	local yawErrWorld = 0
	if lookFlat.Magnitude > 0.05 and targetFlat.Magnitude > 0.05 then
		yawErrWorld = signedYawAngle(lookFlat.Unit, targetFlat.Unit)
		-- A camera pointing almost straight up/down has an unreliable heading: fade the yaw out
		yawErrWorld *= clamp01((targetFlat.Magnitude - 0.1) / 0.2)
	end

	-- World-frame weight: upright and not pointing near-vertical, and not in the middle of a loop
	local w = 0
	if not looping then
		w = clamp01(up0.Y * 3) * clamp01((lookFlat.Magnitude - 0.2) / 0.3)
	end

	local pitchErr = pitchErrBird + (pitchErrWorld - pitchErrBird) * w

	-- Less authority at low speed, so the top of a loop (slowest point) feels like a stall
	local authority = math.clamp(speed / CRUISE_SPEED, MIN_TURN_AUTHORITY, 1)
	local pitchStep = math.clamp(pitchErr * TURN_RESPONSE, -MAX_PITCH_RATE, MAX_PITCH_RATE) * authority * dt
	local yawStepBird = math.clamp(yawErrBird * (1 - w) * TURN_RESPONSE, -MAX_YAW_RATE, MAX_YAW_RATE) * authority * dt
	local yawStepWorld = math.clamp(yawErrWorld * w * TURN_RESPONSE, -MAX_YAW_RATE, MAX_YAW_RATE) * authority * dt

	orient = CFrame.fromAxisAngle(Vector3.yAxis, yawStepWorld)
		* orient
		* CFrame.fromAxisAngle(Vector3.xAxis, pitchStep)
		* CFrame.fromAxisAngle(Vector3.yAxis, yawStepBird)

	-- Level the wings; fades out near vertical where "level" is undefined. Upside down is only
	-- allowed while still pulling through a loop; otherwise the bird rolls back feet-down.
	local right, up, look = orient.RightVector, orient.UpVector, orient.LookVector
	local levelWeight = horizontal(look).Magnitude
	local keepInverted = up.Y < 0 and pitchErr > INVERTED_HOLD_ERROR
	local rollErr
	if keepInverted then
		rollErr = math.atan2(-right.Y, -up.Y) -- level, but stay inverted
	else
		rollErr = math.atan2(right.Y, up.Y)   -- level and upright
	end
	local rollStep = rollErr * (1 - math.exp(-LEVEL_RESPONSE * dt)) * levelWeight
	rollStep = math.clamp(rollStep, -MAX_ROLL_RECOVER_RATE * dt, MAX_ROLL_RECOVER_RATE * dt)
	orient = (orient * CFrame.fromAxisAngle(Vector3.zAxis, -rollStep)):Orthonormalize()

	currentDir = orient.LookVector

	return dt > 0 and (yawStepBird + yawStepWorld) / dt or 0
end

-- Where the bird wants to point: the camera direction (or the locked free-look heading), swung by A/D.
local function getTargetDir()
	if inputState.freeLook then
		lockedLook = lockedLook or camera.CFrame.LookVector
	else
		lockedLook = nil
	end

	local baseLook = lockedLook or camera.CFrame.LookVector
	-- Early in Takeoff, a camera below the horizon only steers the heading but can't pull the
	-- bird down yet, so it flies forward first and then dives
	if state == State.Takeoff and stateTime() < TAKEOFF_FORWARD_TIME and baseLook.Y < 0 then
		local flat = horizontal(baseLook)
		if flat.Magnitude < 0.3 then flat = takeoffFlat end
		baseLook = flat.Unit
	end

	local swing = CFrame.fromAxisAngle(Vector3.yAxis, -getSwingInput() * SIDE_STEER_ANGLE)
	return swing:VectorToWorldSpace(baseLook)
end

--------------------------------------------------------------------------------
-- Speed
--------------------------------------------------------------------------------

local function updateSpeed(dt, braking, boosting)
	if braking then
		speed += (BRAKE_MIN_SPEED - speed) * (1 - math.exp(-BRAKE_ACCEL * dt))
	elseif state == State.Takeoff and stateTime() < TAKEOFF_RAMP_TIME then
		-- Takeoff: start slowly and accelerate (quadratic ease-in) up to cruise speed
		local alpha = stateTime() / TAKEOFF_RAMP_TIME
		speed = TAKEOFF_START_SPEED + (CRUISE_SPEED - TAKEOFF_START_SPEED) * alpha * alpha
	else
		local targetSpeed = boosting and BOOST_SPEED or CRUISE_SPEED

		-- Thrust: ease up toward cruise/boost speed (never pushes you above it)
		if speed < targetSpeed then
			speed += (targetSpeed - speed) * (1 - math.exp(-ACCEL * dt))
		end

		-- Gravity along the flight path: diving accelerates, climbing decelerates
		local acceleration = -currentDir.Y * GRAVITY_ACCEL

		-- Drag (only above the thrust speed): grows with speed squared, so a vertical dive
		-- accelerates at ~GRAVITY_ACCEL at first and levels off at DIVE_TERMINAL_SPEED
		if speed > targetSpeed then
			acceleration -= GRAVITY_ACCEL * (speed / DIVE_TERMINAL_SPEED) ^ 2
		end

		speed = math.clamp(speed + acceleration * dt, MIN_SPEED, MAX_SPEED)
	end
end

--------------------------------------------------------------------------------
-- Flight objects (physics movers)
--------------------------------------------------------------------------------

local function createMovers()
	attachment = Instance.new("Attachment")
	attachment.Parent = root

	linearVelocity = Instance.new("LinearVelocity")
	linearVelocity.Attachment0 = attachment
	linearVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
	linearVelocity.MaxForce = math.huge
	linearVelocity.VectorVelocity = currentDir * speed
	linearVelocity.Parent = root

	alignOrientation = Instance.new("AlignOrientation")
	alignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
	alignOrientation.Attachment0 = attachment
	alignOrientation.RigidityEnabled = false
	alignOrientation.MaxTorque = math.huge
	alignOrientation.Responsiveness = 20
	alignOrientation.Parent = root
end

local function destroyMovers()
	for _, obj in {linearVelocity, alignOrientation, attachment} do
		if obj then obj:Destroy() end
	end
	linearVelocity, alignOrientation, attachment = nil, nil, nil
end

local function cancelFovTween()
	if fovTween then fovTween:Cancel() fovTween = nil end
end

--------------------------------------------------------------------------------
-- Landing targeting
-- While flying, the camera aim picks a landable surface: terrain whose material is in
-- LAND_MATERIALS, or any part (or part inside a Model/Folder) tagged LAND_TAG. The result is
-- `landTarget` (nil when nothing landable is in aim), shown as a green disk. The Land action
-- only logs for now; the curve, feasibility check and Approaching state come in later steps.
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
marker.Color = LAND_MARKER_COLOR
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
	targetFilter = {character, marker}
	targetParams.FilterDescendantsInstances = targetFilter
	standParams.FilterDescendantsInstances = targetFilter
end

-- Distance from the root to the surface when the character stands, measured once per character
-- while Grounded (works for any rig). Falls back to a guess until measured.
local function getStandOffset()
	return standOffset or (humanoid.HipHeight + root.Size.Y / 2)
end

local function tryMeasureStandOffset()
	if standOffset or not humanoid or not root or not root.Parent then return end
	if humanoid.Health <= 0 or humanoid.FloorMaterial == Enum.Material.Air then return end
	if math.abs(root.AssemblyLinearVelocity.Y) > 1 then return end
	local hit = workspace:Raycast(root.Position, Vector3.new(0, -20, 0), rayParams)
	if hit then
		standOffset = root.Position.Y - hit.Position.Y
		if LAND_DEBUG then print(string.format("[Land] stand offset measured: %.2f studs", standOffset)) end
	end
end

-- The ground check must reach below the root by more than the standing height, or a tall rig
-- would never register as touching the ground.
local function groundCheckDist()
	return math.max(GROUND_CHECK_DIST, getStandOffset() + 1)
end

local function isPerch(instance)
	while instance and instance ~= workspace do
		if CollectionService:HasTag(instance, LAND_TAG) then return true end
		instance = instance.Parent
	end
	return false
end

local function isLandable(hit)
	if hit.Instance:IsA("Terrain") then
		return LAND_MATERIALS[hit.Material] == true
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
local function findStandingSpot(hit)
	local origin = hit.Position - hit.Normal * 0.1 + Vector3.yAxis * LAND_SPOT_LIFT
	local result = workspace:Raycast(origin, Vector3.new(0, -(LAND_SPOT_LIFT + LAND_SPOT_DROP), 0), standParams)
	if not result then return nil end
	if math.acos(math.clamp(result.Normal.Y, -1, 1)) > LAND_MAX_SLOPE then return nil end
	return result
end

-- One aim ray -> a full target, or nil if it does not lead to a valid landing spot
local function evaluateRay(origin, direction)
	local hit = castTarget(origin, direction * LAND_TARGET_RANGE)
	if not hit or not isLandable(hit) then return nil end
	local spot = findStandingSpot(hit)
	if not spot then return nil end
	return {
		hitPos = hit.Position,
		spot = spot.Position,
		normal = spot.Normal,
		instance = spot.Instance,
		rootPos = spot.Position + Vector3.yAxis * getStandOffset(), -- where the root ends up when standing
	}
end

-- Centre ray first. If it finds nothing landable, aim-snap: rays on two rings around the look
-- vector, and the valid hit closest (in angle) to the look vector wins.
local SNAP_RING_SCALES = {0.5, 1}
local function scanForTarget()
	local origin, look = camera.CFrame.Position, camera.CFrame.LookVector
	local target = evaluateRay(origin, look)
	if target then return target end

	local basis = CFrame.lookAt(Vector3.zero, look, math.abs(look.Y) > 0.99 and Vector3.xAxis or Vector3.yAxis)
	local best, bestAngle
	for _, ringScale in SNAP_RING_SCALES do
		local ringAngle = LAND_SNAP_ANGLE * ringScale
		for i = 0, LAND_SNAP_RAYS - 1 do
			local phi = i / LAND_SNAP_RAYS * 2 * math.pi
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

local function setTarget(target)
	landTarget = target
	if not target then
		marker.Transparency = 1
		return
	end
	local n = target.normal
	local tangent = n:Cross(Vector3.xAxis)
	if tangent.Magnitude < 0.1 then tangent = n:Cross(Vector3.zAxis) end
	marker.CFrame = CFrame.fromMatrix(target.spot + n * 0.15, n, tangent.Unit) -- disk lies on the surface
	marker.Transparency = 0.35
end

local function clearTarget()
	if landTarget then setTarget(nil) end
	nextTargetTime = 0
end

-- Targeting runs in Gliding, and in Takeoff once LAND_MIN_AIR_TIME has passed (perch-to-perch hop)
local function targetingActive()
	if not root or not root.Parent then return false end
	if state == State.Gliding then return true end
	return state == State.Takeoff and stateTime() >= LAND_MIN_AIR_TIME
end

local function updateTarget()
	if not targetingActive() then
		clearTarget()
		return
	end
	local now = os.clock()
	if now < nextTargetTime then return end
	nextTargetTime = now + 1 / LAND_TARGET_HZ
	setTarget(scanForTarget())
end

-- Step 3 stub: the Land press is accepted only where landing will be allowed, and just logs.
function requestLanding()
	local allowed = state == State.Gliding or (state == State.Takeoff and stateTime() >= LAND_MIN_AIR_TIME)
	if not allowed or not landTarget then return end
	if LAND_DEBUG then
		print(string.format("[Land] pressed with a target %.0f studs away (curve not built yet)",
			(landTarget.rootPos - root.Position).Magnitude))
	end
end

--------------------------------------------------------------------------------
-- State machine
-- setState(new) runs the old state's exit, then the new state's enter. Flight setup and teardown
-- are shared by the three flight states: beginFlight() when Takeoff starts, endFlight() whenever
-- the bird leaves the flight states (to Landing, or straight to Grounded on death/respawn).
--------------------------------------------------------------------------------

-- Pitch the bird into its takeoff direction, create the movers, switch to the flight controls
local function beginFlight()
	cancelFovTween()
	lockedLook = nil
	loopCooldownUntil = 0
	humanoid.PlatformStand = true
	unbindTakeoff()
	bindFlightActions()

	-- Takeoff direction: the camera heading, pitched upward so the bird climbs during Takeoff.
	-- When the camera looks almost straight down its look vector has no usable heading, but its up
	-- vector points the way the camera is "facing".
	local look = camera.CFrame.LookVector
	local flat = horizontal(look)
	if flat.Magnitude < 0.3 and look.Y < 0 then
		flat = horizontal(camera.CFrame.UpVector)
	end
	if flat.Magnitude < 0.01 then flat = Vector3.new(0, 0, -1) end
	takeoffFlat = flat.Unit
	birdHeading = takeoffFlat

	currentDir = look
	if currentDir.Y < TAKEOFF_PITCH then
		currentDir = takeoffFlat + Vector3.new(0, TAKEOFF_PITCH, 0)
	end
	currentDir = currentDir.Unit
	orient = CFrame.lookAt(Vector3.zero, currentDir)
	speed = TAKEOFF_START_SPEED
	bank = 0

	createMovers()
end

local function endFlight()
	destroyMovers()
	unbindFlightActions()
	clearTarget()

	-- Ease the FOV back instead of snapping (e.g. when landing while boosting)
	cancelFovTween()
	fovTween = TweenService:Create(
		camera,
		TweenInfo.new(FOV_RETURN_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{FieldOfView = NORMAL_FOV}
	)
	fovTween:Play()
end

local function touchingGround()
	return workspace:Raycast(root.Position, Vector3.new(0, -groundCheckDist(), 0), rayParams) ~= nil
end

-- One frame of flight, shared by Takeoff, Gliding and Looping
local function flightUpdate(dt)
	if not root or not root.Parent then
		setState(State.Grounded)
		return
	end

	-- Land when touching the ground (not during Takeoff, which has to climb away from it)
	if state ~= State.Takeoff and touchingGround() then
		setState(State.Landing)
		return
	end

	updateTarget()

	local braking = inputState.brake
	local boosting = inputState.boost and not braking

	local yawRate = updateAttitude(dt, getTargetDir())
	updateSpeed(dt, braking, boosting)

	linearVelocity.VectorVelocity = currentDir * speed

	-- Bank into turns for a nicer look
	local targetBank = math.clamp(yawRate * BANK_PER_TURN_RATE, -MAX_BANK, MAX_BANK)
	bank += (targetBank - bank) * (1 - math.exp(-6 * dt))
	alignOrientation.CFrame = orient * CFrame.Angles(0, 0, bank)

	-- Boost FOV effect
	local targetFov = boosting and BOOST_FOV or NORMAL_FOV
	camera.FieldOfView += (targetFov - camera.FieldOfView) * (1 - math.exp(-5 * dt))
end

states[State.Grounded] = {
	update = tryMeasureStandOffset,
	enter = function()
		if humanoid then humanoid.PlatformStand = false end
		if humanoid and humanoid.Health > 0 then bindTakeoff() end
	end,
}

states[State.Takeoff] = {
	enter = beginFlight,
	update = function(dt)
		if stateTime() > TAKEOFF_GRACE then
			setState(State.Gliding)
		end
		flightUpdate(dt) -- runs whichever flight state we are in now
	end,
}

states[State.Gliding] = {
	update = flightUpdate,
}

states[State.Looping] = {
	enter = function()
		loopStartHeading = birdHeading
	end,
	update = flightUpdate,
}

-- Landing: stand upright, keep some forward speed and slide to a stop, then Grounded.
-- The takeoff control is available again right away, so F during the skid takes off.
states[State.Landing] = {
	enter = function()
		local flat = horizontal(currentDir)
		-- Horizontal part of the flight velocity: steeper dives skid less forward
		skidVelocity = flat * speed * SKID_SPEED_FACTOR
		if flat.Magnitude < 0.01 then flat = Vector3.new(0, 0, -1) end
		root.AssemblyLinearVelocity = skidVelocity
		root.AssemblyAngularVelocity = Vector3.zero
		root.CFrame = CFrame.lookAt(root.Position, root.Position + flat.Unit)

		humanoid.PlatformStand = false
		if humanoid.Health > 0 then bindTakeoff() end
	end,
	update = function()
		local t = stateTime() / SKID_TIME
		if skidVelocity.Magnitude <= 0.5 or t >= 1 or not root or not root.Parent then
			setState(State.Grounded)
			return
		end
		local fade = (1 - t) ^ 2
		local vel = root.AssemblyLinearVelocity
		root.AssemblyLinearVelocity = Vector3.new(skidVelocity.X * fade, vel.Y, skidVelocity.Z * fade)
	end,
}

function setState(newState)
	if newState == state then return end
	local oldState = state

	local exit = states[oldState].exit
	if exit then exit(newState) end
	if IN_FLIGHT[oldState] and not IN_FLIGHT[newState] then
		endFlight()
	end

	state = newState
	stateEnteredAt = os.clock()

	local enter = states[newState].enter
	if enter then enter(oldState) end
end

function requestTakeoff()
	if state ~= State.Grounded and state ~= State.Landing then return end
	if not humanoid or humanoid.Health <= 0 then return end
	setState(State.Takeoff)
end

RunService.RenderStepped:Connect(function(dt)
	local update = states[state].update
	if update then update(dt) end
end)

--------------------------------------------------------------------------------
-- HUD
--------------------------------------------------------------------------------

-- Flight HUD: plain orange text in the bottom left, shown in every state except Grounded.
-- Add/remove entries in HUD_LINES to change what's shown; they stack top to bottom.
local HUD_COLOR = Color3.fromRGB(255, 140, 60)
local HUD_LINE_HEIGHT = 38 -- vertical spacing between lines

local gui = Instance.new("ScreenGui")
gui.Name = "FlightSpeedUI"
gui.ResetOnSpawn = false
gui.Enabled = false
gui.Parent = player:WaitForChild("PlayerGui")

local hud = Instance.new("Frame")
hud.AnchorPoint = Vector2.new(0, 1)
hud.Position = UDim2.new(0, 30, 1, -30)
hud.BackgroundTransparency = 1
hud.Parent = gui

-- Each entry: a function that returns the text for that line, called every frame while shown
local HUD_LINES = {
	function()
		return string.format("speed: %d", math.floor(root.AssemblyLinearVelocity.Magnitude + 0.5))
	end,
	function()
		-- Height above sea level (negative below it)
		return string.format("height: %d", math.floor(root.Position.Y - SEA_LEVEL + 0.5))
	end,
	function()
		if not landTarget then return "target: -" end
		return string.format("target: %d", math.floor((landTarget.rootPos - root.Position).Magnitude + 0.5))
	end,
	-- Debug: uncomment to show the current state
	function()
		return "state: " .. state
	end,
}

local hudLabels = {}
for i, getText in HUD_LINES do
	local textLabel = Instance.new("TextLabel")
	textLabel.BackgroundTransparency = 1
	textLabel.Position = UDim2.fromOffset(0, (i - 1) * HUD_LINE_HEIGHT)
	textLabel.Size = UDim2.new(1, 0, 0, 34)
	textLabel.Font = Enum.Font.GothamBold
	textLabel.TextSize = 28
	textLabel.TextColor3 = HUD_COLOR
	textLabel.TextXAlignment = Enum.TextXAlignment.Left
	textLabel.Text = ""
	textLabel.Parent = hud
	table.insert(hudLabels, textLabel)
end

hud.Size = UDim2.fromOffset(280, #HUD_LINES * HUD_LINE_HEIGHT)

RunService.RenderStepped:Connect(function()
	local active = state ~= State.Grounded and root ~= nil and root.Parent ~= nil
	gui.Enabled = active
	if not active then return end

	for i, getText in HUD_LINES do
		hudLabels[i].Text = getText()
	end
end)

--------------------------------------------------------------------------------
-- Character lifecycle
--------------------------------------------------------------------------------

local function onCharacterAdded(character)
	setState(State.Grounded) -- cleans up whatever state the old character was in
	humanoid = character:WaitForChild("Humanoid")
	root = character:WaitForChild("HumanoidRootPart")
	rayParams.FilterDescendantsInstances = {character}
	setRayFilters(character)
	standOffset = nil -- re-measured for the new character
	clearTarget()
	humanoid.Died:Connect(function()
		unbindTakeoff()
		setState(State.Grounded)
	end)
	if humanoid.Health > 0 then bindTakeoff() end
end

player.CharacterAdded:Connect(onCharacterAdded)
if player.Character then onCharacterAdded(player.Character) end
+