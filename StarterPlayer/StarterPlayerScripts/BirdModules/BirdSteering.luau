-- BirdSteering: where the bird points (attitude, loops) and how fast it flies.
local Tuning = require(script.Parent:WaitForChild("BirdTuning"))
local Bird = require(script.Parent:WaitForChild("BirdState"))
local BirdMath = require(script.Parent:WaitForChild("BirdMath"))
local BirdInput = require(script.Parent:WaitForChild("BirdInput"))

local State = Bird.State
local clamp01, lerp, damp = BirdMath.clamp01, BirdMath.lerp, BirdMath.damp
local horizontal, signedYawAngle, elevation = BirdMath.horizontal, BirdMath.signedYawAngle, BirdMath.elevation
local inputState, getSwingInput, getMoveVector = BirdInput.inputState, BirdInput.getSwingInput, BirdInput.getMoveVector

local camera = workspace.CurrentCamera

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

	if Bird.state == State.Gliding then
		if targetHeading and os.clock() >= Bird.loopCooldownUntil then
			local headingDiff = math.abs(signedYawAngle(Bird.birdHeading, targetHeading))
			local elevDiff = math.abs(elevation(targetDir) - elevation(look0))
			if headingDiff > Tuning.LOOP_HEADING_ANGLE and elevDiff > Tuning.LOOP_ELEVATION_ANGLE then
				Bird.setState(State.Looping)
			end
		end
	elseif Bird.state == State.Looping then
		local angleToTarget = math.acos(math.clamp(look0:Dot(targetDir), -1, 1))
		local backOnCourse = targetHeading ~= nil
			and math.abs(signedYawAngle(Bird.loopStartHeading, targetHeading)) < Tuning.LOOP_CANCEL_ANGLE
		local timedOut = Bird.stateTime() > Tuning.LOOP_MAX_TIME
		if angleToTarget < Tuning.LOOP_EXIT_ANGLE or backOnCourse or timedOut then
			if timedOut then Bird.loopCooldownUntil = os.clock() + Tuning.LOOP_COOLDOWN end
			Bird.setState(State.Gliding)
		end
	end
end

-- Rotates `orient` toward targetDir. Returns the yaw rate (rad/s, positive = left) for banking.
local function updateAttitude(dt, targetDir)
	local lv = Bird.orient:VectorToObjectSpace(targetDir) -- target in bird space: +X right, +Y up, -Z forward
	local look0, up0 = Bird.orient.LookVector, Bird.orient.UpVector
	local lookFlat = horizontal(look0)
	local targetFlat = horizontal(targetDir)

	if lookFlat.Magnitude > 0.15 then Bird.birdHeading = lookFlat.Unit end
	updateLoopTransitions(targetDir, look0)
	local looping = Bird.state == State.Looping

	-- Bird-frame errors
	local pitchErrBird = math.atan2(lv.Y, -lv.Z)
	if looping then
		-- A target far below the nose is reached by pulling through, not pushing over
		if pitchErrBird < -Tuning.LOOP_PULL_THRESHOLD then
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
	local authority = math.clamp(Bird.speed / Tuning.CRUISE_SPEED, Tuning.MIN_TURN_AUTHORITY, 1)
	local pitchStep = math.clamp(pitchErr * Tuning.TURN_RESPONSE, -Tuning.MAX_PITCH_RATE, Tuning.MAX_PITCH_RATE) * authority * dt
	local yawStepBird = math.clamp(yawErrBird * (1 - w) * Tuning.TURN_RESPONSE, -Tuning.MAX_YAW_RATE, Tuning.MAX_YAW_RATE) * authority * dt
	local yawStepWorld = math.clamp(yawErrWorld * w * Tuning.TURN_RESPONSE, -Tuning.MAX_YAW_RATE, Tuning.MAX_YAW_RATE) * authority * dt

	Bird.orient = CFrame.fromAxisAngle(Vector3.yAxis, yawStepWorld)
		* Bird.orient
		* CFrame.fromAxisAngle(Vector3.xAxis, pitchStep)
		* CFrame.fromAxisAngle(Vector3.yAxis, yawStepBird)

	-- Level the wings; fades out near vertical where "level" is undefined. Upside down is only
	-- allowed while still pulling through a loop; otherwise the bird rolls back feet-down.
	local right, up, look = Bird.orient.RightVector, Bird.orient.UpVector, Bird.orient.LookVector
	local levelWeight = horizontal(look).Magnitude
	local keepInverted = up.Y < 0 and pitchErr > Tuning.INVERTED_HOLD_ERROR
	local rollErr
	if keepInverted then
		rollErr = math.atan2(-right.Y, -up.Y) -- level, but stay inverted
	else
		rollErr = math.atan2(right.Y, up.Y)   -- level and upright
	end
	local rollStep = rollErr * damp(Tuning.LEVEL_RESPONSE, dt) * levelWeight
	rollStep = math.clamp(rollStep, -Tuning.MAX_ROLL_RECOVER_RATE * dt, Tuning.MAX_ROLL_RECOVER_RATE * dt)
	Bird.orient = (Bird.orient * CFrame.fromAxisAngle(Vector3.zAxis, -rollStep)):Orthonormalize()

	Bird.currentDir = Bird.orient.LookVector

	return dt > 0 and (yawStepBird + yawStepWorld) / dt or 0
end

-- While free-look is held, remembers where the camera was pointing when it started
local function updateLockedLook()
	if inputState.freeLook then
		Bird.lockedLook = Bird.lockedLook or camera.CFrame.LookVector
	else
		Bird.lockedLook = nil
	end
end

-- Free-look on the ground: walking follows the remembered direction instead of the moving camera.
-- Must run after the default controls have moved the character this frame, so it can replace their move.
local function applyGroundFreeLook()
	updateLockedLook()
	local moveVector = getMoveVector()
	if not Bird.lockedLook or not moveVector or not Bird.humanoid or Bird.humanoid.Health <= 0 then return end
	local flat = horizontal(Bird.lockedLook)
	if flat.Magnitude < 0.05 then return end
	Bird.humanoid:Move(CFrame.lookAt(Vector3.zero, flat):VectorToWorldSpace(moveVector), false)
end

-- Where the bird wants to point: the camera direction (or the locked free-look heading), swung by A/D.
local function getTargetDir()
	updateLockedLook()

	local baseLook = Bird.lockedLook or camera.CFrame.LookVector
	-- Early in Takeoff, a camera below the horizon only steers the heading but can't pull the
	-- bird down yet, so it flies forward first and then dives
	if Bird.state == State.Takeoff and Bird.stateTime() < Tuning.TAKEOFF_FORWARD_TIME and baseLook.Y < 0 then
		local flat = horizontal(baseLook)
		if flat.Magnitude < 0.3 then flat = Bird.takeoffFlat end
		baseLook = flat.Unit
	end

	local swing = CFrame.fromAxisAngle(Vector3.yAxis, -getSwingInput() * Tuning.SIDE_STEER_ANGLE)
	return swing:VectorToWorldSpace(baseLook)
end

--------------------------------------------------------------------------------
-- Speed
--------------------------------------------------------------------------------

local function updateSpeed(dt, braking, boosting)
	if braking then
		Bird.speed = lerp(Bird.speed, Tuning.BRAKE_MIN_SPEED, damp(Tuning.BRAKE_ACCEL, dt))
	elseif Bird.state == State.Takeoff and Bird.stateTime() < Tuning.TAKEOFF_RAMP_TIME then
		-- Takeoff: start slowly and accelerate (quadratic ease-in) up to cruise speed
		local alpha = Bird.stateTime() / Tuning.TAKEOFF_RAMP_TIME
		Bird.speed = lerp(Tuning.TAKEOFF_START_SPEED, Tuning.CRUISE_SPEED, alpha * alpha)
	else
		local targetSpeed = boosting and Tuning.BOOST_SPEED or Tuning.CRUISE_SPEED

		-- Thrust: ease up toward cruise/boost speed (never pushes you above it)
		if Bird.speed < targetSpeed then
			Bird.speed = lerp(Bird.speed, targetSpeed, damp(Tuning.ACCEL, dt))
		end

		-- Gravity along the flight path: diving accelerates, climbing decelerates
		local acceleration = -Bird.currentDir.Y * Tuning.GRAVITY_ACCEL

		-- Drag (only above the thrust speed): grows with speed squared, so a vertical dive
		-- accelerates at ~GRAVITY_ACCEL at first and levels off at DIVE_TERMINAL_SPEED
		if Bird.speed > targetSpeed then
			acceleration -= Tuning.GRAVITY_ACCEL * (Bird.speed / Tuning.DIVE_TERMINAL_SPEED) ^ 2
		end

		Bird.speed = math.clamp(Bird.speed + acceleration * dt, Tuning.MIN_SPEED, Tuning.MAX_SPEED)
	end
end

return {
	updateAttitude = updateAttitude,
	getTargetDir = getTargetDir,
	updateSpeed = updateSpeed,
	applyGroundFreeLook = applyGroundFreeLook,
}