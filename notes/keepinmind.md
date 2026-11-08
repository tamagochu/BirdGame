# Bird Flight: Project Notes

Paste this file, plus the current script from Studio, at the start of every new session.
Studio is the source of truth. If the pasted script and this file disagree, trust the script.

## Goal

A Roblox flying bird (LocalScript, `BirdFlight.client.lua`) that feels like a War Thunder plane
with mouse aim, but still believable for a bird. Feel matters more than realism.

## Controls

| Key | Action |
|---|---|
| F | Take off (flight ends only by landing) |
| Camera | The bird steers toward where the camera looks |
| A / D | Swing the heading left / right (70° from the camera direction) |
| Shift or W | Boost |
| Left Ctrl | Brake |
| Hold C | Free-look: camera moves, bird keeps its heading |

## What is built

- **Takeoff:** pitches up at least `TAKEOFF_PITCH`, starts at 8 studs/s and ramps to cruise.
- **Speed model:** thrust up to cruise/boost speed, gravity along the flight path, quadratic drag above thrust speed (terminal velocity).
- **Attitude:** the bird has a full 3D orientation (`orient`), so it can loop and fly inverted.
- **Loops:** if the camera target is more than 110° below the nose, the bird pulls through (back toward the ground), slowing at the top like a stall.
- **Leveling:** the bird rolls back feet-down after a manoeuvre, unless it is still pulling through a loop.
- **Landing:** raycast down after a grace period, bird stands upright and skids forward briefly.
- **Camera:** FOV widens when boosting and eases back after landing.
- **HUD:** orange text, bottom left, height above `SEA_LEVEL` over speed.

## Steering design (the tricky part)

The error to the camera target is measured two ways and blended:

- **Bird frame** (the bird's own axes): needed for loops, inverted and near-vertical flight.
- **World frame** (heading + elevation difference): used in normal upright flight, so A/D turns and looking backwards do **not** pitch the bird.

World-frame weight: `w = max(wFront, wLevel) * wUpright * wHoriz`

- `wFront`: target is ahead of the nose
- `wLevel`: camera is within `LOOP_MODE_ANGLE` of the bird's own height (so a level U-turn is just a turn)
- `wUpright`: bird is upright
- `wHoriz`: bird is not pointing near-vertical

Lessons learned:

- Measuring pitch only in the bird frame makes sideways or backwards targets read as huge pitch errors, so the nose kicks up.
- Steering by the camera's heading when it looks almost straight up/down is unreliable and can make the bird turn sideways during loop attempts. If that returns, fade world-frame yaw out when the camera is steep.
- Loops that start near the "push over vs pull through" boundary can flip-flop. A latch (stay committed to the loop until the nose is near the target) was tried but is not in the current script.

## Current tuning values

| Constant | Value |
|---|---|
| `CRUISE_SPEED` | 40 |
| `BOOST_SPEED` | 60 |
| `MIN_SPEED` / `MAX_SPEED` | 20 / 140 |
| `GRAVITY_ACCEL` | 35 |
| `DIVE_TERMINAL_SPEED` | 140 |
| `ACCEL` / `BRAKE_ACCEL` | 0.5 / 2 |
| `TURN_RESPONSE` | 4 |
| `MAX_PITCH_RATE` / `MAX_YAW_RATE` | 110° / 90° per s |
| `LOOP_THRESHOLD` | 110° |
| `LOOP_MODE_ANGLE` | 60° |
| `MIN_TURN_AUTHORITY` | 0.5 |
| `LEVEL_RESPONSE` | 2 |
| `MAX_ROLL_RECOVER_RATE` | 200° per s |
| `INVERTED_HOLD_ERROR` | 45° |
| `SIDE_STEER_ANGLE` | 70° |
| `MAX_BANK` / `BANK_PER_TURN_RATE` | 30° / 0.6 |
| `NORMAL_FOV` / `BOOST_FOV` / `FOV_RETURN_TIME` | 70 / 85 / 0.8 s |
| `GROUND_CHECK_DIST` | 4 |
| `TAKEOFF_GRACE` / `TAKEOFF_PITCH` | 1.5 s / 0.5 |
| `TAKEOFF_START_SPEED` / `TAKEOFF_RAMP_TIME` | 8 / 0.5 s |
| `SKID_TIME` / `SKID_SPEED_FACTOR` | 0.6 s / 0.5 |
| `SEA_LEVEL` | 0 |

## Scale

1 stud is about 0.28 m, so 1 stud/s is about 1 km/h. `GRAVITY_ACCEL = 35` is real gravity at this scale.
A peregrine dives at over 300 km/h, so 140 is a modest terminal speed.

## Map and loading

- Terrain size recommendation: about 4096 × 4096 studs (flat floor: height 64–128).
- Turn StreamingEnabled off to load everything at join (bigger load, no pop-in), or keep it on and raise `StreamingTargetRadius` / use `player:RequestStreamAroundAsync`.
- Generate tip: use Clear before generating a new seed; turn off the Water biome for a dry map.

## Manual test list (run after every steering change)

1. Spam A and D while level: no pitch kick.
2. Put the camera directly behind a level bird: it turns around, no pull-up.
3. Climb, then sweep the camera under the bird and stay centered: it loops, stalls at the top, dives.
4. After a loop, fly straight: it rolls back feet-down.
5. Boost, then land: smooth FOV return, skid forward.
6. Take off from the ground and land again right away.
7. Free-look (C): camera moves, bird holds heading.

## Ideas not built yet

- Force-based flight (thrust, gravity, drag, lift with stall), built in stages: speed model first, then an aim controller with control inputs, then roll-into-turn banking.
- Flapping as thrust with a stamina cost, and wing animation tied to flap effort.
- Half-roll move (real ravens roll inverted and back instead of looping).
- Mobile and gamepad input through `ContextActionService`.
- State machine for grounded / takeoff / gliding / looping / landing.
- HUD in km/h (multiply studs/s by about 1.008).

## Working notes for sessions

- One topic per session. Start a new chat when the topic changes or the conversation gets long.
- Change one thing at a time and save a version in Studio before touching steering.
- Test with the emulator and a low graphics setting before guessing at performance problems.