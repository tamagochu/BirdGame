--!nolint LocalShadow
-- BirdFlight (LocalScript)
-- Press F to take off. The bird steers toward where the camera looks.
-- While flying, aim at a landable surface (green disk) and press Q to land there.
-- On the ground, Q with a green disk in aim hops straight to it.
--
-- The bird is always in exactly one state:
--   Grounded -> Takeoff -> Gliding <-> Looping
--                             |
--                             +-> Approaching -> Landing -> Grounded
-- Each state has enter / exit / update hooks (see the state machine section). Anything that
-- depends on the phase of flight checks `Bird.state`, not scattered flags and timers.
--
-- This script runs the state machine and the physics movers. The rest is in the BirdModules folder:
--   BirdTuning (all settings), BirdState (shared data), BirdMath, BirdInput, BirdSteering,
--   BirdLanding, BirdHud, BirdSurvival.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Modules = script.Parent:WaitForChild("BirdModules")
local Tuning = require(Modules:WaitForChild("BirdTuning"))
local Bird = require(Modules:WaitForChild("BirdState"))
local BirdMath = require(Modules:WaitForChild("BirdMath"))
local BirdInput = require(Modules:WaitForChild("BirdInput"))
local BirdSteering = require(Modules:WaitForChild("BirdSteering"))
local BirdLanding = require(Modules:WaitForChild("BirdLanding"))
require(Modules:WaitForChild("BirdHud"))
-- Food, water and rest: state reports, forage, survival HUD. Loaded in the background because it waits for
-- the server's remotes; if the Survival script is broken, flying still works
task.spawn(require, Modules:WaitForChild("BirdSurvival"))

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local State = Bird.State
local IN_FLIGHT = Bird.IN_FLIGHT
local Land = Tuning.Land

local clamp01, lerp, smoothstep, damp = BirdMath.clamp01, BirdMath.lerp, BirdMath.smoothstep, BirdMath.damp
local horizontal, signedYawAngle = BirdMath.horizontal, BirdMath.signedYawAngle

local inputState = BirdInput.inputState
local bindTakeoff, unbindTakeoff = BirdInput.bindTakeoff, BirdInput.unbindTakeoff
local bindFlightActions, unbindFlightActions = BirdInput.bindFlightActions, BirdInput.unbindFlightActions

local updateAttitude, getTargetDir, updateSpeed = BirdSteering.updateAttitude, BirdSteering.getTargetDir, BirdSteering.updateSpeed
local applyGroundFreeLook = BirdSteering.applyGroundFreeLook

local getStandOffset, tryMeasureStandOffset = BirdLanding.getStandOffset, BirdLanding.tryMeasureStandOffset
local groundCheckDist, groundWithin = BirdLanding.groundCheckDist, BirdLanding.groundWithin
local samplePlan, buildLandingPlan = BirdLanding.samplePlan, BirdLanding.buildLandingPlan
local updateTarget, clearTarget = BirdLanding.updateTarget, BirdLanding.clearTarget
local guardPerchEdge, setRayFilters = BirdLanding.guardPerchEdge, BirdLanding.setRayFilters
local updatePerchFacing = BirdLanding.updatePerchFacing

local states = {}          -- state name -> {enter, exit, update}; filled in the state machine section
local attachment, linearVelocity, alignOrientation
local fovTween
local bank = 0
local skidVelocity = Vector3.zero            -- horizontal velocity the Landing state fades out
local approachDist = 0                       -- distance travelled along the approach curve

--------------------------------------------------------------------------------
-- Flight objects (physics movers)
--------------------------------------------------------------------------------

local function createMovers()
	attachment = Instance.new("Attachment")
	attachment.Parent = Bird.root

	linearVelocity = Instance.new("LinearVelocity")
	linearVelocity.Attachment0 = attachment
	linearVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
	linearVelocity.MaxForce = math.huge
	linearVelocity.VectorVelocity = Bird.currentDir * Bird.speed
	linearVelocity.Parent = Bird.root

	alignOrientation = Instance.new("AlignOrientation")
	alignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
	alignOrientation.Attachment0 = attachment
	alignOrientation.RigidityEnabled = false
	alignOrientation.MaxTorque = math.huge
	alignOrientation.Responsiveness = 20
	alignOrientation.Parent = Bird.root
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
-- State machine
-- setState(new) runs the old state's exit, then the new state's enter. Flight setup and teardown
-- are shared by the flight states (Takeoff, Gliding, Looping, Approaching): beginFlight() when
-- Takeoff starts, endFlight() whenever the bird leaves them (to Landing, or straight to Grounded on
-- death/respawn).
--------------------------------------------------------------------------------

-- Pitch the bird into its takeoff direction, create the movers, switch to the flight controls
local function beginFlight()
	cancelFovTween()
	Bird.lockedLook = nil
	Bird.loopCooldownUntil = 0
	Bird.humanoid.PlatformStand = true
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
	Bird.takeoffFlat = flat.Unit
	Bird.birdHeading = Bird.takeoffFlat

	Bird.currentDir = look
	if Bird.currentDir.Y < Tuning.TAKEOFF_PITCH then
		Bird.currentDir = Bird.takeoffFlat + Vector3.new(0, Tuning.TAKEOFF_PITCH, 0)
	end
	Bird.currentDir = Bird.currentDir.Unit
	Bird.orient = CFrame.lookAt(Vector3.zero, Bird.currentDir)
	Bird.speed = Tuning.TAKEOFF_START_SPEED
	bank = 0

	createMovers()
end

local function endFlight()
	destroyMovers()
	unbindFlightActions()
	clearTarget()
	BirdLanding.resetPerch()

	-- Ease the FOV back instead of snapping (e.g. when landing while boosting)
	cancelFovTween()
	fovTween = TweenService:Create(
		camera,
		TweenInfo.new(Tuning.FOV_RETURN_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{FieldOfView = Tuning.NORMAL_FOV}
	)
	fovTween:Play()
end

-- Bank toward targetBank and point the bird along orient
local function applyBankedAttitude(dt, targetBank)
	bank = lerp(bank, targetBank, damp(Tuning.BANK_RESPONSE, dt))
	alignOrientation.CFrame = Bird.orient * CFrame.Angles(0, 0, bank)
end

local function bankForYawRate(yawRate)
	return math.clamp(yawRate * Tuning.BANK_PER_TURN_RATE, -Tuning.MAX_BANK, Tuning.MAX_BANK)
end

local function easeFov(dt, targetFov)
	camera.FieldOfView = lerp(camera.FieldOfView, targetFov, damp(Tuning.FOV_RESPONSE, dt))
end

-- One frame of flight, shared by Takeoff, Gliding and Looping
local function flightUpdate(dt)
	if not Bird.hasRoot() then
		Bird.setState(State.Grounded)
		return
	end

	-- Land when touching the ground (not during Takeoff, which has to climb away from it)
	if Bird.state ~= State.Takeoff and groundWithin(groundCheckDist()) then
		Bird.setState(State.Landing)
		return
	end

	updateTarget()

	local braking = inputState.brake
	local boosting = inputState.boost and not braking

	local yawRate = updateAttitude(dt, getTargetDir())
	updateSpeed(dt, braking, boosting)

	linearVelocity.VectorVelocity = Bird.currentDir * Bird.speed
	applyBankedAttitude(dt, bankForYawRate(yawRate))
	easeFov(dt, boosting and Tuning.BOOST_FOV or Tuning.NORMAL_FOV)
end

-- Target speed at this point of the approach. Starts exactly at the speed the bird came in with and
-- ends exactly at Land.TOUCHDOWN_SPEED, with no sudden change at either end. A bird that came in slow
-- first picks up to plan.cruiseSpeed (higher for far hops), so a landing from a brake or a hop doesn't crawl.
local function approachSpeedAt(plan, progress)
	local entry = plan.entrySpeed
	local base = lerp(entry, math.max(entry, plan.cruiseSpeed), smoothstep(0, Land.SPEED_UP_END, progress))
	return lerp(base, Land.TOUCHDOWN_SPEED, smoothstep(plan.slowdownStart, 1, progress))
end

-- Yaw rate of the curve just ahead of the bird. Measured on the curve (not between frames), so a
-- frame-time spike can't kick the bank.
local function approachYawRate(plan, tangent)
	local _, ahead = samplePlan(plan, approachDist + Bird.speed * Land.BANK_LOOKAHEAD)
	local flatNow, flatAhead = horizontal(tangent), horizontal(ahead)
	if flatNow.Magnitude < 0.1 or flatAhead.Magnitude < 0.1 then return 0 end
	return signedYawAngle(flatNow.Unit, flatAhead.Unit) / Land.BANK_LOOKAHEAD
end

local function approachUpdate(dt)
	local plan = Bird.approachPlan
	if not Bird.hasRoot() then
		Bird.setState(State.Grounded)
		return
	end

	local progress = clamp01(approachDist / plan.total)
	local nearSurface = progress > Land.GROUND_CHECK_START and groundWithin(getStandOffset() + Land.TOUCHDOWN_MARGIN)
	if approachDist >= plan.total or nearSurface then
		Bird.setState(State.Landing)
		return
	end

	Bird.speed = approachSpeedAt(plan, progress)
	approachDist += Bird.speed * dt

	-- Follow the curve; the correction term pulls the bird back if physics nudges it off
	local pos, tangent = samplePlan(plan, approachDist)
	local pathError = pos - Bird.root.Position
	if pathError.Magnitude > Land.MAX_PATH_ERROR then
		Bird.setState(State.Gliding) -- hit something: give control back
		return
	end
	linearVelocity.VectorVelocity = tangent * Bird.speed + pathError * Land.PATH_STIFFNESS

	-- Face along the curve (flare: nose lifts at the end). Straight up/down has no roll reference,
	-- so use the heading as the up hint there.
	local upHint = math.abs(tangent.Y) > 0.99 and Bird.birdHeading or Vector3.yAxis
	local flare = smoothstep(Land.FLARE_START, 1, progress) * Land.FLARE_PITCH
	local targetOrient = CFrame.lookAt(Vector3.zero, tangent, upHint) * CFrame.Angles(flare, 0, 0)
	Bird.orient = Bird.orient:Lerp(targetOrient, damp(Land.TURN_SMOOTHING, dt))
	Bird.currentDir = Bird.orient.LookVector
	local lookFlat = horizontal(Bird.currentDir)
	if lookFlat.Magnitude > 0.15 then Bird.birdHeading = lookFlat.Unit end

	-- Bank into the curve, wings level again for touchdown
	local wingsLevel = smoothstep(Land.BANK_FADE_START, 1, progress)
	applyBankedAttitude(dt, bankForYawRate(approachYawRate(plan, tangent)) * (1 - wingsLevel))
	easeFov(dt, Tuning.NORMAL_FOV)
end

states[State.Grounded] = {
	update = function()
		tryMeasureStandOffset()
		updateTarget()
	end,
	enter = function()
		if Bird.humanoid then Bird.humanoid.PlatformStand = false end
		if Bird.humanoid and Bird.humanoid.Health > 0 then bindTakeoff() end
	end,
}

states[State.Takeoff] = {
	enter = beginFlight,
	update = function(dt)
		if Bird.stateTime() > Tuning.TAKEOFF_GRACE then
			Bird.setState(State.Gliding)
		end
		flightUpdate(dt) -- runs whichever flight state we are in now
	end,
}

states[State.Gliding] = {
	update = flightUpdate,
}

states[State.Looping] = {
	enter = function()
		Bird.loopStartHeading = Bird.birdHeading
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
		Bird.lockedLook = nil
	end,
	exit = function()
		Bird.approachPlan = nil
	end,
	update = approachUpdate,
}

-- Landing: stand upright, keep some forward speed and slide to a stop, then Grounded.
-- The takeoff control is available again right away, so F during the skid takes off.
states[State.Landing] = {
	enter = function(oldState)
		local flat = horizontal(Bird.currentDir)
		-- Horizontal part of the flight velocity: steeper dives skid less forward
		local speedKept = oldState == State.Approaching and Tuning.APPROACH_SKID_SPEED_FACTOR or Tuning.SKID_SPEED_FACTOR
		skidVelocity = flat * Bird.speed * speedKept
		if flat.Magnitude < 0.01 then flat = Vector3.new(0, 0, -1) end
		Bird.root.AssemblyLinearVelocity = skidVelocity
		Bird.root.AssemblyAngularVelocity = Vector3.zero
		Bird.root.CFrame = CFrame.lookAt(Bird.root.Position, Bird.root.Position + flat.Unit)

		Bird.humanoid.PlatformStand = false
		if Bird.humanoid.Health > 0 then bindTakeoff() end
	end,
	update = function()
		updateTarget()
		local t = Bird.stateTime() / Tuning.SKID_TIME
		if skidVelocity.Magnitude <= 0.5 or t >= 1 or not Bird.hasRoot() then
			Bird.setState(State.Grounded)
			return
		end
		local fade = (1 - t) ^ 2
		local vel = Bird.root.AssemblyLinearVelocity
		Bird.root.AssemblyLinearVelocity = Vector3.new(skidVelocity.X * fade, vel.Y, skidVelocity.Z * fade)
	end,
}

function Bird.setState(newState)
	if newState == Bird.state then return end
	local oldState = Bird.state

	local exit = states[oldState].exit
	if exit then exit() end
	if IN_FLIGHT[oldState] and not IN_FLIGHT[newState] then
		endFlight()
	end

	Bird.state = newState
	Bird.stateEnteredAt = os.clock()

	local enter = states[newState].enter
	if enter then enter(oldState) end
end

local function canLeaveGround()
	if Bird.state ~= State.Grounded and Bird.state ~= State.Landing then return false end
	return Bird.humanoid ~= nil and Bird.humanoid.Health > 0
end

-- Hops to the target in aim if it is reachable
local function startHop()
	if not Bird.landTarget then return end
	local hopPlan, reason = buildLandingPlan(Bird.landTarget)
	if not hopPlan then
		if Bird.debug then print("[Land] can't hop here: " .. tostring(reason)) end
		return
	end
	Bird.setState(State.Takeoff) -- sets up the movers and flight controls
	Bird.currentDir = hopPlan.startDir
	Bird.orient = CFrame.lookAt(Vector3.zero, Bird.currentDir)
	Bird.birdHeading = horizontal(Bird.currentDir).Unit
	Bird.approachPlan = hopPlan
	Bird.setState(State.Approaching)
end

function Bird.requestTakeoff()
	if canLeaveGround() then
		Bird.setState(State.Takeoff)
	end
end

-- Q on the ground: only ever hops
function Bird.requestHop()
	if canLeaveGround() then
		startHop()
	end
end

-- The perch edge guard runs right before physics, so it sees this frame's movement (including the skid)
-- and corrects it before the bird actually moves
RunService.PreSimulation:Connect(function(dt)
	if Bird.state ~= State.Grounded and Bird.state ~= State.Landing then return end
	applyGroundFreeLook()
	if guardPerchEdge() then
		skidVelocity = Vector3.zero -- ends a skid at the edge
	end
	updatePerchFacing(dt)
end)

RunService.RenderStepped:Connect(function(dt)
	local update = states[Bird.state].update
	if update then update(dt) end
end)

--------------------------------------------------------------------------------
-- Character lifecycle
--------------------------------------------------------------------------------

-- Roblox's default character sounds script adds a looping "Running" sound to the root part
local function muteRunningSound(instance)
	if instance:IsA("Sound") and instance.Name == "Running" then
		instance.Volume = 0
	end
end

local function onCharacterAdded(character)
	Bird.setState(State.Grounded) -- cleans up whatever state the old character was in
	Bird.humanoid = character:WaitForChild("Humanoid")
	Bird.root = character:WaitForChild("HumanoidRootPart")
	setRayFilters(character)
	for _, child in Bird.root:GetChildren() do
		muteRunningSound(child)
	end
	Bird.root.ChildAdded:Connect(muteRunningSound) -- the sound may be added after this runs
	BirdLanding.resetStandOffset() -- re-measured for the new character
	BirdLanding.resetPerch()
	Bird.humanoid.Died:Connect(function()
		unbindTakeoff()
		Bird.setState(State.Grounded)
	end)
	if Bird.humanoid.Health > 0 then bindTakeoff() end
end

player.CharacterAdded:Connect(onCharacterAdded)
if player.Character then onCharacterAdded(player.Character) end