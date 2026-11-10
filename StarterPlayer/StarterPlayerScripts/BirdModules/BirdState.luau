-- BirdState: the data shared by the flight modules. There is one table, and everyone reads and writes it.
-- setState and the request* functions are filled in by BirdFlight and BirdLanding when they load.

local State = {
	Grounded = "Grounded",
	Takeoff = "Takeoff",
	Gliding = "Gliding",
	Looping = "Looping",
	Approaching = "Approaching",
	Landing = "Landing",
}

local Bird = {
	State = State,
	IN_FLIGHT = {[State.Takeoff] = true, [State.Gliding] = true, [State.Looping] = true, [State.Approaching] = true},

	state = State.Grounded,
	stateEnteredAt = os.clock(),

	humanoid = nil,
	root = nil,

	orient = CFrame.identity,                  -- the bird's full 3D attitude (rotation only)
	currentDir = Vector3.new(0, 0, -1),        -- orient.LookVector
	speed = 0,
	takeoffFlat = Vector3.new(0, 0, -1),       -- horizontal heading chosen at takeoff
	birdHeading = Vector3.new(0, 0, -1),       -- last reliable horizontal heading of the nose
	lockedLook = nil,                          -- heading kept while free-look is held
	loopStartHeading = Vector3.new(0, 0, -1),
	loopCooldownUntil = 0,
	landTarget = nil,                          -- current landing target {hitPos, spot, normal, rootPos, plan}, or nil
	approachPlan = nil,                        -- the bezier curve being flown during Approaching
	debug = false,                             -- debug output on or off (Tuning.DEBUG_KEY toggles it)

	setState = nil,
	requestTakeoff = nil,
	requestHop = nil,
	requestLanding = nil,
	requestForage = nil,      -- filled in by BirdSurvival; called with true on key down, false on key up
	requestDebugDrain = nil,  -- filled in by BirdSurvival
}

function Bird.stateTime() -- seconds spent in the current state
	return os.clock() - Bird.stateEnteredAt
end

function Bird.hasRoot()
	return Bird.root ~= nil and Bird.root.Parent ~= nil
end

return Bird