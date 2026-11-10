-- BirdInput: keyboard, gamepad and touch bindings.

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Tuning = require(script.Parent:WaitForChild("BirdTuning"))
local SurvivalTuning = require(ReplicatedStorage:WaitForChild("SurvivalTuning"))
local Bird = require(script.Parent:WaitForChild("BirdState"))
local player = Players.LocalPlayer
--------------------------------------------------------------------------------
-- Input
-- Keyboard, gamepad and touch buttons all go through ContextActionService and write into
-- inputState; the flight code only reads inputState. A/D swing comes from the default PlayerModule
-- move vector, so it works the same on keyboard (A/D), gamepad (left stick) and mobile (thumbstick).
--------------------------------------------------------------------------------

local LAND_ACTION = "BirdLand"
local TAKEOFF_ACTION = "BirdTakeoff"
local HOP_ACTION = "BirdHop"
local BOOST_ACTION = "BirdBoost"
local BRAKE_ACTION = "BirdBrake"
local FREELOOK_ACTION = "BirdFreeLook"
local FORAGE_ACTION = "BirdForage"
local ACTION_PRIORITY = Enum.ContextActionPriority.High.Value

-- Touch button layout (guesses; tweak to taste). Only shown on touch devices.
local TAKEOFF_BUTTON_POS = UDim2.new(1, -180, 1, -150)
local BOOST_BUTTON_POS = UDim2.new(1, -180, 1, -150)
local BRAKE_BUTTON_POS = UDim2.new(1, -260, 1, -90)
local LAND_BUTTON_POS = UDim2.new(1, -260, 1, -250) -- must not overlap Boost (Fly and Boost share a spot)
local FREELOOK_BUTTON_POS = UDim2.new(1, -260, 1, -170)
local FORAGE_BUTTON_POS = UDim2.new(1, -180, 1, -230) -- ground only, above Fly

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

-- The default controls' raw move input (-Z = forward), or nil until they have loaded
local function getMoveVector()
	return controls and controls:GetMoveVector() or nil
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

-- Forage is held: down starts eating or drinking, up (or being unbound while held) stops it
local function forageHandler(_, actionState)
	if Bird.requestForage then
		if actionState == Enum.UserInputState.Begin then
			Bird.requestForage(true)
		elseif actionState == Enum.UserInputState.End or actionState == Enum.UserInputState.Cancel then
			Bird.requestForage(false)
		end
	end
	return Enum.ContextActionResult.Sink
end

local function configureButton(name, title, position)
	ContextActionService:SetTitle(name, title)
	ContextActionService:SetPosition(name, position)
end

local function releaseHeldInputs()
	inputState.boost, inputState.brake = false, false
end

local function unbindTakeoff()
	ContextActionService:UnbindAction(TAKEOFF_ACTION)
	ContextActionService:UnbindAction(HOP_ACTION)
	ContextActionService:UnbindAction(FORAGE_ACTION)
end

local function bindTakeoff()
	ContextActionService:BindActionAtPriority(TAKEOFF_ACTION, pressHandler(Bird.requestTakeoff), true, ACTION_PRIORITY,
		Tuning.TOGGLE_KEY, Enum.KeyCode.ButtonA)
	configureButton(TAKEOFF_ACTION, "Fly", TAKEOFF_BUTTON_POS)
	ContextActionService:BindActionAtPriority(HOP_ACTION, pressHandler(Bird.requestHop), true, ACTION_PRIORITY,
		Tuning.LAND_KEY, Enum.KeyCode.ButtonX)
	configureButton(HOP_ACTION, "Hop", LAND_BUTTON_POS) -- Land is never bound at the same time
	-- Forage is bound with takeoff, so it only exists on the ground
	ContextActionService:BindActionAtPriority(FORAGE_ACTION, forageHandler, true, ACTION_PRIORITY,
		SurvivalTuning.FORAGE_KEY, SurvivalTuning.FORAGE_GAMEPAD)
	configureButton(FORAGE_ACTION, "Peck", FORAGE_BUTTON_POS)
end

local function unbindFlightActions()
	ContextActionService:UnbindAction(LAND_ACTION)
	ContextActionService:UnbindAction(BOOST_ACTION)
	ContextActionService:UnbindAction(BRAKE_ACTION)
	releaseHeldInputs()
end

local function bindFlightActions()
	releaseHeldInputs()
	ContextActionService:BindActionAtPriority(BOOST_ACTION, holdHandler("boost"), true, ACTION_PRIORITY,
		Enum.KeyCode.LeftShift, Enum.KeyCode.W, Enum.KeyCode.ButtonR2)
	ContextActionService:BindActionAtPriority(BRAKE_ACTION, holdHandler("brake"), true, ACTION_PRIORITY,
		Enum.KeyCode.LeftControl, Enum.KeyCode.ButtonL2)
	-- requestLanding decides whether the press does anything (pressing it again during the approach cancels it)
	ContextActionService:BindActionAtPriority(LAND_ACTION, pressHandler(Bird.requestLanding), true, ACTION_PRIORITY,
		Tuning.LAND_KEY, Enum.KeyCode.ButtonA)

	configureButton(BOOST_ACTION, "Boost", BOOST_BUTTON_POS)
	configureButton(BRAKE_ACTION, "Brake", BRAKE_BUTTON_POS)
	configureButton(LAND_ACTION, "Land", LAND_BUTTON_POS)
end

-- Free-look and the debug toggle work in every state, so they stay bound for the whole session
ContextActionService:BindActionAtPriority(FREELOOK_ACTION, holdHandler("freeLook"), true, ACTION_PRIORITY,
	Tuning.FREELOOK_KEY, Enum.KeyCode.ButtonR3)
configureButton(FREELOOK_ACTION, "Look", FREELOOK_BUTTON_POS)

ContextActionService:BindActionAtPriority("BirdDebug", pressHandler(function()
	Bird.debug = not Bird.debug
	print("[Debug] " .. (Bird.debug and "on" or "off"))
end), false, ACTION_PRIORITY, Tuning.DEBUG_KEY)

-- Studio-only test helper: with debug on, sets all survival meters low (BirdSurvival checks debug)
ContextActionService:BindActionAtPriority("SurvivalDebugDrain", pressHandler(function()
	if Bird.requestDebugDrain then Bird.requestDebugDrain() end
end), false, ACTION_PRIORITY, SurvivalTuning.DEBUG_DRAIN_KEY)

return {
	inputState = inputState,
	getSwingInput = getSwingInput,
	getMoveVector = getMoveVector,
	bindTakeoff = bindTakeoff,
	unbindTakeoff = unbindTakeoff,
	bindFlightActions = bindFlightActions,
	unbindFlightActions = unbindFlightActions,
}