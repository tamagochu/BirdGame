-- BirdHud: the on-screen flight readout. It starts as soon as this module is required.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Tuning = require(script.Parent:WaitForChild("BirdTuning"))
local Bird = require(script.Parent:WaitForChild("BirdState"))
local State = Bird.State
local player = Players.LocalPlayer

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
	-- Debug: shows the current state while debug output is on
	function()
		return Bird.debug and "state: " .. Bird.state or ""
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
	local active = Bird.state ~= State.Grounded and Bird.hasRoot()
	gui.Enabled = active
	if not active then return end

	for i, getText in HUD_LINES do
		hudLabels[i].Text = getText()
	end
end)

return {} -- a ModuleScript must return exactly one value
