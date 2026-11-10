-- DayNightCycle (LocalScript)
-- Moves the time of day forward. It uses the server's clock, so every player sees the same time
-- without the server having to send updates. To test one hour, replace the line inside the function
-- with something like: Lighting.ClockTime = 17

local Lighting = game:GetService("Lighting")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- How long one full day lasts in real time. Shared with the survival "Day N" counter
local DAY_LENGTH_MINUTES = require(ReplicatedStorage:WaitForChild("SurvivalTuning")).DAY_LENGTH_MINUTES
local HOURS_PER_SECOND = 24 / (DAY_LENGTH_MINUTES * 60)

-- Sun rays through the day, as {hour, value}. Blends between entries; hours must be in order.
local SUN_RAY_INTENSITY_KEYS = {
	{0, 0},
	{5, 0},
	{7, 0.3},    -- sunrise: strong
	{12, 0.05},  -- midday: subtle
	{17.5, 0.3}, -- sunset: strong
	{19, 0},
	{24, 0},
}

local SUN_RAY_SPREAD_KEYS = {
	{0, 0.6},
	{7, 0.6},
	{12, 0.3},
	{17, 0.6},
	{24, 0.6},
}

local function valueAtHour(keys, hour)
	for i = 1, #keys - 1 do
		local a, b = keys[i], keys[i + 1]
		if hour <= b[1] then
			return a[2] + (b[2] - a[2]) * (hour - a[1]) / (b[1] - a[1])
		end
	end
	return 0
end

RunService.RenderStepped:Connect(function()
	Lighting.ClockTime = (workspace:GetServerTimeNow() * HOURS_PER_SECOND) % 24

	local sunRays = Lighting:FindFirstChildOfClass("SunRaysEffect")
	if sunRays then
		sunRays.Intensity = valueAtHour(SUN_RAY_INTENSITY_KEYS, Lighting.ClockTime)
		sunRays.Spread = valueAtHour(SUN_RAY_SPREAD_KEYS, Lighting.ClockTime)
	end
end)
