local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local birdTemplate = ReplicatedStorage:WaitForChild("BirdModel")
local OFFSET = CFrame.new(0, -1, 0)

local function hideDefaultLook(character)
	local function hide(obj)
		-- Don't hide the bird itself
		if obj:FindFirstAncestor("BirdModel") or obj.Name == "BirdModel" then
			return
		end

		if obj:IsA("BasePart") and obj.Name ~= "HumanoidRootPart" then
			obj.Transparency = 1
		elseif obj:IsA("Decal") or obj:IsA("Texture") then
			obj.Transparency = 1
		elseif obj:IsA("Accessory") then
			obj:Destroy()
		end
	end

	for _, obj in character:GetDescendants() do
		hide(obj)
	end

	character.DescendantAdded:Connect(hide)
end

local function onCharacterAdded(character)
	print("BirdSetup: character added")

	local root = character:WaitForChild("HumanoidRootPart")
	hideDefaultLook(character)

	if not birdTemplate.PrimaryPart then
		warn("BirdSetup: BirdModel has no PrimaryPart! Set it in Properties.")
		return
	end

	local bird = birdTemplate:Clone()
	bird:PivotTo(root.CFrame * OFFSET)

	for _, part in bird:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = false
			part.CanCollide = false
			part.Massless = true
		end
	end

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = root
	weld.Part1 = bird.PrimaryPart
	weld.Parent = bird.PrimaryPart

	bird.Parent = character
	print("BirdSetup: bird attached")
end

local function onPlayerAdded(player)
	player.CharacterAdded:Connect(onCharacterAdded)
	if player.Character then
		onCharacterAdded(player.Character)
	end
end

Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end