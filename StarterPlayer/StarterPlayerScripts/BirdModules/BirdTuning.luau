-- BirdTuning: every number and key you might want to adjust.

local Tuning = {}

-- Keys (gamepad / touch equivalents are bound in the input section)
Tuning.TOGGLE_KEY = Enum.KeyCode.F
Tuning.FREELOOK_KEY = Enum.KeyCode.C -- hold to look around without steering the bird
Tuning.LAND_KEY = Enum.KeyCode.Q     -- lands while flying and hops on the ground; unlike TOGGLE_KEY it never takes off
Tuning.DEBUG_KEY = Enum.KeyCode.Zero -- turns the debug output on and off (Output messages and the whole HUD)

-- Speed
Tuning.CRUISE_SPEED = 40      -- normal glide speed
Tuning.BOOST_SPEED = 60       -- speed while boosting
Tuning.MIN_SPEED = 10         -- slowest the bird can glide (while not braking)
Tuning.BRAKE_MIN_SPEED = 5    -- braking slows the bird down to this and no further (it keeps gliding forward, never stands still)
Tuning.MAX_SPEED = 140
Tuning.GRAVITY_ACCEL = 35     -- acceleration (studs/s^2) along the flight path when diving straight down; climbing slows you by the same rule
Tuning.DIVE_TERMINAL_SPEED = 140 -- terminal velocity of a straight vertical dive (shallower dives top out lower)
Tuning.ACCEL = 0.5            -- how quickly speed approaches the cruise/boost speed
Tuning.BRAKE_ACCEL = 1        -- how quickly braking slows you toward BRAKE_MIN_SPEED

-- Steering
Tuning.TURN_RESPONSE = 4      -- how strongly the bird turns toward the camera (higher = snappier)
Tuning.MAX_PITCH_RATE = math.rad(110) -- fastest the bird can pitch (rad/s); a half loop takes about 180/110 s
Tuning.MAX_YAW_RATE = math.rad(90)    -- fastest the bird can yaw (rad/s)
Tuning.MIN_TURN_AUTHORITY = 0.5       -- turning is sluggish at low speed (stall feel): authority = speed/CRUISE_SPEED, never below this
Tuning.SIDE_STEER_ANGLE = math.rad(70) -- how far A/D (left stick / thumbstick) swing the heading

-- Loops. Gliding becomes Looping only when the camera faces the OPPOSITE way (heading) AND is well
-- above or below the nose. Anything else is a plain turn or push-over, so flying up and down while
-- looking the same way never loops.
Tuning.LOOP_HEADING_ANGLE = math.rad(110)   -- camera heading must differ from the bird's heading by more than this...
Tuning.LOOP_ELEVATION_ANGLE = math.rad(60)  -- ...and the camera must be this far above/below the nose (otherwise it's a flat U-turn)
Tuning.LOOP_EXIT_ANGLE = math.rad(40)       -- Looping ends once the nose is this close to the camera target
Tuning.LOOP_CANCEL_ANGLE = math.rad(60)     -- ...or if the camera heading comes back to within this of the heading the loop started in
Tuning.LOOP_PULL_THRESHOLD = math.rad(110)  -- during a loop, a target more than this far below the nose is reached by pulling through, not pushing over
Tuning.LOOP_MAX_TIME = 6        -- safety net: a loop never lasts longer than this (seconds)...
Tuning.LOOP_COOLDOWN = 1.5      -- ...and then can't restart for this long

-- Leveling and banking
Tuning.LEVEL_RESPONSE = 2             -- how quickly the wings level out after turning/looping
Tuning.MAX_ROLL_RECOVER_RATE = math.rad(200) -- fastest the bird rolls back feet-down after a loop (rad/s)
Tuning.INVERTED_HOLD_ERROR = math.rad(45)    -- the bird may stay upside down only while it is still pulling through a turn this far from its target
Tuning.MAX_BANK = math.rad(30)
Tuning.BANK_PER_TURN_RATE = 0.6       -- radians of bank per (rad/s) of turning; raise for more lean
Tuning.BANK_RESPONSE = 6              -- how quickly the bank follows the turn

-- Camera
Tuning.NORMAL_FOV = 70
Tuning.BOOST_FOV = 75
Tuning.FOV_RETURN_TIME = 0.8   -- seconds for the FOV to ease back to normal after landing
Tuning.FOV_RESPONSE = 5        -- how quickly the FOV follows boost while flying

-- Takeoff and landing
Tuning.GROUND_CHECK_DIST = 4   -- how far below the bird counts as "ground" (raise if it doesn't land, lower if it lands too early)
Tuning.TAKEOFF_GRACE = 1.5     -- length of the Takeoff state in seconds: no landing check and no loops until it ends (must cover the slow climb)
Tuning.TAKEOFF_PITCH = 0.5     -- minimum upward pitch of the takeoff direction
Tuning.TAKEOFF_FORWARD_TIME = 1.0 -- seconds into Takeoff during which the camera can't pull the bird below the horizon (keep below TAKEOFF_GRACE)
Tuning.TAKEOFF_START_SPEED = 8 -- speed right when pressing F
Tuning.TAKEOFF_RAMP_TIME = 0.5 -- seconds to accelerate from the start speed up to cruise speed (keep below TAKEOFF_GRACE)
Tuning.SKID_TIME = 0.6         -- length of the Landing state: seconds the bird slides after landing
Tuning.SKID_SPEED_FACTOR = 0.5 -- fraction of landing speed kept as skid speed (raise for a longer skid)
Tuning.APPROACH_SKID_SPEED_FACTOR = 1 -- same, after a targeted landing (1 = no sudden change of speed at touchdown)

-- All landing settings live in this table
local Land = {}
Tuning.Land = Land

-- Landing targeting (aim at a landable surface)
Land.TAG = "Perch"             -- CollectionService tag for landable parts (a Part, or a Model/Folder holding parts)
Land.MATERIALS = {             -- terrain materials that count as landable
	[Enum.Material.Grass] = true,
	[Enum.Material.Mud] = true,
	[Enum.Material.Sand] = true,
	[Enum.Material.Ground] = true,
	[Enum.Material.Rock] = true,
	[Enum.Material.Snow] = true,
}
Land.TARGET_RANGE = 100      -- max aim distance in studs
Land.MAX_SLOPE = math.rad(35)  -- max surface tilt from flat
Land.SNAP_ANGLE = math.rad(12) -- aim-snap cone half-angle around the camera look vector
Land.SNAP_RAYS = 8             -- extra rays per snap ring (two rings: half angle and full angle)
Land.TARGET_HZ = 20            -- how often the targeting raycasts run while flying
Land.GROUND_TARGET_HZ = 10     -- same, while standing or skidding (the bird moves slowly, so the marker can update less often)
Land.PERCH_SNAP_ANGLE = math.rad(20)   -- a tagged perch this close to the aim gets targeted, and beats the ground behind it
Land.PERCH_STICKY_BONUS = math.rad(6)  -- the perch already targeted counts as this much closer, so the marker doesn't drop off it
Land.PERCH_MAX_CANDIDATES = 4          -- how many of the best-scoring perches get the more expensive checks each scan
Land.PERCH_EDGE_INSET = 1              -- the marker stays at least this far from a perch's tips and sides
Land.PERCH_SPOT_TOLERANCE = 3          -- the real surface must be within this of the perch's top (or the spot is rejected)
Land.PERCH_LIST_REFRESH = 2            -- seconds between rebuilding the list of tagged parts
Land.MIN_AIR_TIME = 0.3       -- Land is ignored (and no marker shown) this long after takeoff starts
Land.SPOT_LIFT = 3             -- the standing-spot ray starts this far above the aimed point...
Land.SPOT_DROP = 30            -- ...and looks this far below it
Land.MARKER_COLOR = Color3.fromRGB(90, 220, 110)        -- the bird can reach this spot
Land.MARKER_BLOCKED_COLOR = Color3.fromRGB(230, 80, 70) -- landable surface, but no valid approach curve

-- Landing approach (the bezier curve flown after pressing Land)
-- The curve is a cubic bezier: P0 = bird, P1 = P0 + current heading, P2 = P3 - final approach direction,
-- P3 = where the root ends up when standing. P1/P2 handle lengths are fractions of the distance.
Land.START_HANDLE = 0.4        -- length of the P0->P1 handle (keeps the bird flying the way it already points)
Land.END_HANDLE = 0.7          -- length of the P2->P3 handle (longer = longer, flatter final approach)
Land.APPROACH_PITCH = math.rad(15) -- descent angle of the final approach into the spot
Land.MIN_DISTANCE = 20         -- targets closer than this (root to standing spot) can't be landed on
Land.FRONT_ANGLE = math.rad(70)  -- a target within this angle of the nose counts as "in front"...
Land.FRONT_MIN_DISTANCE = 3      -- ...and can be landed on from this close, instead of Land.MIN_DISTANCE...
Land.FRONT_RANGE = 30            -- ...and within this distance it also skips the Land.MAX_TURN_RATE check
Land.HOP_PITCH = math.rad(50)    -- how steeply the bird leaves the ground when hopping to a target
Land.MAX_TURN_ANGLE = math.rad(100) -- targets more than this away from the nose direction are rejected (too far behind)
Land.MAX_TURN_RATE = math.rad(140)  -- curve is rejected if it would turn the bird faster than this (rad/s) at the current speed
Land.PLAN_SAMPLES = 24         -- segments used for arc length, curvature and obstacle checks
Land.MIN_APPROACH_SPEED = 22   -- a bird slower than this (braking, hopping) speeds up to it early in the approach
Land.SPEED_UP_END = 0.4        -- fraction of the curve over which that speed-up happens
Land.HOP_FAR_SPEED = 40        -- top speed of a far hop (short hops use Land.MIN_APPROACH_SPEED)
Land.HOP_NEAR_DISTANCE = 25    -- hops shorter than this aren't sped up...
Land.HOP_FAR_DISTANCE = 70     -- ...and hops this long or longer get the full speed-up
Land.HOP_FAR_SLOWDOWN_START = 0.5 -- fraction of the curve a far hop flies before it starts slowing down
Land.TOUCHDOWN_SPEED = 10     -- speed at the end of the curve (the slowdown is spread over the whole curve)
Land.FLARE_START = 0.6         -- fraction of the curve where the nose starts lifting (flare)...
Land.FLARE_PITCH = Land.APPROACH_PITCH -- ...up to this much extra nose-up (equal to the descent angle = nose level at touchdown)
Land.TURN_SMOOTHING = 6        -- how quickly the bird's attitude follows the curve tangent
Land.BANK_LOOKAHEAD = 0.25     -- seconds ahead on the curve used to measure the turn for banking
Land.BANK_FADE_START = 0.7     -- fraction of the curve where the wings start leveling for touchdown
Land.GROUND_CHECK_START = 0.85 -- fraction of the curve after which touching the ground ends the approach early
Land.TOUCHDOWN_MARGIN = 0.3    -- that counts as touching when the root is within this of its standing height
Land.PATH_STIFFNESS = 6        -- how hard the bird is pulled back onto the curve if physics nudges it off
Land.MAX_PATH_ERROR = 12       -- if the bird ends up this far from the curve (hit something), the approach is cancelled
Land.PATH_RADIUS = 1.5         -- how wide a gap the approach needs: anything solid within this of the curve blocks it (lower = fewer red markers)

-- Perch edge guard (a bird standing on a Perch-tagged surface can't walk, jump or skid off it)
Tuning.PERCH_STAND_MARGIN = 0.6 -- the root within this of its standing height counts as standing on the surface below it
Tuning.PERCH_EDGE_MARGIN = 0.75 -- how far ahead of the root the guard looks for the edge (studs)
Tuning.PERCH_MAX_DROP = 2       -- a step down of up to this is allowed; anything deeper counts as falling off

-- Perch facing (on a branch the bird looks straight out from one of its long sides)
Tuning.PERCH_TURN_RESPONSE = 6     -- how quickly the bird turns to face its side of the branch
Tuning.PERCH_MAX_WIDTH = 10        -- perches wider than this (seen from above) aren't branches, so the bird turns normally on them
Tuning.PERCH_MIN_LENGTH_RATIO = 1.5 -- a perch must be at least this many times longer than wide to count as a branch
Tuning.PERCH_FACE_FLIP_MARGIN = 0.2 -- how far past straight along the branch the camera must turn before the bird swaps sides (stops flicker)

Tuning.SEA_LEVEL = 0          -- world Y that counts as height 0 on the HUD (set to your water level's Y)

return Tuning