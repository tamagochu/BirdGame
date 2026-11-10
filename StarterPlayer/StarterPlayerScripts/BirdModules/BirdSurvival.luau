-- BirdSurvival: the client side of food, water and rest. It starts as soon as this module is required.
-- - Reports the bird's flight state to the server (rest drains in flight, refills standing still).
-- - Fills Bird.requestForage, which BirdInput calls when the forage key goes down or up.
-- - Draws the survival HUD: three bars, "Day N", the Eat/Drink prompt with a hold bar, and the death cause.
-- The server (ServerScriptService.Survival) owns the meters and decides every bite; this only shows them.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Bird = require(script.Parent:WaitForChild("BirdState"))
local Tuning = require(ReplicatedStorage:WaitForChild("SurvivalTuning"))
local Shared = require(ReplicatedStorage:WaitForChild("SurvivalShared"))

local remotes = ReplicatedStorage:WaitForChild("SurvivalRemotes")
local stateReport = remotes:WaitForChild("StateReport")
local forageStartRemote = remotes:WaitForChild("ForageStart")
local forageStopRemote = remotes:WaitForChild("ForageStop")
local forageResult = remotes:WaitForChild("ForageResult")
local deathCause = remotes:WaitForChild("DeathCause")
local debugDrain = remotes:WaitForChild("DebugDrain")

local player = Players.LocalPlayer

local PROMPT_CHECK_INTERVAL = 0.1 -- seconds between prompt range checks (they cast a few rays)
local DEATH_TEXT_TIME = 4         -- seconds the death cause stays on screen

local METER_COLORS = {
	Food = Color3.fromRGB(235, 165, 60),
	Water = Color3.fromRGB(70, 165, 235),
	Rest = Color3.fromRGB(175, 125, 225),
}
local LOW_COLOR = Color3.fromRGB(225, 60, 60)
local TEXT_COLOR = Color3.fromRGB(255, 255, 255)

--------------------------------------------------------------------------------
-- HUD
--------------------------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "SurvivalUI"
gui.ResetOnSpawn = false
gui.Parent = player:WaitForChild("PlayerGui")

local function makeLabel(parent, size, textSize)
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = size
	label.Font = Enum.Font.GothamBold
	label.TextSize = textSize
	label.TextColor3 = TEXT_COLOR
	label.TextStrokeTransparency = 0.5
	label.Text = ""
	label.Parent = parent
	return label
end

local BAR_ROW_HEIGHT = 22
local panel = Instance.new("Frame")
panel.AnchorPoint = Vector2.new(0.5, 1)
panel.Position = UDim2.new(0.5, 0, 1, -20)
panel.Size = UDim2.fromOffset(260, 30 + #Tuning.METERS * BAR_ROW_HEIGHT)
panel.BackgroundTransparency = 1
panel.Parent = gui

local dayLabel = makeLabel(panel, UDim2.new(1, 0, 0, 26), 20)

local fills = {} -- meter name -> the bar's fill frame
for i, meter in Tuning.METERS do
	local y = 30 + (i - 1) * BAR_ROW_HEIGHT

	local name = makeLabel(panel, UDim2.fromOffset(60, 18), 14)
	name.Position = UDim2.fromOffset(0, y)
	name.TextXAlignment = Enum.TextXAlignment.Left
	name.Text = meter

	local back = Instance.new("Frame")
	back.Position = UDim2.fromOffset(64, y + 3)
	back.Size = UDim2.new(1, -64, 0, 12)
	back.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
	back.BackgroundTransparency = 0.4
	back.BorderSizePixel = 0
	back.Parent = panel

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = METER_COLORS[meter]
	fill.BorderSizePixel = 0
	fill.Parent = back
	fills[meter] = fill
end

local prompt = makeLabel(gui, UDim2.fromOffset(300, 30), 22)
prompt.AnchorPoint = Vector2.new(0.5, 0.5)
prompt.Position = UDim2.fromScale(0.5, 0.68)
prompt.Visible = false

local holdBack = Instance.new("Frame")
holdBack.AnchorPoint = Vector2.new(0.5, 0)
holdBack.Position = UDim2.new(0.5, 0, 0.68, 20)
holdBack.Size = UDim2.fromOffset(140, 6)
holdBack.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
holdBack.BackgroundTransparency = 0.4
holdBack.BorderSizePixel = 0
holdBack.Visible = false
holdBack.Parent = gui

local holdFill = Instance.new("Frame")
holdFill.Size = UDim2.fromScale(0, 1)
holdFill.BackgroundColor3 = TEXT_COLOR
holdFill.BorderSizePixel = 0
holdFill.Parent = holdBack

local deathLabel = makeLabel(gui, UDim2.fromOffset(400, 60), 42)
deathLabel.AnchorPoint = Vector2.new(0.5, 0.5)
deathLabel.Position = UDim2.fromScale(0.5, 0.4)
deathLabel.TextColor3 = LOW_COLOR
deathLabel.Visible = false

--------------------------------------------------------------------------------
-- Foraging
--------------------------------------------------------------------------------

local foraging = false
local forageStartedAt = 0
local promptKind = nil -- "Food", "Water" or nil, from the last range check
local nextPromptCheck = 0

local function aliveOnGround()
	return Bird.hasRoot() and Bird.humanoid ~= nil and Bird.humanoid.Health > 0
		and Bird.state == Bird.State.Grounded
end

-- Called by BirdInput: true when the forage key goes down, false when it comes up or is unbound
function Bird.requestForage(down)
	if down then
		if foraging or not aliveOnGround() then return end
		if not Shared.pickSource(player, Bird.root.Parent, Bird.root) then return end
		foraging = true
		forageStartedAt = os.clock()
		forageStartRemote:FireServer()
	elseif foraging then
		foraging = false
		forageStopRemote:FireServer()
	end
end

forageResult.OnClientEvent:Connect(function(kind)
	if kind and foraging then
		forageStartedAt = os.clock() -- the server keeps going while the key is held
	else
		foraging = false
	end
end)

function Bird.requestDebugDrain()
	if Bird.debug then
		debugDrain:FireServer()
		print("[Survival] meters set to " .. Tuning.DEBUG_DRAIN_TO)
	end
end

--------------------------------------------------------------------------------
-- Death
--------------------------------------------------------------------------------

local deathShownAt = -math.huge

deathCause.OnClientEvent:Connect(function(meter)
	deathLabel.Text = Tuning.DEATH_TEXT[meter] or "You died"
	deathShownAt = os.clock()
end)

--------------------------------------------------------------------------------
-- Every frame
--------------------------------------------------------------------------------

local lastReportedState = nil

player.CharacterAdded:Connect(function()
	lastReportedState = nil -- report again for the new character
	foraging = false
end)

local function forageKeyText()
	local inputType = UserInputService:GetLastInputType()
	if inputType == Enum.UserInputType.Touch then return "Peck" end
	if inputType.Name:find("Gamepad") then return "B" end
	return "E"
end

RunService.RenderStepped:Connect(function()
	-- Flight state
	if Bird.state ~= lastReportedState then
		lastReportedState = Bird.state
		stateReport:FireServer(Bird.state)
	end

	-- Bars and day
	for meter, fill in fills do
		local value = player:GetAttribute(meter) or Tuning.MAX
		fill.Size = UDim2.fromScale(math.clamp(value / Tuning.MAX, 0, 1), 1)
		fill.BackgroundColor3 = if value < Tuning.LOW then LOW_COLOR else METER_COLORS[meter]
	end
	local spawnTime = player:GetAttribute("SpawnTime")
	if spawnTime then
		local day = math.floor((workspace:GetServerTimeNow() - spawnTime) / (Tuning.DAY_LENGTH_MINUTES * 60)) + 1
		dayLabel.Text = "Day " .. day
	end

	-- Prompt
	local now = os.clock()
	if now >= nextPromptCheck then
		nextPromptCheck = now + PROMPT_CHECK_INTERVAL
		promptKind = nil
		if aliveOnGround() then
			promptKind = Shared.pickSource(player, Bird.root.Parent, Bird.root)
		end
	end
	if foraging and not aliveOnGround() then
		Bird.requestForage(false)
	end

	local kind = promptKind
	prompt.Visible = kind ~= nil or foraging
	if prompt.Visible then
		local verb = if kind == "Water" then "Drink" else "Eat"
		prompt.Text = foraging and (verb .. "...") or string.format("[%s] %s", forageKeyText(), verb)
	end
	holdBack.Visible = foraging
	if foraging then
		holdFill.Size = UDim2.fromScale(math.clamp((now - forageStartedAt) / Tuning.FORAGE_HOLD_TIME, 0, 1), 1)
	end

	-- Death cause
	deathLabel.Visible = now - deathShownAt < DEATH_TEXT_TIME
end)

return {} -- a ModuleScript must return exactly one value
