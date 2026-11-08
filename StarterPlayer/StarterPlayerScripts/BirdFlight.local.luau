local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local ContextActionService = game:GetService("ContextActionService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

-- Tuning
local TOGGLE_KEY = Enum.KeyCode.F
local FREELOOK_KEY = Enum.KeyCode.C -- hold to look around without steering the bird

local CRUISE_SPEED = 40      -- normal glide speed
local BOOST_SPEED = 60       -- speed while holding Shift
local MIN_SPEED = 20         -- slowest the bird can glide (while not braking)
local MAX_SPEED = 140
local GRAVITY_ACCEL = 35  -- acceleration (studs/s^2) along the flight path when diving straight down; climbing slows you by the same rule
local DIVE_TERMINAL_SPEED = 140 -- terminal velocity of a straight vertical dive (shallower dives top out lower)
local ACCEL = 0.5              -- how quickly speed approaches the cruise/boost speed
local BRAKE_ACCEL = 2        -- how quickly LCtrl stops you

local TURN_RESPONSE = 4      -- how strongly the bird turns toward the camera (higher = snappier)
local MAX_PITCH_RATE = math.rad(110) -- fastest the bird can pitch (rad/s); a half loop takes about 180/110 s
local MAX_YAW_RATE = math.rad(90)    -- fastest the bird can yaw (rad/s)
local LOOP_THRESHOLD = math.rad(110) -- if the camera target is more than this far BELOW the nose, the bird pulls through the loop (back to the ground) instead of pushing over
local LOOP_MODE_ANGLE = math.rad(60) -- camera more than this above/below the nose (fading out over 30 more degrees) is handled by loop-style steering, not a plain turn
local MIN_TURN_AUTHORITY = 0.5       -- turning is sluggish at low speed (stall feel): authority = speed/CRUISE_SPEED, never below this
local LEVEL_RESPONSE = 2             -- how quickly the wings level out after turning/looping
local MAX_ROLL_RECOVER_RATE = math.rad(200) -- fastest the bird rolls back feet-down after a loop (rad/s)
local INVERTED_HOLD_ERROR = math.rad(45)    -- the bird may stay upside down only while it is still pulling through a turn this far from its target
local SIDE_STEER_ANGLE = math.rad(70) -- how far A/D swing the heading
local MAX_BANK = math.rad(30)

local NORMAL_FOV = 70
local BOOST_FOV = 85
local FOV_RETURN_TIME = 0.8   -- seconds for the FOV to ease back to normal after landing

local GROUND_CHECK_DIST = 4   -- how far below the bird counts as "ground" (raise if it doesn't land, lower if it lands too early)
local TAKEOFF_GRACE = 1.5     -- seconds after pressing F before landing is checked (must cover the slow takeoff climb)
local TAKEOFF_PITCH = 0.5      -- minimum upward pitch of the takeoff direction
local TAKEOFF_FORWARD_TIME = 1.0 -- seconds after takeoff during which the camera can't pull the bird below the horizon (so looking down at takeoff flies forward first instead of somersaulting)
local TAKEOFF_START_SPEED = 8  -- speed right when pressing F
local TAKEOFF_RAMP_TIME = 0.5  -- seconds to accelerate from the start speed up to cruise speed
local BANK_PER_TURN_RATE = 0.6 -- radians of bank per (rad/s) of turning; raise for more lean

local SKID_TIME = 0.6          -- seconds the bird slides after landing
local SKID_SPEED_FACTOR = 0.5  -- fraction of landing speed kept as skid speed (raise for a longer skid)

local SEA_LEVEL = 0        -- world Y that counts as height 0 on the HUD (set to your water level's Y)

local flying = false
local humanoid, root
local attachment, linearVelocity, alignOrientation, updateConn
local currentDir = Vector3.new(0, 0, -1)
local orient = CFrame.identity -- the bird's full 3D attitude (rotation only)
local speed = 0
local bank = 0
local flightStartTime = 0
local takeoffFlat = Vector3.new(0, 0, -1) -- horizontal heading chosen at takeoff
local lockedLook -- heading the bird keeps steering toward while free-look is held
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local skidConn
local fovTween

-- Input: keyboard, gamepad and touch buttons all go through ContextActionService and write
-- into inputState; the flight loop only reads inputState (no direct key polling for actions).
-- A/D swing comes from the default PlayerModule move vector, so it works the same on keyboard
-- (A/D), gamepad (left stick) and mobile (left thumbstick).
local TAKEOFF_ACTION = "BirdTakeoff"
local BOOST_ACTION = "BirdBoost"
local BRAKE_ACTION = "BirdBrake"
local FREELOOK_ACTION = "BirdFreeLook"
local ACTION_PRIORITY = Enum.ContextActionPriority.High.Value

-- Touch button layout (guesses; tweak to taste). Only shown on touch devices.
local TAKEOFF_BUTTON_POS = UDim2.new(1, -180, 1, -150)
local BOOST_BUTTON_POS = UDim2.new(1, -180, 1, -150)
local BRAKE_BUTTON_POS = UDim2.new(1, -260, 1, -90)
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

local startFlying -- defined below

local function holdHandler(key)
	return function(_, state)
		-- Begin = held; End/Cancel (including being unbound while held) = released
		inputState[key] = state == Enum.UserInputState.Begin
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
	ContextActionService:BindActionAtPriority(TAKEOFF_ACTION, function(_, state)
		if state == Enum.UserInputState.Begin then
			startFlying()
		end
		return Enum.ContextActionResult.Sink -- also keeps gamepad A from jumping
	end, true, ACTION_PRIORITY, TOGGLE_KEY, Enum.KeyCode.ButtonA)
	configureButton(TAKEOFF_ACTION, "Fly", TAKEOFF_BUTTON_POS)
end

local function unbindFlightActions()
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
	configureButton(BRAKE_ACTION, "Brake", BRAKE_BUTTON_POS)
	configureButton(FREELOOK_ACTION, "Look", FREELOOK_BUTTON_POS)
end

local function cancelFovTween()
	if fovTween then fovTween:Cancel() fovTween = nil end
end

local function cancelSkid()
	if skidConn then skidConn:Disconnect() skidConn = nil end
end

local function stopFlying(upright)
	if not flying then return end
	flying = false

	if updateConn then updateConn:Disconnect() updateConn = nil end
	for _, obj in {linearVelocity, alignOrientation, attachment} do
		if obj then obj:Destroy() end
	end

	-- Ease the FOV back instead of snapping (e.g. when landing while boosting)
	cancelFovTween()
	fovTween = TweenService:Create(
		camera,
		TweenInfo.new(FOV_RETURN_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{FieldOfView = NORMAL_FOV}
	)
	fovTween:Play()

	local skidVelocity = Vector3.zero
	if upright == true and root then
		local flat = Vector3.new(currentDir.X, 0, currentDir.Z)
		-- Horizontal part of the flight velocity, so steeper dives skid less forward but faster descents still carry speed
		skidVelocity = flat * speed * SKID_SPEED_FACTOR
		if flat.Magnitude < 0.01 then flat = Vector3.new(0, 0, -1) end
		root.AssemblyLinearVelocity = skidVelocity
		root.AssemblyAngularVelocity = Vector3.zero
		root.CFrame = CFrame.lookAt(root.Position, root.Position + flat.Unit)
	end

	if humanoid then humanoid.PlatformStand = false end

	-- Swap the flight controls back to the takeoff control
	unbindFlightActions()
	if humanoid and humanoid.Health > 0 then bindTakeoff() end

	-- Skid: slide forward and ease to a stop
	cancelSkid()
	if skidVelocity.Magnitude > 0.5 and root then
		local skidStart = os.clock()
		skidConn = RunService.Heartbeat:Connect(function()
			local t = (os.clock() - skidStart) / SKID_TIME
			if t >= 1 or not root or not root.Parent then
				cancelSkid()
				return
			end
			local fade = (1 - t) ^ 2
			local vel = root.AssemblyLinearVelocity
			root.AssemblyLinearVelocity = Vector3.new(skidVelocity.X * fade, vel.Y, skidVelocity.Z * fade)
		end)
	end
end

function startFlying()
	if flying or not humanoid or humanoid.Health <= 0 then return end
	cancelSkid()
	cancelFovTween()
	lockedLook = nil
	flying = true
	humanoid.PlatformStand = true
	unbindTakeoff()
	bindFlightActions()

	currentDir = camera.CFrame.LookVector
	-- Horizontal heading. When the camera looks almost straight down its look vector has no usable
	-- heading, but its up vector points the way the camera is "facing".
	local flat = Vector3.new(currentDir.X, 0, currentDir.Z)
	if flat.Magnitude < 0.3 and currentDir.Y < 0 then
		local camUp = camera.CFrame.UpVector
		flat = Vector3.new(camUp.X, 0, camUp.Z)
	end
	if flat.Magnitude < 0.01 then flat = Vector3.new(0, 0, -1) end
	takeoffFlat = flat.Unit
	-- Pitch the takeoff direction upward so the bird climbs during the grace period
	if currentDir.Y < TAKEOFF_PITCH then
		currentDir = takeoffFlat + Vector3.new(0, TAKEOFF_PITCH, 0)
	end
	currentDir = currentDir.Unit
	orient = CFrame.lookAt(Vector3.zero, currentDir)
	speed = TAKEOFF_START_SPEED
	bank = 0
	flightStartTime = os.clock()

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

	updateConn = RunService.RenderStepped:Connect(function(dt)
		-- Land when touching the ground
		if os.clock() - flightStartTime > TAKEOFF_GRACE then
			local hit = workspace:Raycast(root.Position, Vector3.new(0, -GROUND_CHECK_DIST, 0), rayParams)
			if hit then
				stopFlying(true)
				return
			end
		end
		local turnInput = getSwingInput()

		local braking = inputState.brake
		local boostHeld = inputState.boost
		local boosting = boostHeld and not braking

		-- Free-look: while C is held, the bird keeps the heading the camera had when C was
		-- pressed, so the camera can move without affecting the flight direction
		local freeLook = inputState.freeLook
		if freeLook then
			lockedLook = lockedLook or camera.CFrame.LookVector
		else
			lockedLook = nil
		end

		-- Steering: head toward where the camera looks (or the locked heading), A/D swing it left/right
		local yawRotation = CFrame.fromAxisAngle(Vector3.yAxis, -turnInput * SIDE_STEER_ANGLE)
		local baseLook = lockedLook or camera.CFrame.LookVector
		-- Right after takeoff, a camera looking below the horizon only steers the bird (heading)
		-- but can't pull it down yet, so it flies forward first and then dives
		if os.clock() - flightStartTime < TAKEOFF_FORWARD_TIME and baseLook.Y < 0 then
			local baseFlat = Vector3.new(baseLook.X, 0, baseLook.Z)
			if baseFlat.Magnitude < 0.3 then baseFlat = takeoffFlat end
			baseLook = baseFlat.Unit
		end
		local targetDir = yawRotation:VectorToWorldSpace(baseLook)

		-- Plane-like attitude steering. Two ways of measuring "how far is the target":
		--  * bird frame (own axes): needed for loops, when the target is behind the nose or the bird is upside down
		--  * world frame (heading + elevation): used in normal upright flight, so turning left/right
		--    (A/D) changes only the heading and never causes a pitch kick
		-- They are blended by how far the target is in front of the bird.
		local lv = orient:VectorToObjectSpace(targetDir) -- target in bird space: +X right, +Y up, -Z forward
		local look0, up0 = orient.LookVector, orient.UpVector

		-- Bird-frame errors
		local pitchErrBird = math.atan2(lv.Y, -lv.Z)
		-- Target far below/behind the nose: keep pulling through the loop rather than pushing over the front
		if pitchErrBird < -LOOP_THRESHOLD then
			pitchErrBird += 2 * math.pi
		end
		-- Only pitch (loop) when the target is roughly in the bird's pitch plane. If it is mostly to the
		-- side (e.g. A/D swung it past the beam), just yaw toward it: otherwise a tiny height difference
		-- on a target behind/beside the bird would read as a huge pitch error and kick the nose up.
		pitchErrBird *= math.clamp(1 - (math.abs(lv.X) - 0.3) / 0.5, 0, 1)
		local yawErrBird = -math.asin(math.clamp(lv.X, -1, 1)) -- negative = turn right

		-- World-frame errors (positive yaw = turn left)
		local pitchErrWorld = math.asin(math.clamp(targetDir.Y, -1, 1)) - math.asin(math.clamp(look0.Y, -1, 1))
		local lookFlat = Vector3.new(look0.X, 0, look0.Z)
		local targetFlat = Vector3.new(targetDir.X, 0, targetDir.Z)
		local yawErrWorld = 0
		if lookFlat.Magnitude > 0.05 and targetFlat.Magnitude > 0.05 then
			local lf, tf = lookFlat.Unit, targetFlat.Unit
			yawErrWorld = math.atan2(lf.Z * tf.X - lf.X * tf.Z, lf:Dot(tf))
		end

		-- World-frame weight: target ahead of the nose OR camera at about the bird's own height (so
		-- looking backwards while level is just a turn-around, not a pull-up), bird upright, not near-vertical
		local wFront = math.clamp(-lv.Z / 0.3, 0, 1)
		local wLevel = math.clamp(1 - (math.abs(pitchErrWorld) - LOOP_MODE_ANGLE) / math.rad(30), 0, 1)
		local wUpright = math.clamp(up0.Y * 3, 0, 1)
		local wHoriz = math.clamp((lookFlat.Magnitude - 0.2) / 0.3, 0, 1)
		local w = math.max(wFront, wLevel) * wUpright * wHoriz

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

		-- Level the wings; fades out near vertical where "level" is undefined.
		-- Upside down is only allowed while still pulling through a loop; otherwise the bird
		-- rolls back feet-down (shortest way) once the manoeuvre is done.
		local right, up, look = orient.RightVector, orient.UpVector, orient.LookVector
		local levelWeight = Vector3.new(look.X, 0, look.Z).Magnitude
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

		-- Yaw rate (rad/s) in the bird's own frame: positive = turning left (used for banking)
		local yawRate = dt > 0 and (yawStepBird + yawStepWorld) / dt or 0

		-- Speed: always gliding forward unless LCtrl is held
		if braking then
			speed += (0 - speed) * (1 - math.exp(-BRAKE_ACCEL * dt))
		elseif os.clock() - flightStartTime < TAKEOFF_RAMP_TIME then
			-- Takeoff: start slowly and accelerate (quadratic ease-in) up to cruise speed
			local alpha = (os.clock() - flightStartTime) / TAKEOFF_RAMP_TIME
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

		linearVelocity.VectorVelocity = currentDir * speed

		-- Bank into turns for a nicer look
		local targetBank = math.clamp(yawRate * BANK_PER_TURN_RATE, -MAX_BANK, MAX_BANK)
		bank += (targetBank - bank) * (1 - math.exp(-6 * dt))
		alignOrientation.CFrame = orient * CFrame.Angles(0, 0, bank)

		-- Boost FOV effect
		local targetFov = boosting and BOOST_FOV or NORMAL_FOV
		camera.FieldOfView += (targetFov - camera.FieldOfView) * (1 - math.exp(-5 * dt))
	end)
end

-- Flight HUD: plain orange text in the bottom left, shown while flying or skidding.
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

-- Each entry: a function that returns the text for that line, called every frame while flying
local HUD_LINES = {
	function()
		return string.format("speed: %d", math.floor(root.AssemblyLinearVelocity.Magnitude + 0.5))
	end,
	function()
		-- Height above sea level (negative below it)
		return string.format("height: %d", math.floor(root.Position.Y - SEA_LEVEL + 0.5))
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
	local active = (flying or skidConn ~= nil) and root ~= nil and root.Parent ~= nil
	gui.Enabled = active
	if not active then return end

	for i, getText in HUD_LINES do
		hudLabels[i].Text = getText()
	end
end)

local function onCharacterAdded(character)
	cancelSkid()
	stopFlying()
	humanoid = character:WaitForChild("Humanoid")
	root = character:WaitForChild("HumanoidRootPart")
	rayParams.FilterDescendantsInstances = {character}
	humanoid.Died:Connect(function()
		unbindTakeoff()
		stopFlying()
	end)
	if humanoid.Health > 0 and not flying then bindTakeoff() end
end

player.CharacterAdded:Connect(onCharacterAdded)
if player.Character then onCharacterAdded(player.Character) end