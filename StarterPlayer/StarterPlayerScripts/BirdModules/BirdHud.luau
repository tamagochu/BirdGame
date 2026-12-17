-- BirdHud: the on-screen flight readout. It starts as soon as this module is required.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Tuning = require(script.Parent:WaitForChild("BirdTuning"))
local SurvivalTuning = require(ReplicatedStorage:WaitForChild("SurvivalTuning"))
local Bird = require(script.Parent:WaitForChild("BirdState"))
local player = Players.LocalPlayer

-- Debug HUD: plain orange text in the top right, shown while debug output is on (Tuning.DEBUG_KEY).
-- Add/remove entries in HUD_LINES to change what's shown; they stack top to bottom.
local HUD_COLOR = Color3.fromRGB(255, 140, 60)
local HUD_LINE_HEIGHT = 38 -- vertical spacing between lines

local gui = Instance.new("ScreenGui")
gui.Name = "FlightSpeedUI"
gui.ResetOnSpawn = false
gui.Enabled = false
gui.Parent = player:WaitForChild("PlayerGui")

local hud = Instance.new("Frame")
hud.AnchorPoint = Vector2.new(1, 0)
hud.Position = UDim2.new(1, -30, 0, 30)
hud.BackgroundTransparency = 1
hud.Parent = gui

-- Each entry: a function that returns the text for that line, called every frame while shown
local HUD_LINES = {
	function()
		return string.format("speed: %d", math.floor(Bird.root.AssemblyLinearVelocity.Magnitude + 0.5))
	end,
	function()
		-- Height above sea level (negative below it)
		return string.format("height: %d", math.floor(Bird.root.Position.Y - Tuning.SEA_LEVEL + 0.5))
	end,
	function()
		if not Bird.landTarget then return "target: -" end
		return string.format("target: %d", math.floor((Bird.landTarget.rootPos - Bird.root.Position).Magnitude + 0.5))
	end,
	function()
		return "state: " .. Bird.state
	end,
	function()
		-- Days survived this life; SpawnTime is set by the server's Survival script
		local spawnTime = player:GetAttribute("SpawnTime")
		if not spawnTime then return "day: -" end
		local dayLength = SurvivalTuning.DAY_LENGTH_MINUTES * 60
		return string.format("day: %d", math.floor((workspace:GetServerTimeNow() - spawnTime) / dayLength) + 1)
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
	textLabel.TextXAlignment = Enum.TextXAlignment.Right
	textLabel.Text = ""
	textLabel.Parent = hud
	table.insert(hudLabels, textLabel)
end

hud.Size = UDim2.fromOffset(280, #HUD_LINES * HUD_LINE_HEIGHT)

RunService.RenderStepped:Connect(function()
	local active = Bird.debug and Bird.hasRoot()
	gui.Enabled = active
	if not active then return end

	for i, getText in HUD_LINES do
		hudLabels[i].Text = getText()
	end
end)

return {} -- a ModuleScript must return exactly one value
