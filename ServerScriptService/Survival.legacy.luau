-- Survival (Script)
-- Owns the food, water and rest meters. They are attributes on each Player (Food, Water, Rest,
-- SpawnTime), so clients can read them but only the server changes them. When one hits 0 the bird dies.
--
-- Also runs the FoodSource bushes and checks every eat or drink request. The client only shows the
-- prompt; this script decides. Settings are in ReplicatedStorage.SurvivalTuning.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")

local Tuning = require(ReplicatedStorage:WaitForChild("SurvivalTuning"))
local Shared = require(ReplicatedStorage:WaitForChild("SurvivalShared"))

--------------------------------------------------------------------------------
-- Remotes (made here, so nothing has to be created by hand in Studio)
--------------------------------------------------------------------------------

local remotes = Instance.new("Folder")
remotes.Name = "SurvivalRemotes"

local function makeRemote(name)
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = remotes
	return remote
end

local stateReport = makeRemote("StateReport")   -- client -> server: the bird's flight state
local forageStart = makeRemote("ForageStart")   -- client -> server: forage key pressed
local forageStop = makeRemote("ForageStop")     -- client -> server: forage key released
local forageResult = makeRemote("ForageResult") -- server -> client: "Food", "Water", or nil when foraging stopped
local deathCause = makeRemote("DeathCause")     -- server -> client: which meter ran out
local debugDrain = makeRemote("DebugDrain")     -- client -> server: Studio-only meter drain

remotes.Parent = ReplicatedStorage -- parented last, so clients see every remote at once

--------------------------------------------------------------------------------
-- Per-player data the client can't see
--------------------------------------------------------------------------------

-- player -> {state = reported flight state, forage = token of the running forage or nil, dead = bool}
local data = {}

local function getAliveParts(player)
	local character = player.Character
	if not character then return nil end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root or humanoid.Health <= 0 then return nil end
	return character, humanoid, root
end

local function addToMeter(player, meter, amount)
	local value = player:GetAttribute(meter) or Tuning.MAX
	player:SetAttribute(meter, math.clamp(value + amount, 0, Tuning.MAX))
end

--------------------------------------------------------------------------------
-- Bushes
--------------------------------------------------------------------------------

local berryLists = setmetatable({}, {__mode = "k"})     -- bush -> its berry parts, in a fixed order
local berryTransparency = setmetatable({}, {__mode = "k"}) -- berry part -> its original Transparency
local refilling = setmetatable({}, {__mode = "k"})      -- bush -> true while its refill timer runs

local function updateBerries(bush)
	local berries = berryLists[bush]
	if not berries or #berries == 0 then return end
	local servings = Shared.bushSetting(bush, "Servings")
	local left = bush:GetAttribute("ServingsLeft") or 0
	local visible = math.ceil(#berries * left / servings)
	for i, berry in berries do
		berry.Transparency = if i <= visible then berryTransparency[berry] else 1
	end
end

local function setupBush(bush)
	if not (bush:IsA("BasePart") or bush:IsA("Model")) then
		warn("Survival: " .. bush:GetFullName() .. " is tagged " .. Tuning.BUSH_TAG .. " but isn't a Part or Model")
		return
	end

	local berries = {}
	local folder = bush:FindFirstChild(Tuning.BERRIES_FOLDER)
	if folder then
		for _, part in folder:GetDescendants() do
			if part:IsA("BasePart") then
				table.insert(berries, part)
				berryTransparency[part] = part.Transparency
			end
		end
	end
	berryLists[bush] = berries

	bush:SetAttribute("ServingsLeft", Shared.bushSetting(bush, "Servings"))
	updateBerries(bush)
end

-- Takes one serving. Returns the food it gives, or nil if the bush is empty
local function eatFromBush(bush)
	local left = bush:GetAttribute("ServingsLeft") or 0
	if left <= 0 then return nil end
	left -= 1
	bush:SetAttribute("ServingsLeft", left)
	updateBerries(bush)

	if left == 0 and not refilling[bush] then
		refilling[bush] = true
		task.delay(Shared.bushSetting(bush, "RefillTime"), function()
			refilling[bush] = nil
			if bush.Parent then
				bush:SetAttribute("ServingsLeft", Shared.bushSetting(bush, "Servings"))
				updateBerries(bush)
			end
		end)
	end
	return Shared.bushSetting(bush, "FoodPerServing")
end

CollectionService:GetInstanceAddedSignal(Tuning.BUSH_TAG):Connect(setupBush)
for _, bush in CollectionService:GetTagged(Tuning.BUSH_TAG) do
	setupBush(bush)
end

--------------------------------------------------------------------------------
-- Foraging
-- The server does the timing: every FORAGE_HOLD_TIME while the key is held it checks again that the
-- bird is alive, on the ground and in range, then gives one bite or sip.
--------------------------------------------------------------------------------

-- One bite or sip. Returns "Food", "Water", or nil if nothing could be eaten or drunk
local function forageOnce(player, d)
	local character, _, root = getAliveParts(player)
	if not character or d.dead or d.state ~= "Grounded" then return nil end

	local kind, bush = Shared.pickSource(player, character, root)
	if kind == "Food" then
		local amount = eatFromBush(bush)
		if not amount then return nil end
		addToMeter(player, "Food", amount)
	elseif kind == "Water" then
		addToMeter(player, "Water", Tuning.WATER_PER_DRINK)
	end
	return kind
end

forageStart.OnServerEvent:Connect(function(player)
	local d = data[player]
	if not d or d.forage then return end
	local token = {}
	d.forage = token

	task.spawn(function()
		while d.forage == token do
			task.wait(Tuning.FORAGE_HOLD_TIME)
			if d.forage ~= token or not player.Parent then return end -- released, died or left meanwhile
			local kind = forageOnce(player, d)
			forageResult:FireClient(player, kind)
			if not kind then
				d.forage = nil
				return
			end
		end
	end)
end)

forageStop.OnServerEvent:Connect(function(player)
	local d = data[player]
	if d then d.forage = nil end
end)

--------------------------------------------------------------------------------
-- Flight state
-- Attributes the client sets never reach the server, so the client reports its state with a remote.
-- Trusted loosely for now: it only changes whether rest drains or refills.
--------------------------------------------------------------------------------

stateReport.OnServerEvent:Connect(function(player, state)
	local d = data[player]
	if not d or type(state) ~= "string" then return end
	if Tuning.FLIGHT_STATES[state] or Tuning.GROUND_STATES[state] then
		d.state = state
	end
end)

debugDrain.OnServerEvent:Connect(function(player)
	if not RunService:IsStudio() then return end
	for _, meter in Tuning.METERS do
		player:SetAttribute(meter, Tuning.DEBUG_DRAIN_TO)
	end
end)

--------------------------------------------------------------------------------
-- Meters
--------------------------------------------------------------------------------

local function kill(player, d, humanoid, meter)
	d.dead = true
	d.forage = nil
	deathCause:FireClient(player, meter)
	humanoid.Health = 0
end

local function updatePlayer(player, d, dt)
	if d.dead then return end
	local _, humanoid, root = getAliveParts(player)
	if not humanoid then return end

	local max = Tuning.MAX
	addToMeter(player, "Food", -max / Tuning.FOOD_LASTS * dt)
	addToMeter(player, "Water", -max / Tuning.WATER_LASTS * dt)

	if Tuning.FLIGHT_STATES[d.state] then
		addToMeter(player, "Rest", -max / Tuning.REST_LASTS * dt)
	elseif d.state == "Grounded" then
		local vel = root.AssemblyLinearVelocity
		if Vector3.new(vel.X, 0, vel.Z).Magnitude < Tuning.REST_STILL_SPEED then
			addToMeter(player, "Rest", max / Tuning.REST_REFILL_TIME * dt)
		end
	end

	for _, meter in Tuning.METERS do
		if (player:GetAttribute(meter) or max) <= 0 then
			kill(player, d, humanoid, meter)
			return
		end
	end
end

local tickTimer = 0
RunService.Heartbeat:Connect(function(dt)
	tickTimer += dt
	if tickTimer < Tuning.TICK then return end
	local step = tickTimer
	tickTimer = 0
	for player, d in data do
		updatePlayer(player, d, step)
	end
end)

--------------------------------------------------------------------------------
-- Players
--------------------------------------------------------------------------------

local function onCharacterAdded(player, character)
	local d = data[player]
	if not d then return end
	for _, meter in Tuning.METERS do
		player:SetAttribute(meter, Tuning.MAX)
	end
	player:SetAttribute("SpawnTime", workspace:GetServerTimeNow())
	d.state = "Grounded"
	d.forage = nil
	d.dead = false

	local humanoid = character:WaitForChild("Humanoid")
	humanoid.Died:Connect(function()
		d.dead = true
		d.forage = nil
	end)
end

local function onPlayerAdded(player)
	data[player] = {state = "Grounded", forage = nil, dead = true} -- dead until the first character spawns
	for _, meter in Tuning.METERS do
		player:SetAttribute(meter, Tuning.MAX)
	end
	player.CharacterAdded:Connect(function(character)
		onCharacterAdded(player, character)
	end)
	if player.Character then
		onCharacterAdded(player, player.Character)
	end
end

Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end

Players.PlayerRemoving:Connect(function(player)
	data[player] = nil
end)
