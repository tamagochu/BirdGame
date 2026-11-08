# Bird Flight: Project Notes

Paste this file, plus the current script from Studio, at the start of every new session.
Studio is the source of truth. If the pasted script and this file disagree, trust the script.

## Goal

A Roblox flying bird (LocalScript, `BirdFlight.client.lua`) that feels like a War Thunder plane
with mouse aim, but still believable for a bird. Feel matters more than realism.

## Controls

| Key | Action |
|---|---|
Input goes through `ContextActionService` (touch buttons appear on mobile only). A/D swing reads the PlayerModule move vector, so it works on keyboard, gamepad stick and mobile thumbstick.

| Action | Keyboard | Gamepad | Mobile |
|---|---|---|---|
| Take off (flight ends only by landing) | F | A | "Fly" button |
| Steer | Camera | Right stick moves camera | Touch-drag moves camera |
| Swing heading left / right (70° from camera) | A / D | Left stick | Left thumbstick |
| Boost | Shift / W | R2 | "Boost" button |
| Brake | Left Ctrl | L2 | "Brake" button |
| Free-look (hold): camera moves, bird keeps heading | C | R3 | "Look" button |

## What is built

- **Takeoff:** pitches up at least `TAKEOFF_PITCH`, starts at 8 studs/s and ramps to cruise. For `TAKEOFF_FORWARD_TIME` a camera below the horizon only steers the heading, so looking down at takeoff flies forward first instead of somersaulting.
- **Speed model:** thrust up to cruise/boost speed, gravity along the flight path, quadratic drag above thrust speed (terminal velocity).
- **Attitude:** the bird has a full 3D orientation (`orient`), so it can loop and fly inverted.
- **Loops:** a loop starts only if the camera heading is more than `LOOP_HEADING_ANGLE` (110°) away from the bird's heading AND the camera is more than `LOOP_ELEVATION_ANGLE` (60°) above/below the nose. Flying up and down with the camera facing the same way never loops; the bird pushes over or pulls up. During a loop the pitch pull is not faded for off-plane targets and yaw is reduced until the target is in front (this fixed a spiral where the bird circled upward forever); a safety timeout (`LOOP_MAX_TIME` 6 s, then `LOOP_COOLDOWN` 1.5 s) also ends any loop. Once started, a latch keeps the loop going (pulling through, slowing at the top like a stall) until the nose is within `LOOP_EXIT_ANGLE` of the target, or the camera heading comes back within `LOOP_CANCEL_ANGLE` of the loop's start heading.
- **Leveling:** the bird rolls back feet-down after a manoeuvre, unless it is still pulling through a loop.
- **Landing:** raycast down after a grace period, bird stands upright and skids forward briefly.
- **Camera:** FOV widens when boosting and eases back after landing.
- **State machine:** the bird is always in exactly one of Grounded, Takeoff, Gliding, Looping, Landing (see "State machine" below).
- **Code layout:** one script, sections in order: tuning, state, input, math helpers, steering (`updateLoopTransitions`, `updateAttitude`, `getTargetDir`), speed, flight movers, state machine, HUD, character lifecycle.
- **HUD:** orange text, bottom left, speed over height above `SEA_LEVEL`. Lines are defined in `HUD_LINES` (one function per line, stacked top to bottom).

## State machine

`state` holds the current phase; `setState(new)` runs the old state's `exit`, then the new state's `enter`. A single `RenderStepped` connection calls `states[state].update(dt)`. Takeoff, Gliding and Looping share one `flightUpdate`. Flight setup (`beginFlight`: movers, flight controls, takeoff direction) runs when Takeoff starts; flight teardown (`endFlight`: movers, flight controls, FOV tween) runs whenever the bird leaves the three flight states.

| State | What it owns | Leaves when |
|---|---|---|
| Grounded | Takeoff control bound, HUD hidden | Fly pressed -> Takeoff |
| Takeoff | Slow speed ramp, camera can't pull the nose below the horizon, no landing check, no loops | `TAKEOFF_GRACE` passes -> Gliding |
| Gliding | World-frame steering, thrust/gravity/drag, landing check | Loop rule met -> Looping; ground hit -> Landing |
| Looping | Bird-frame steering, pull-through, `LOOP_MAX_TIME` | Nose near target, camera turns back, or timeout -> Gliding; ground hit -> Landing |
| Landing | Stand upright, skid forward (`SKID_TIME`), takeoff control available again | Skid ends -> Grounded; Fly pressed -> Takeoff |

Death or respawn sends any state straight to Grounded (no skid). Boost, brake and free-look are inputs, not states. Add new behaviour by checking `state` (for example wing animation per state) or by adding a state with enter/exit/update hooks.

Differences from the pre-state-machine script: loops can no longer start during Takeoff (the first `TAKEOFF_GRACE` seconds); the skid runs on `RenderStepped` instead of `Heartbeat`; `TAKEOFF_FORWARD_TIME` and `TAKEOFF_RAMP_TIME` now end with Takeoff, so keep them below `TAKEOFF_GRACE`.

The `state:` debug line in `HUD_LINES` is currently enabled; comment it out to hide it.

## Steering design (the tricky part)

The error to the camera target is measured two ways and blended:

- **Bird frame** (the bird's own axes): needed for loops, inverted and near-vertical flight.
- **World frame** (heading + elevation difference): used in normal upright flight, so A/D turns and looking backwards do **not** pitch the bird.

World-frame weight: `w = wUpright * wHoriz`, and `w = 0` while a loop is committed.

- `wUpright`: bird is upright
- `wHoriz`: bird is not pointing near-vertical

The loop decision is separate from the frame blend (`updateLoopState`): it uses the world heading difference between the bird and the camera target, so it no longer depends on how steeply the bird is pitched. A camera looking almost straight up/down has no usable heading, so it can never start a loop and its world yaw is faded out.

Lessons learned:

- Measuring pitch only in the bird frame makes sideways or backwards targets read as huge pitch errors, so the nose kicks up.
- Steering by the camera's heading when it looks almost straight up/down is unreliable and can make the bird turn sideways during loop attempts. If that returns, fade world-frame yaw out when the camera is steep.
- The old rule "target more than 110° below the nose means pull through" looped whenever the bird was pitched steeply up and the camera swung down, even with the same heading. Replaced by the heading + elevation rule and a latch (now in the script).

## Current tuning values

| Constant | Value |
|---|---|
| `CRUISE_SPEED` | 40 |
| `BOOST_SPEED` | 60 |
| `MIN_SPEED` / `MAX_SPEED` | 10 / 140 |
| `BRAKE_MIN_SPEED` | 5 (braking never goes below this, so the bird keeps gliding forward) |
| `GRAVITY_ACCEL` | 35 |
| `DIVE_TERMINAL_SPEED` | 140 |
| `ACCEL` / `BRAKE_ACCEL` | 0.5 / 2 |
| `TURN_RESPONSE` | 4 |
| `MAX_PITCH_RATE` / `MAX_YAW_RATE` | 110° / 90° per s |
| `LOOP_HEADING_ANGLE` / `LOOP_ELEVATION_ANGLE` | 110° / 60° |
| `LOOP_EXIT_ANGLE` / `LOOP_CANCEL_ANGLE` | 40° / 60° |
| `LOOP_PULL_THRESHOLD` | 110° |
| `LOOP_MAX_TIME` / `LOOP_COOLDOWN` | 6 s / 1.5 s |
| `MIN_TURN_AUTHORITY` | 0.5 |
| `LEVEL_RESPONSE` | 2 |
| `MAX_ROLL_RECOVER_RATE` | 200° per s |
| `INVERTED_HOLD_ERROR` | 45° |
| `SIDE_STEER_ANGLE` | 70° |
| `MAX_BANK` / `BANK_PER_TURN_RATE` | 30° / 0.6 |
| `NORMAL_FOV` / `BOOST_FOV` / `FOV_RETURN_TIME` | 70 / 75 / 0.8 s |
| `GROUND_CHECK_DIST` | 4 |
| `TAKEOFF_GRACE` (length of Takeoff) / `TAKEOFF_PITCH` / `TAKEOFF_FORWARD_TIME` | 1.5 s / 0.5 / 1.0 s |
| `TAKEOFF_START_SPEED` / `TAKEOFF_RAMP_TIME` | 8 / 0.5 s |
| `SKID_TIME` (length of Landing) / `SKID_SPEED_FACTOR` | 0.6 s / 0.5 |
| `SEA_LEVEL` | 0 |

## Scale

1 stud is about 0.28 m, so 1 stud/s is about 1 km/h. `GRAVITY_ACCEL = 35` is real gravity at this scale.
A peregrine dives at over 300 km/h, so 140 is a modest terminal speed.

## Map and loading

- Terrain size recommendation: about 4096 × 4096 studs (flat floor: height 64–128).
- Turn StreamingEnabled off to load everything at join (bigger load, no pop-in), or keep it on and raise `StreamingTargetRadius` / use `player:RequestStreamAroundAsync`.
- Generate tip: use Clear before generating a new seed; turn off the Water biome for a dry map.

## Tools

A Python port of the steering code (random camera fuzzing) caught the spiral bug: 22 of 600 random camera sequences ended stuck climbing before the fix, 0 after. If steering gets tricky again, ask for a simulation first.

## Manual test list (run after every steering change)

1. Spam A and D while level: no pitch kick.
2. Put the camera directly behind a level bird: it turns around, no pull-up.
3. Climb, then look steeply down WITHOUT turning the camera around: no loop, the bird pushes over into a dive. Then climb, turn the camera around and look up or down: it loops, stalls at the top, and continues the other way.
4. After a loop, fly straight: it rolls back feet-down.
5. Boost, then land: smooth FOV return, skid forward.
6. Take off from the ground and land again right away. Also take off while looking straight down: flies forward ~1 s, then dives.
7. Free-look (C): camera moves, bird holds heading.
8. Climb high, flick the camera between up and down (and sideways) for under a second, then hold it down: the bird must come back down, never spiral upward.
9. Press F during the skid right after landing: it takes off again. Die while flying and while skidding: respawn is grounded with the Fly control working.

## Ideas not built yet

- Force-based flight (thrust, gravity, drag, lift with stall), built in stages: speed model first, then an aim controller with control inputs, then roll-into-turn banking.
- Flapping as thrust with a stamina cost, and wing animation tied to flap effort.
- HUD in km/h (multiply studs/s by about 1.008).

## Working notes for sessions

- One topic per session. Start a new chat when the topic changes or the conversation gets long.
- Change one thing at a time and save a version in Studio before touching steering.
- Test with the emulator and a low graphics setting before guessing at performance problems.