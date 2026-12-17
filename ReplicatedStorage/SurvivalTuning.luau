-- SurvivalTuning: every survival setting (food, water, rest, bushes, day length).
-- Lives in ReplicatedStorage so the server and the client read the same values.

local Tuning = {}

-- Day/night ------------------------------------------------------------------
Tuning.DAY_LENGTH_MINUTES = 20 -- one full day in real time. DayNightCycle and the "Day N" counter both use this

-- Meters ---------------------------------------------------------------------
Tuning.METERS = {"Food", "Water", "Rest"} -- also the Player attribute names
Tuning.MAX = 100
Tuning.LOW = 25                -- bars turn red below this
Tuning.FULL_MARGIN = 1         -- can't eat or drink when the meter is above MAX minus this

Tuning.FOOD_LASTS = 6 * 60     -- seconds from full to empty
Tuning.WATER_LASTS = 4 * 60    -- seconds from full to empty
Tuning.REST_LASTS = 8 * 60     -- seconds of flying from full to empty. Rest doesn't drain on the ground
Tuning.REST_REFILL_TIME = 90   -- seconds standing still on the ground from empty to full
Tuning.REST_STILL_SPEED = 2    -- studs/s. Moving faster than this on the ground doesn't count as resting

-- Screen effects for low meters (client only). They jump to MIN when the meter drops below the
-- threshold, so the change is noticeable, then grow to MAX as the meter empties
Tuning.BLUR_BELOW = 25         -- food or water below this blurs the screen
Tuning.BLUR_MIN = 6            -- BlurEffect.Size just below the threshold
Tuning.BLUR_MAX = 16           -- BlurEffect.Size when food or water is empty
Tuning.DIM_BELOW = 25          -- rest below this dims the screen
Tuning.DIM_MIN = 0.08          -- how much darker (ColorCorrection brightness) just below the threshold
Tuning.DIM_MAX = 0.25          -- how much darker when rest is empty
Tuning.SCREEN_EFFECT_SMOOTHING = 0.5 -- seconds; how gently the effects fade in and out

Tuning.TICK = 0.2             -- how often the server updates the meters, in seconds

-- What the death message says for each empty meter
Tuning.DEATH_TEXT = {Food = "Starved", Water = "Dehydrated", Rest = "Exhausted"}

-- Flight states (must match BirdState.State). The client reports its state; the server only accepts these names
Tuning.FLIGHT_STATES = {Takeoff = true, Gliding = true, Looping = true, Approaching = true}
Tuning.GROUND_STATES = {Grounded = true, Landing = true}

-- Forage (eat or drink) ------------------------------------------------------
Tuning.FORAGE_KEY = Enum.KeyCode.E
Tuning.FORAGE_GAMEPAD = Enum.KeyCode.ButtonB
Tuning.FORAGE_HOLD_TIME = 1.5  -- seconds of holding per bite or sip. Keep holding to keep going
Tuning.FORAGE_RANGE = 4        -- studs from the bird's root to a bush's bounding box

-- Water ----------------------------------------------------------------------
Tuning.WATER_PER_DRINK = 40
Tuning.DRINK_RANGE = 3         -- radius of the ring of rays looking for water around the bird
Tuning.WATER_RAY_COUNT = 8     -- rays in the ring (plus one straight down from the bird)
Tuning.WATER_RAY_LENGTH = 8    -- how far down each ray looks

-- Bushes ---------------------------------------------------------------------
-- A Part or Model with this tag is a bush. Its own attributes override these defaults
Tuning.BUSH_TAG = "FoodSource"
Tuning.BUSH_DEFAULTS = {
	Servings = 3,              -- bites before it's empty
	FoodPerServing = 35,
	RefillTime = 120,          -- seconds after it empties until it's full again
}
Tuning.BERRIES_FOLDER = "Berries" -- optional child folder; its parts hide as servings are eaten

-- Debug ----------------------------------------------------------------------
Tuning.DEBUG_DRAIN_KEY = Enum.KeyCode.Nine -- with debug on (key 0), sets all meters to DEBUG_DRAIN_TO. Studio only
Tuning.DEBUG_DRAIN_TO = 15

return Tuning
