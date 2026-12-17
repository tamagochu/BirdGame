local Players = game:GetService("Players")

local function disableJump(character)
    local humanoid = character:WaitForChild("Humanoid")
    humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
    humanoid.Jump = false
end

local function onPlayerAdded(player)
    player.CharacterAdded:Connect(disableJump)
    if player.Character then
        task.spawn(disableJump, player.Character)
    end
end

Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
    onPlayerAdded(player)
end
