# Bird Flight: Project Notes

Start here in a new session. Landing, hopping and perches are covered in `LandingMechanism.md`. The planned survival needs are in `survival.md`.
If these notes and the code disagree, trust the code. All tuning values are in `BirdTuning.luau`, so they are not repeated here.

## Goal

A Roblox flying bird that feels like a War Thunder plane with mouse aim, but is still believable for a bird. Feel matters more than realism.

## Working on this project

- Files sync with Roblox Studio through **Script Sync**: `.local.luau` = LocalScript, `.legacy.luau` = Script, plain `.luau` = ModuleScript, directory = Folder. New files on disk appear in Studio.
- No Luau compiler, linter or Roblox runtime is available from the command line here, so code can't be run outside Studio. Say so when something is untested. Red text in Studio's Output window is the real test.
- Python is not installed. For numeric simulations, compiled C# through PowerShell `Add-Type` works.
- Change one thing at a time. Steering is the most fragile part. A random-camera simulation once caught a spiral bug that normal play didn't, so simulate first if steering gets tricky.

## Luau and Roblox gotchas that already caused bugs

- A scope can have at most **200 local variables**. Exceeding it stops the script from compiling. This is why settings live in tables.
- A ModuleScript must **return exactly one value**, even if nothing uses it. A missing `return` stops every script that requires it.
- Spherecast ignores anything the sphere already overlaps where the cast starts.
- Attributes set by a client never replicate to the server. Use a RemoteEvent (see `StateReport` in survival).

## Code layout

`StarterPlayer/StarterPlayerScripts/`

| File | Contents |
|---|---|
| `BirdFlight.local.luau` | Entry point: state machine, physics movers, approach flying, character lifecycle, muting the default running sound |
| `DayNightCycle.local.luau` | Moves `Lighting.ClockTime` from the server's clock, so all players share the time of day |
| `BirdModules/BirdTuning.luau` | Every setting and key. Landing settings are in the `Land` table |
| `BirdModules/BirdState.luau` | Shared mutable data (`Bird.state`, `Bird.speed`, `Bird.root`, `Bird.debug`...) and `setState` / `request*` slots |
| `BirdModules/BirdMath.luau` | Pure math helpers (`lerp`, `damp`, `smoothstep`...) |
| `BirdModules/BirdInput.luau` | All ContextActionService bindings and `inputState` |
| `BirdModules/BirdSteering.luau` | Attitude, loops, target direction, speed model |
| `BirdModules/BirdLanding.luau` | Targeting, marker, bezier curve, ground checks, perch edge guard |
| `BirdModules/BirdHud.luau` | Debug HUD. Add or remove entries in `HUD_LINES` |
| `BirdModules/BirdSurvival.luau` | Survival client: reports the flight state to the server, forage requests, survival HUD and prompt |

`ServerScriptService/`

| File | Contents |
|---|---|
| `BirdSetup.legacy.luau` | Hides the default character and welds a clone of `ReplicatedStorage.BirdModel` to the root part. The model needs a PrimaryPart |
| `Survival.legacy.luau` | Food, water and rest meters, death, `FoodSource` bushes, checks forage requests. Creates `ReplicatedStorage.SurvivalRemotes` |

`ReplicatedStorage/` (shared by server and client)

| File | Contents |
|---|---|
| `SurvivalTuning.luau` | Every survival setting, plus the day length used by `DayNightCycle` |
| `SurvivalShared.luau` | Range checks for bushes and water, used by both sides |

`BirdModel` also lives in ReplicatedStorage but is not a script, so it isn't on disk.

## Controls

| Action | Keyboard | Gamepad | Mobile |
|---|---|---|---|
| Take off (ground only) | F | A | "Fly" |
| Land on target / cancel approach (in the air) | Q | A | "Land" |
| Hop to target (ground only) | Q | X | "Hop" |
| Steer | Camera | Right stick | Touch-drag |
| Swing heading left / right | A / D | Left stick | Thumbstick |
| Boost | Shift / W | R2 | "Boost" |
| Brake | Left Ctrl | L2 | "Brake" |
| Free-look (hold) | C | R3 | "Look" |
| Eat / drink (hold, ground only) | E | B | "Peck" |
| Debug output on/off | 0 | | |
| Set survival meters low (debug on, Studio only) | 9 | | |

Debug output is off by default. It controls `[Land]` messages in Output and the whole HUD (speed, height, target, state).

## State machine

`Bird.state` holds the phase. `Bird.setState(new)` runs the old state's `exit`, then the new state's `enter`. One `RenderStepped` connection calls `states[Bird.state].update(dt)`. Anything that depends on the phase of flight checks the state, not separate flags.

| State | What it does | Leaves when |
|---|---|---|
| Grounded | Takeoff and hop bound, landing targeting, measures stand offset | F -> Takeoff; Q on a green target -> Approaching |
| Takeoff | Slow speed ramp, camera can't pull the nose down at first, no ground check, no loops | `TAKEOFF_GRACE` passes -> Gliding; Land on target -> Approaching |
| Gliding | Steering, speed model, ground check, targeting | Loop rule met -> Looping; ground -> Landing; Land on target -> Approaching |
| Looping | Bird-frame steering and pull-through | Nose near target, camera turns back, or timeout -> Gliding; ground -> Landing |
| Approaching | Flies the bezier curve, ignores steering, boost and brake | End of curve -> Landing; Land pressed or knocked off the path -> Gliding |
| Landing | Stands upright and skids. Takeoff and hop are available again | Skid ends -> Grounded |

- Death or respawn goes straight to Grounded.
- `beginFlight` runs when Takeoff starts. `endFlight` runs when leaving the flight states.
- Keep `TAKEOFF_FORWARD_TIME` and `TAKEOFF_RAMP_TIME` below `TAKEOFF_GRACE`.

## Flight model

- **Speed:** thrust up to cruise or boost speed, gravity along the flight path, quadratic drag above thrust speed. 1 stud is about 0.28 m, so 1 stud/s is about 1 km/h, and `GRAVITY_ACCEL = 35` is real gravity at this scale.
- **Attitude:** `Bird.orient` is a full 3D orientation, so the bird can loop and fly inverted. It rolls back feet-down afterwards unless still pulling through a loop.

### Steering (the tricky part)

The error to the camera target is measured two ways and blended:

- **Bird frame:** needed for loops, inverted and near-vertical flight.
- **World frame (heading + elevation):** used in upright flight, so A/D and looking backwards never pitch the bird.

World-frame weight fades with being inverted or near-vertical, and is 0 during a loop.

A loop starts only if the camera heading is opposite the bird's heading AND the camera is well above or below the nose. Once started, it is latched until the nose nears the target, the camera turns back, or `LOOP_MAX_TIME` passes.

Lessons:

- Pitch measured only in the bird frame makes sideways targets read as huge pitch errors, so the nose kicks up.
- A camera looking almost straight up or down has no usable heading. Its world yaw must fade out, and it can never start a loop.
- During a loop, the pull must not fade for off-to-the-side targets, or the bird spirals upward forever.

## Manual test list (after steering or state changes)

1. Spam A and D while level: no pitch kick.
2. Put the camera directly behind a level bird: it turns around without pulling up.
3. Climb and look steeply down without turning the camera around: it pushes over, no loop. Climb, turn the camera around and look up or down: it loops.
4. After a loop, fly straight: it rolls back feet-down.
5. Boost, then land: smooth FOV return and a skid.
6. Take off while looking straight down: flies forward about 1 s, then dives.
7. Free-look (C): camera moves, bird holds its heading.
8. Climb high, flick the camera around, then hold it down: the bird comes back down and never spirals up.
9. Press F during the skid: it takes off. Die while flying and while skidding: respawn is grounded and flying still works.

## Ideas not built yet

- Force-based flight (thrust, gravity, drag, lift with stall), built in stages.
- Flapping as thrust with a stamina cost, and wing animation tied to flap effort.
- HUD in km/h.
- Muting other players' running sounds. Only the local character's is muted now.
