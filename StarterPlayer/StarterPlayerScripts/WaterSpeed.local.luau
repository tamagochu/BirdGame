local Players = game:GetService("Players")
local player = Players.LocalPlayer

local NORMAL_SPEED = 16
local WATER_SPEED = 6

local function hookCharacter(character)
	local humanoid = character:WaitForChild("Humanoid")
	humanoid.StateChanged:Connect(function(_, newState)
		if newState == Enum.HumanoidStateType.Swimming then
			humanoid.WalkSpeed = WATER_SPEED
		elseif humanoid.WalkSpeed == WATER_SPEED then
			humanoid.WalkSpeed = NORMAL_SPEED
		end
	end)
end

if player.Character then
	hookCharacter(player.Character)
end
player.CharacterAdded:Connect(hookCharacter)
