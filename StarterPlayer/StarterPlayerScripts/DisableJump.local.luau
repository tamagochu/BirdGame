local Players = game:GetService("Players")
local player = Players.LocalPlayer

local function disableJump(character)
    local humanoid = character:WaitForChild("Humanoid")
    humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
    humanoid.Jump = false
end

player.CharacterAdded:Connect(disableJump)
if player.Character then
    task.spawn(disableJump, player.Character)
end
