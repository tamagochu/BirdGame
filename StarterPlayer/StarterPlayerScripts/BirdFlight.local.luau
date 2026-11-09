--!nolint LocalShadow
-- BirdFlight (LocalScript)
-- Press F to take off. The bird steers toward where the camera looks.
-- While flying, aim at a landable surface (green disk) and press F again to land there.
-- On the ground, F with a green disk in aim hops straight to it instead of taking off.
--
-- The bird is always in exactly one state:
--   Grounded -> Takeoff -> Gliding <-> Looping
--                             |
--                             +-> Approaching -> Landing -> Grounded
-- Each state has enter / exit / update hooks (see the state machine section). Anything that
-- depends on the phase of flight checks `state`, not scattered flags and timers.
--
-- Sections: services, tuning, state, input, math helpers, steering, speed, flight objects,
--           landing targeting, landing curve, state machine, HUD, character lifecycle.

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
local BANK_RESPONSE = 6              -- how quickly the bank follows the turn

-- Camera
local NORMAL_FOV = 70
local BOOST_FOV = 75
local FOV_RETURN_TIME = 0.8   -- seconds for the FOV to ease back to normal after landing
local FOV_RESPONSE = 5        -- how quickly the FOV follows boost while flying

-- Takeoff and landing
local GROUND_CHECK_DIST = 4   -- how far below the bird counts as "ground" (raise if it doesn't land, lower if it lands too early)
local TAKEOFF_GRACE = 1.5     -- length of the Takeoff state in seconds: no landing check and no loops until it ends (must cover the slow climb)
local TAKEOFF_PITCH = 0.5     -- minimum upward pitch of the takeoff direction
local TAKEOFF_FORWARD_TIME = 1.0 -- seconds into Takeoff during which the camera can't pull the bird below the horizon (keep below TAKEOFF_GRACE)
local TAKEOFF_START_SPEED = 8 -- speed right when pressing F
local TAKEOFF_RAMP_TIME = 0.5 -- seconds to accelerate from the start speed up to cruise speed (keep below TAKEOFF_GRACE)
local SKID_TIME = 0.6         -- length of the Landing state: seconds the bird slides after landing
local SKID_SPEED_FACTOR = 0.5 -- fraction of landing speed kept as skid speed (raise for a longer skid)
local APPROACH_SKID_SPEED_FACTOR = 1 -- same, after a targeted landing (1 = no sudden change of speed at touchdown)

-- Landing targeting (aim at a landable surface)
local LAND_TAG = "Perch"             -- CollectionService tag for landable parts (a Part, or a Model/Folder holding parts)
local LAND_MATERIALS = {             -- terrain materials that count as landable
	[Enum.Material.Grass] = true,
	[Enum.Material.Mud] = true,
	[Enum.Material.Sand] = true,
	[Enum.Material.Ground] = true,
	[Enum.Material.Rock] = true,
	[Enum.Material.Snow] = true,
}
local LAND_TARGET_RANGE = 50      -- max aim distance in studs
local LAND_MAX_SLOPE = math.rad(35)  -- max surface tilt from flat
local LAND_SNAP_ANGLE = math.rad(12) -- aim-snap cone half-angle around the camera look vector
local LAND_SNAP_RAYS = 8             -- extra rays per snap ring (two rings: half angle and full angle)
local LAND_TARGET_HZ = 20            -- how often the targeting raycasts run
local LAND_MIN_AIR_TIME = 0.3        -- Land is ignored (and no marker shown) this long after takeoff starts
local LAND_SPOT_LIFT = 3             -- the standing-spot ray starts this far above the aimed point...
local LAND_SPOT_DROP = 30            -- ...and looks this far below it
local LAND_MARKER_COLOR = Color3.fromRGB(90, 220, 110)        -- the bird can reach this spot
local LAND_MARKER_BLOCKED_COLOR = Color3.fromRGB(230, 80, 70) -- landable surface, but no valid approach curve
local LAND_DEBUG = true              -- prints (stand offset, Land presses); set to false when done testing

-- Landing approach (the bezier curve flown after pressing Land)
-- The curve is a cubic bezier: P0 = bird, P1 = P0 + current heading, P2 = P3 - final approach direction,
-- P3 = where the root ends up when standing. P1/P2 handle lengths are fractions of the distance.
local LAND_START_HANDLE = 0.4        -- length of the P0->P1 handle (keeps the bird flying the way it already points)
local LAND_END_HANDLE = 0.7          -- length of the P2->P3 handle (longer = longer, flatter final approach)
local LAND_APPROACH_PITCH = math.rad(15) -- descent angle of the final approach into the spot
local LAND_MIN_DISTANCE = 20         -- targets closer than this (root to standing spot) can't be landed on
local LAND_FRONT_ANGLE = math.rad(70)  -- a target within this angle of the nose counts as "in front"...
local LAND_FRONT_MIN_DISTANCE = 3      -- ...and can be landed on from this close, instead of LAND_MIN_DISTANCE...
local LAND_FRONT_RANGE = 30            -- ...and within this distance it also skips the LAND_MAX_TURN_RATE check
local LAND_HOP_PITCH = math.rad(50)    -- how steeply the bird leaves the ground when hopping to a target
local LAND_MAX_TURN_ANGLE = math.rad(100) -- targets more than this away from the nose direction are rejected (too far behind)
local LAND_MAX_TURN_RATE = math.rad(140)  -- curve is rejected if it would turn the bird faster than this (rad/s) at the current speed
local LAND_PLAN_SAMPLES = 24         -- segments used for arc length, curvature and obstacle checks
local LAND_MIN_APPROACH_SPEED = 22   -- a bird slower than this (braking, hopping) speeds up to it early in the approach
local LAND_SPEED_UP_END = 0.4        -- fraction of the curve over which that speed-up happens
local LAND_TOUCHDOWN_SPEED = 10      -- speed at the end of the curve (the slowdown is spread over the whole curve)
local LAND_FLARE_START = 0.6         -- fraction of the curve where the nose starts lifting (flare)...
local LAND_FLARE_PITCH = LAND_APPROACH_PITCH -- ...up to this much extra nose-up (equal to the descent angle = nose level at touchdown)
local LAND_TURN_SMOOTHING = 6        -- how quickly the bird's attitude follows the curve tangent
local LAND_BANK_LOOKAHEAD = 0.25     -- seconds ahead on the curve used to measure the turn for banking
local LAND_BANK_FADE_START = 0.7     -- fraction of the curve where the wings start leveling for touchdown
local LAND_GROUND_CHECK_START = 0.85 -- fraction of the curve after which touching the ground ends the approach early
local LAND_TOUCHDOWN_MARGIN = 0.3    -- that counts as touching when the root is within this of its standing height
local LAND_PATH_STIFFNESS = 6        -- how hard the bird is pulled back onto the curve if physics nudges it off
local LAND_MAX_PATH_ERROR = 12       -- if the bird ends up this far from the curve (hit something), the approach is cancelled

-- Perch edge guard (a bird standing on a Perch-tagged surface can't walk, jump or skid off it)
local PERCH_STAND_MARGIN = 0.6 -- the root within this of its standing height counts as standing on the surface below it
local PERCH_EDGE_MARGIN = 0.75 -- how far ahead of the root the guard looks for the edge (studs)
local PERCH_MAX_DROP = 2       -- a step down of up to this is allowed; anything deeper counts as falling off

local SEA_LEVEL = 0          -- world Y that counts as height 0 on the HUD (set to your water level's Y)

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local State = {
	Grounded = "Grounded",
	Takeoff = "Takeoff",
	Gliding = "Gliding",
	Looping = "Looping",
	Approaching = "Approaching",
	Landing = "Landing",
}
local IN_FLIGHT = {[State.Takeoff] = true, [State.Gliding] = true, [State.Looping] = true, [State.Approaching] = true}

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

local function hasRoot()
	return root ~= nil and root.Parent ~= nil
end

local orient = CFrame.identity               -- the bird's full 3D attitude (rotation only)
local currentDir = Vector3.new(0, 0, -1)     -- orient.LookVector
local speed = 0
local bank = 0
local takeoffFlat = Vector3.new(0, 0, -1)    -- horizontal heading chosen at takeoff
local birdHeading = Vector3.new(0, 0, -1)    -- last reliable horizontal heading of the nose
local lockedLook                             -- heading kept while free-look is held
local loopStartHeading = Vector3.new(0, 0, -1)
local loopCooldownUntil = 0
local landTarget                           -- current landing target {hitPos, spot, normal, rootPos, plan}, or nil
local standOffset                          -- measured distance from the root to the surface when standing (nil until measured)
local nextTargetTime = 0
local skidVelocity = Vector3.zero            -- horizontal velocity the Landing state fades out
local approachPlan                           -- the bezier curve being flown during Approaching
local approachDist = 0                       -- distance travelled along that curve
local perchHeight                            -- surface height of the Perch being stood on, or nil when not perched
local perchSafePos                           -- last root position that was safely on that Perch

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

-- Runs onPress when the button goes down. Always sinks the input, which also keeps gamepad A from jumping.
local function pressHandler(onPress)
	return function(_, actionState)
		if actionState == Enum.UserInputState.Begin then
			onPress()
		end
		return Enum.ContextActionResult.Sink
	end
end

local function configureButton(name, title, position)
	ContextActionService:SetTitle(name, title)
	ContextActionService:SetPosition(name, position)
end

local function releaseHeldInputs()
	inputState.boost, inputState.brake, inputState.freeLook = false, false, false
end

local function unbindTakeoff()
	ContextActionService:UnbindAction(TAKEOFF_ACTION)
end

local function bindTakeoff()
	ContextActionService:BindActionAtPriority(TAKEOFF_ACTION, pressHandler(requestTakeoff), true, ACTION_PRIORITY,
		TOGGLE_KEY, Enum.KeyCode.ButtonA)
	configureButton(TAKEOFF_ACTION, "Fly", TAKEOFF_BUTTON_POS)
end

local function unbindFlightActions()
	ContextActionService:UnbindAction(LAND_ACTION)
	ContextActionService:UnbindAction(BOOST_ACTION)
	ContextActionService:UnbindAction(BRAKE_ACTION)
	ContextActionService:UnbindAction(FREELOOK_ACTION)
	releaseHeldInputs()
end

local function bindFlightActions()
	releaseHeldInputs()
	ContextActionService:BindActionAtPriority(BOOST_ACTION, holdHandler("boost"), true, ACTION_PRIORITY,
		Enum.KeyCode.LeftShift, Enum.KeyCode.W, Enum.KeyCode.ButtonR2)
	ContextActionService:BindActionAtPriority(BRAKE_ACTION, holdHandler("brake"), true, ACTION_PRIORITY,
		Enum.KeyCode.LeftControl, Enum.KeyCode.ButtonL2)
	ContextActionService:BindActionAtPriority(FREELOOK_ACTION, holdHandler("freeLook"), true, ACTION_PRIORITY,
		FREELOOK_KEY, Enum.KeyCode.ButtonR3)
	-- Land uses the same keys as takeoff (which is unbound while flying). requestLanding decides whether
	-- the press does anything (pressing it again during the approach cancels it).
	ContextActionService:BindActionAtPriority(LAND_ACTION, pressHandler(requestLanding), true, ACTION_PRIORITY,
		TOGGLE_KEY, Enum.KeyCode.ButtonA)

	configureButton(BOOST_ACTION, "Boost", BOOST_BUTTON_POS)
	configureButton(BRAKE_ACTION, "Brake", BRAKE_BUTTON_POS)
	configureButton(FREELOOK_ACTION, "Look", FREELOOK_BUTTON_POS)
	configureButton(LAND_ACTION, "Land", LAND_BUTTON_POS)
end

--------------------------------------------------------------------------------
-- Math helpers
--------------------------------------------------------------------------------

local function clamp01(x)
	return math.clamp(x, 0, 1)
end

local function lerp(a, b, t)
	return a + (b - a) * t
end

local function smoothstep(a, b, x)
	local t = clamp01((x - a) / (b - a))
	return t * t * (3 - 2 * t)
end

-- Frame-rate independent smoothing: the fraction of the remaining gap to close this frame
local function damp(response, dt)
	return 1 - math.exp(-response * dt)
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
	if looping then
		-- A target far below the nose is reached by pulling through, not pushing over
		if pitchErrBird < -LOOP_PULL_THRESHOLD then
			pitchErrBird += 2 * math.pi
		end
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
	local rollStep = rollErr * damp(LEVEL_RESPONSE, dt) * levelWeight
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
		speed = lerp(speed, BRAKE_MIN_SPEED, damp(BRAKE_ACCEL, dt))
	elseif state == State.Takeoff and stateTime() < TAKEOFF_RAMP_TIME then
		-- Takeoff: start slowly and accelerate (quadratic ease-in) up to cruise speed
		local alpha = stateTime() / TAKEOFF_RAMP_TIME
		speed = lerp(TAKEOFF_START_SPEED, CRUISE_SPEED, alpha * alpha)
	else
		local targetSpeed = boosting and BOOST_SPEED or CRUISE_SPEED

		-- Thrust: ease up toward cruise/boost speed (never pushes you above it)
		if speed < targetSpeed then
			speed = lerp(speed, targetSpeed, damp(ACCEL, dt))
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
	rayParams.FilterDescendantsInstances = {character}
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
	if standOffset or not humanoid or not hasRoot() then return end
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

--------------------------------------------------------------------------------
-- Landing curve
-- A cubic bezier from the bird to the standing spot. Both ends are tangent-continuous:
--   * it leaves along the bird's current heading (P1 is straight ahead of the bird)
--   * it arrives on a shallow descent (LAND_APPROACH_PITCH) pointing the way the bird travels over
--     the ground, so the last stretch is a smooth glide-in instead of a dive
-- The curve is sampled into an arc-length table so the bird can move along it at a given speed.
-- buildLandingPlan returns nil when the curve is not flyable: target too close, too far behind the
-- bird, a turn tighter than LAND_MAX_TURN_RATE at the current speed, or the path is blocked.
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
	while i < LAND_PLAN_SAMPLES and cum[i + 1] < s do i += 1 end
	local segLen = cum[i + 1] - cum[i]
	local f = segLen > 1e-6 and (s - cum[i]) / segLen or 0
	local t = (i - 1 + f) / LAND_PLAN_SAMPLES
	return bezierPoint(plan, t), bezierTangent(plan, t)
end

-- A hop leaves the ground angled up and toward the target, whichever way the bird is facing
local function hopStartDir(offset)
	local flat = horizontal(offset)
	if flat.Magnitude < 1 then flat = horizontal(root.CFrame.LookVector) end
	return flat.Unit * math.cos(LAND_HOP_PITCH) + Vector3.yAxis * math.sin(LAND_HOP_PITCH)
end

local function buildLandingPlan(target)
	if not hasRoot() then return nil end
	local p0, p3 = root.Position, target.rootPos
	local offset = p3 - p0
	local dist = offset.Magnitude

	-- Not flying = a hop: it starts from standing, so the bird's flight direction and speed don't apply
	local isHop = not IN_FLIGHT[state]
	local startDir = isHop and hopStartDir(offset) or currentDir
	local startSpeed = isHop and TAKEOFF_START_SPEED or speed

	local inFront = startDir:Dot(offset.Unit) >= math.cos(LAND_FRONT_ANGLE)
	if dist < ((isHop or inFront) and LAND_FRONT_MIN_DISTANCE or LAND_MIN_DISTANCE) then return nil end
	if not isHop and startDir:Dot(offset.Unit) < math.cos(LAND_MAX_TURN_ANGLE) then return nil end
	local checkTurnRate = not isHop and not (inFront and dist < LAND_FRONT_RANGE)

	-- Final approach: travel over the ground in the direction from the bird toward the spot, descending
	-- gently. (Straight above the spot there is no such direction, so fall back to the bird's heading.)
	local flat = horizontal(offset)
	if flat.Magnitude < 1 then flat = horizontal(startDir) end
	if flat.Magnitude < 0.01 then flat = birdHeading end
	flat = flat.Unit
	local finalDir = flat * math.cos(LAND_APPROACH_PITCH) - Vector3.yAxis * math.sin(LAND_APPROACH_PITCH)

	local plan = {
		p0 = p0,
		p1 = p0 + startDir * dist * LAND_START_HANDLE,
		p2 = p3 - finalDir * dist * LAND_END_HANDLE,
		p3 = p3,
		finalDir = finalDir,
		startDir = startDir,
		entrySpeed = startSpeed,
		cum = {0}, -- cum[i + 1] = arc length at t = i / LAND_PLAN_SAMPLES
		total = 0,
	}

	-- Sample the curve: arc length table, obstacle check, and turn-rate check
	local planSpeed = math.max(speed, LAND_MIN_APPROACH_SPEED)
	local prevPos, prevTan = p0, bezierTangent(plan, 0)
	for i = 1, LAND_PLAN_SAMPLES do
		local t = i / LAND_PLAN_SAMPLES
		local pos, tan = bezierPoint(plan, t), bezierTangent(plan, t)
		local step = pos - prevPos
		local segLen = step.Magnitude
		if segLen > 1e-3 then
			-- Anything solid between two samples blocks the path (the bird's own character is filtered out)
			if workspace:Raycast(prevPos, step, rayParams) then return nil end
			local turnRate = math.acos(math.clamp(prevTan:Dot(tan), -1, 1)) / segLen * planSpeed
			if checkTurnRate and turnRate > LAND_MAX_TURN_RATE then return nil end
		end
		plan.total += segLen
		plan.cum[i + 1] = plan.total
		prevPos, prevTan = pos, tan
	end
	return plan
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
	marker.Color = target.plan and LAND_MARKER_COLOR or LAND_MARKER_BLOCKED_COLOR
	marker.Transparency = 0.35
end

local function clearTarget()
	if landTarget then setTarget(nil) end
	nextTargetTime = 0
end

-- Targeting runs on the ground (hops), in Gliding, and in Takeoff once LAND_MIN_AIR_TIME has passed
local function targetingActive()
	if not hasRoot() or not humanoid or humanoid.Health <= 0 then return false end
	if state == State.Gliding or state == State.Grounded or state == State.Landing then return true end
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
	local target = scanForTarget()
	if target then
		target.plan = buildLandingPlan(target) -- nil = red marker, Land does nothing
	end
	setTarget(target)
end

-- Land pressed: start the approach if there is a reachable target in aim; pressing again during the
-- approach cancels it and returns to Gliding.
function requestLanding()
	if state == State.Approaching then
		setState(State.Gliding)
		return
	end
	if not targetingActive() or not landTarget then return end

	-- Re-plan from where the bird is right now (the cached plan is up to 1/LAND_TARGET_HZ old)
	local plan = buildLandingPlan(landTarget)
	if not plan then
		if LAND_DEBUG then print("[Land] pressed, but no valid approach curve to this target") end
		return
	end
	if LAND_DEBUG then
		print(string.format("[Land] approach started: %.0f studs of curve to a spot %.0f studs away",
			plan.total, (landTarget.rootPos - root.Position).Magnitude))
	end
	approachPlan = plan
	setState(State.Approaching)
end

--------------------------------------------------------------------------------
-- State machine
-- setState(new) runs the old state's exit, then the new state's enter. Flight setup and teardown
-- are shared by the flight states (Takeoff, Gliding, Looping, Approaching): beginFlight() when
-- Takeoff starts, endFlight() whenever the bird leaves them (to Landing, or straight to Grounded on
-- death/respawn).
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
	perchHeight, perchSafePos = nil, nil

	-- Ease the FOV back instead of snapping (e.g. when landing while boosting)
	cancelFovTween()
	fovTween = TweenService:Create(
		camera,
		TweenInfo.new(FOV_RETURN_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{FieldOfView = NORMAL_FOV}
	)
	fovTween:Play()
end

local function groundWithin(distance)
	return workspace:Raycast(root.Position, Vector3.new(0, -distance, 0), rayParams) ~= nil
end

-- Bank toward targetBank and point the bird along orient
local function applyBankedAttitude(dt, targetBank)
	bank = lerp(bank, targetBank, damp(BANK_RESPONSE, dt))
	alignOrientation.CFrame = orient * CFrame.Angles(0, 0, bank)
end

local function bankForYawRate(yawRate)
	return math.clamp(yawRate * BANK_PER_TURN_RATE, -MAX_BANK, MAX_BANK)
end

local function easeFov(dt, targetFov)
	camera.FieldOfView = lerp(camera.FieldOfView, targetFov, damp(FOV_RESPONSE, dt))
end

-- One frame of flight, shared by Takeoff, Gliding and Looping
local function flightUpdate(dt)
	if not hasRoot() then
		setState(State.Grounded)
		return
	end

	-- Land when touching the ground (not during Takeoff, which has to climb away from it)
	if state ~= State.Takeoff and groundWithin(groundCheckDist()) then
		setState(State.Landing)
		return
	end

	updateTarget()

	local braking = inputState.brake
	local boosting = inputState.boost and not braking

	local yawRate = updateAttitude(dt, getTargetDir())
	updateSpeed(dt, braking, boosting)

	linearVelocity.VectorVelocity = currentDir * speed
	applyBankedAttitude(dt, bankForYawRate(yawRate))
	easeFov(dt, boosting and BOOST_FOV or NORMAL_FOV)
end

-- Target speed at this point of the approach. Starts exactly at the speed the bird came in with and
-- ends exactly at LAND_TOUCHDOWN_SPEED, with no sudden change at either end. A bird that came in slow
-- first picks up to LAND_MIN_APPROACH_SPEED, so a landing from a brake or a hop doesn't crawl.
local function approachSpeedAt(plan, progress)
	local entry = plan.entrySpeed
	local base = lerp(entry, math.max(entry, LAND_MIN_APPROACH_SPEED), smoothstep(0, LAND_SPEED_UP_END, progress))
	return lerp(base, LAND_TOUCHDOWN_SPEED, smoothstep(0, 1, progress))
end

-- Yaw rate of the curve just ahead of the bird. Measured on the curve (not between frames), so a
-- frame-time spike can't kick the bank.
local function approachYawRate(plan, tangent)
	local _, ahead = samplePlan(plan, approachDist + speed * LAND_BANK_LOOKAHEAD)
	local flatNow, flatAhead = horizontal(tangent), horizontal(ahead)
	if flatNow.Magnitude < 0.1 or flatAhead.Magnitude < 0.1 then return 0 end
	return signedYawAngle(flatNow.Unit, flatAhead.Unit) / LAND_BANK_LOOKAHEAD
end

local function approachUpdate(dt)
	local plan = approachPlan
	if not hasRoot() then
		setState(State.Grounded)
		return
	end

	local progress = clamp01(approachDist / plan.total)
	local nearSurface = progress > LAND_GROUND_CHECK_START and groundWithin(getStandOffset() + LAND_TOUCHDOWN_MARGIN)
	if approachDist >= plan.total or nearSurface then
		setState(State.Landing)
		return
	end

	speed = approachSpeedAt(plan, progress)
	approachDist += speed * dt

	-- Follow the curve; the correction term pulls the bird back if physics nudges it off
	local pos, tangent = samplePlan(plan, approachDist)
	local pathError = pos - root.Position
	if pathError.Magnitude > LAND_MAX_PATH_ERROR then
		setState(State.Gliding) -- hit something: give control back
		return
	end
	linearVelocity.VectorVelocity = tangent * speed + pathError * LAND_PATH_STIFFNESS

	-- Face along the curve (flare: nose lifts at the end). Straight up/down has no roll reference,
	-- so use the heading as the up hint there.
	local upHint = math.abs(tangent.Y) > 0.99 and birdHeading or Vector3.yAxis
	local flare = smoothstep(LAND_FLARE_START, 1, progress) * LAND_FLARE_PITCH
	local targetOrient = CFrame.lookAt(Vector3.zero, tangent, upHint) * CFrame.Angles(flare, 0, 0)
	orient = orient:Lerp(targetOrient, damp(LAND_TURN_SMOOTHING, dt))
	currentDir = orient.LookVector
	local lookFlat = horizontal(currentDir)
	if lookFlat.Magnitude > 0.15 then birdHeading = lookFlat.Unit end

	-- Bank into the curve, wings level again for touchdown
	local wingsLevel = smoothstep(LAND_BANK_FADE_START, 1, progress)
	applyBankedAttitude(dt, bankForYawRate(approachYawRate(plan, tangent)) * (1 - wingsLevel))
	easeFov(dt, NORMAL_FOV)
end

-- Stops a bird standing on a Perch from going over its edge. Stepping onto other ground at about the
-- same height is still allowed; only a real drop is blocked. Returns true if the bird had to be stopped.
local function guardPerchEdge()
	if not hasRoot() or not humanoid or humanoid.Health <= 0 then return false end
	local pos = root.Position
	local rootHeight = getStandOffset()

	-- Keeps the last answer while nothing is close below, so jumping on a Perch stays guarded
	local under = castTarget(pos, Vector3.new(0, -(rootHeight + PERCH_STAND_MARGIN), 0))
	if under then
		if isPerch(under.Instance) then
			if not perchHeight then perchSafePos = pos end
			perchHeight = pos.Y - rootHeight
		else
			perchHeight = nil
		end
	end
	if not perchHeight then return false end

	local velocity = root.AssemblyLinearVelocity
	local flatVelocity = horizontal(velocity)
	local probe = pos
	if flatVelocity.Magnitude > 0.5 then
		probe += flatVelocity.Unit * PERCH_EDGE_MARGIN
	end
	if workspace:Raycast(probe, Vector3.new(0, -(probe.Y - perchHeight + PERCH_MAX_DROP), 0), standParams) then
		perchSafePos = pos
		return false
	end

	root.CFrame += Vector3.new(perchSafePos.X - pos.X, 0, perchSafePos.Z - pos.Z)
	root.AssemblyLinearVelocity = Vector3.new(0, velocity.Y, 0)
	return true
end

states[State.Grounded] = {
	update = function()
		tryMeasureStandOffset()
		updateTarget()
		guardPerchEdge()
	end,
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

-- Approaching: the bird follows the bezier curve in approachPlan down to the landing spot. Steering,
-- boost, brake and free-look are ignored; pressing Land again cancels (back to Gliding, from the
-- attitude and speed the approach left it in). The bird slows down over the whole curve and the nose
-- flares up at the end. At the end of the curve -> Landing (the usual skid). The marker stays on the
-- landing spot until then.
states[State.Approaching] = {
	enter = function()
		approachDist = 0
		lockedLook = nil
	end,
	exit = function()
		approachPlan = nil
	end,
	update = approachUpdate,
}

-- Landing: stand upright, keep some forward speed and slide to a stop, then Grounded.
-- The takeoff control is available again right away, so F during the skid takes off.
states[State.Landing] = {
	enter = function(oldState)
		local flat = horizontal(currentDir)
		-- Horizontal part of the flight velocity: steeper dives skid less forward
		local speedKept = oldState == State.Approaching and APPROACH_SKID_SPEED_FACTOR or SKID_SPEED_FACTOR
		skidVelocity = flat * speed * speedKept
		if flat.Magnitude < 0.01 then flat = Vector3.new(0, 0, -1) end
		root.AssemblyLinearVelocity = skidVelocity
		root.AssemblyAngularVelocity = Vector3.zero
		root.CFrame = CFrame.lookAt(root.Position, root.Position + flat.Unit)

		humanoid.PlatformStand = false
		if humanoid.Health > 0 then bindTakeoff() end
	end,
	update = function()
		updateTarget()
		if guardPerchEdge() then skidVelocity = Vector3.zero end -- ends the skid at the edge
		local t = stateTime() / SKID_TIME
		if skidVelocity.Magnitude <= 0.5 or t >= 1 or not hasRoot() then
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
	if exit then exit() end
	if IN_FLIGHT[oldState] and not IN_FLIGHT[newState] then
		endFlight()
	end

	state = newState
	stateEnteredAt = os.clock()

	local enter = states[newState].enter
	if enter then enter(oldState) end
end

-- F on the ground: hop to the target in aim if it is reachable, otherwise a normal takeoff
function requestTakeoff()
	if state ~= State.Grounded and state ~= State.Landing then return end
	if not humanoid or humanoid.Health <= 0 then return end

	local hopPlan = landTarget and buildLandingPlan(landTarget)
	setState(State.Takeoff) -- sets up the movers and flight controls either way
	if hopPlan then
		currentDir = hopPlan.startDir
		orient = CFrame.lookAt(Vector3.zero, currentDir)
		birdHeading = horizontal(currentDir).Unit
		approachPlan = hopPlan
		setState(State.Approaching)
	end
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
	-- Debug: shows the current state (comment out to hide)
	function()
		return "state: " .. state
	end,
}

local hudLabels = {}
for i = 1, #HUD_LINES do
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
	local active = state ~= State.Grounded and hasRoot()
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
	setRayFilters(character)
	standOffset = nil -- re-measured for the new character
	perchHeight, perchSafePos = nil, nil
	humanoid.Died:Connect(function()
		unbindTakeoff()
		setState(State.Grounded)
	end)
	if humanoid.Health > 0 then bindTakeoff() end
end

player.CharacterAdded:Connect(onCharacterAdded)
if player.Character then onCharacterAdded(player.Character) end