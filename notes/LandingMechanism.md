# Bird Flight: Targeted Landing Mechanism

Design notes for a dedicated landing: aim at a landable surface, press the Fly button (F / gamepad A / mobile button), and the bird follows a smooth curve to it and sets down. **Status:** the groundwork (ground-check filtering fix, runtime standing-offset measurement, test map, targeting and marker) is finished. The curve, feasibility check, Approaching state and hop are not built yet. See "Recommended steps" for the current plan and "Open questions" for the answers that shaped it. Paste this file next to `keepinmind.md` and the current script at the start of the implementation session. If this file and the script disagree, trust the script.

## Goal

Aim at a landable surface (ground, branch, ledge), press the button, and the bird flies to it, slows, flares and settles onto it. It should be smooth and readable, never a crash or an orbit around the target. If the landing is not possible, the player gets clear feedback saying why.

## Decisions made

- **Two ways to mark a surface as landable**, both feeding one targeting function:
  - **Terrain by material:** a raycast hit on terrain is landable if `result.Material` is in `LAND_MATERIALS` (for example Grass, Mud, Sand, Ground; rock and snow excluded).
  - **Tagged parts for branches and ledges:** `CollectionService` tag `Perch` on a BasePart, or on a Model or Folder (all BaseParts inside count). Ground can also be covered with tagged parts if the material rule is not precise enough.
- **Aim = camera look vector with aim-snap.** The camera ray is the main aim. If it does not hit a valid surface, the nearest valid surface inside a cone of `LAND_SNAP_ANGLE` around it is used. This keeps it different from a plain cursor aim and makes thin branches and gamepad/touch aiming forgiving.
- **Input: reuse the takeoff button.** While flying, the same keys act as Land: F, gamepad A, and the mobile button (titled "Land" instead of "Fly", same position). The same button pressed again during the approach cancels it. Q is no longer used.
- **Navigation: approach B, a cubic Bezier curve.** Chosen to guarantee arrival and look like a real landing. Approach A (reusing the steering toward a point) is dropped.
- **Rejection with feedback.** If the landing is not feasible, the marker turns red and shows the reason: **"Too close"** or **"Too fast"** (a third, **"Blocked"**, is proposed below).
- **Dedicated hop:** Land is also accepted in **Takeoff**, so a bird standing on a perch can take off and land on a nearby perch. It is still ignored in Looping. A short lockout (`LAND_MIN_AIR_TIME`, about 0.3 s from the start of Takeoff) stops a double-tap on F from taking off and instantly landing or cancelling.
- **Custom rig, about 5 studs tall:** the standing height is **measured at runtime**, not computed from `HipHeight`. See "Standing offset".
- **No animations yet:** the flare is only the nose-up pitch blend in `orient`. The Approaching state keeps a clearly marked hook for wing animation later.
- The existing **Landing** state (touch the ground while gliding, then skid) stays as it is. Targeted landing is a separate path.

## Marking surfaces

- Marker parts (tagged invisible parts) must be: `Anchored = true`, `Transparency = 1`, `CanCollide = false`, `CanTouch = false`, **`CanQuery = true`** (raycasts skip parts with `CanQuery` off). Use a few large flat parts per area rather than many small ones. Tags are metadata and cost nothing; the raycasts are the only cost.
- The marker part only says "this area is landable". The bird stands on the real surface, found by a second raycast straight down from slightly above the hit point.
- Branches should have collision and enough width for the character to stand (see open questions).

## Targeting

Run each frame while in **Gliding or Takeoff** (throttling to about 20 Hz is fine if it costs too much):

1. Cast from the camera along its look vector, max range `LAND_TARGET_RANGE`, with the character and the target marker filtered out, water ignored.
2. A hit is **landable** if it is terrain with a material in `LAND_MATERIALS`, or the instance (or an ancestor) has the `Perch` tag.
3. If the centre ray is not landable, **aim-snap:** cast `LAND_SNAP_RAYS` extra rays on a ring at `LAND_SNAP_ANGLE` around the look vector (and optionally an inner ring). Of the landable hits, take the one whose direction is closest to the look vector.
4. Find the **standing spot**: cast down from slightly above the hit point and use that hit. The bird lands on top surfaces, never on the side of a branch.
5. Reject if the surface normal is more than `LAND_MAX_SLOPE` from straight up (no feedback needed, just no marker).
6. Run the **feasibility check** (below) and show the marker: green if feasible, red with the reason if not.

The root part's target position is the spot lifted by the **measured standing offset** (see below).

### Standing offset
The bird is a custom rig about 5 studs tall, so the `humanoid.HipHeight + root.Size.Y / 2` formula is not used. While Grounded, the script raycasts down from the root and stores the distance from the root to the surface. The landing uses that stored value, which works for any rig (R6, R15 or custom). Check `GROUND_CHECK_DIST` (4) against this measured offset: if the offset is under 4, normal skid landings trigger too early.

## Bezier curve landing

### What it is
A cubic Bezier is a smooth path defined by four control points. `curve(t)` returns a point for `t` from 0 to 1. The path starts at P0 heading toward P1 and ends at P3 arriving from the direction of P2. P1 and P2 only pull the path, it does not pass through them. If all four points are on one line, the curve is a straight line.

### Control points
- **P0:** the bird's position.
- **P1:** `P0 + birdHeading3D * handle1`. The curve leaves along the bird's current flight direction, so the handoff from Gliding is smooth.
- **P2:** `P3 - approachDir * handle2 + up * h`. The curve comes in along the approach direction, above the spot, so the last stretch is a shallow downward glide (`LAND_GLIDE_SLOPE`).
- **P3:** the standing spot (root position).
- `handle1` and `handle2` are fractions of the straight distance P0 to P3 (start with about 0.35 each).
- **approachDir:** for ground and wide surfaces, the horizontal direction from the bird to the spot. For thin branches, the branch's long axis, choosing the end direction closest to the bird's heading (can be added as polish).

### Following the curve
- On start, sample the curve into a table of `BEZIER_SAMPLES` points with cumulative arc length. Total length is `L`.
- Track distance travelled `s`. Convert `s` to `t` by lookup in the table, so speed along the path is steady regardless of how the curve is parameterised.
- **Speed profile** (constant deceleration): `v(s) = sqrt(vEnd^2 + (v0^2 - vEnd^2) * (L - s) / L)`, where `v0` is the speed at Q and `vEnd` is `SETTLE_SPEED`. Never go below `SETTLE_SPEED` until the last `LAND_ARRIVE_DIST` studs, then ease to a stop.
- **Movement:** keep the existing movers. Set `linearVelocity.VectorVelocity = tangent * v + (curvePoint - root.Position) * k` so the bird is pulled back onto the curve if physics nudges it.
- **Orientation:** `orient` is built from the tangent. Blend in `FLARE_PITCH` (nose up) over the last `FLARE_LENGTH` studs. Level the wings. Optional bank from curvature.
- Update `orient`, `currentDir` and `speed` every frame during the approach, so a cancel can hand straight back to Gliding.
- **Arrival:** at the end, place the character upright at the spot facing the approach heading, zero velocity, then Grounded. No skid.

### Feasibility check (done once, when the target is shown and again when the button is pressed)
Build the curve, then check, in this order:

1. **Too close (turn too sharp).** Sample the curve for its tightest curvature. The tightest turn radius is `1 / maxCurvature`. The bird's current turn radius is `speed / (MAX_YAW_RATE * authority)` (about 25 studs at cruise; `authority = clamp(speed / CRUISE_SPEED, MIN_TURN_AUTHORITY, 1)`). Reject if the curve's radius is smaller than the bird's radius times `LAND_TURN_MARGIN`. This also catches targets behind the bird, and very close targets off to the side.
2. **Too fast (cannot slow down in time).** Required deceleration is `(v0^2 - vEnd^2) / (2 * L)`. Reject if it is over `LAND_MAX_DECEL`. With the starting values, at cruise (40) this needs about 40 studs of curve, at boost (60) about 90. The player can brake (Ctrl) and try again.
3. **Blocked (proposed).** Raycast between consecutive curve samples, ignoring the character and the target perch near the end. If anything solid is in the way, reject with "Blocked".

**Hop note:** during Takeoff the speed starts at 8 studs/s, so the bird's turn radius is small (about 10 studs) and nearby branches should pass the check. Takeoff points up at least `TAKEOFF_PITCH`, so a perch lower than the bird, or directly beside it, may still read "Too close". Tune that in Studio before adding a special rule.

Cheap improvement for later: if the check fails, retry with a different handle length (for example 0.25 and 0.5) and use the first one that passes, before showing a rejection.

## Feedback

- Marker (client-side part, `CanQuery = false`): a ring or disk at the standing spot, **green** when feasible, **red** when rejected. A BillboardGui text on it shows "Too close", "Too fast" or "Blocked".
- Whether the text shows continuously or only on a button press is still a tuning choice. Start with continuous on the marker, plus a short flash if the button is pressed while red.
- Pressing the button while there is no marker at all (nothing landable in aim): do nothing.

## New state

One new state, added to the state machine. Existing states are unchanged.

| State | What it owns | Leaves when |
|---|---|---|
| Approaching | Following the stored curve, speed profile, flare, no loops, no ground-contact landing check | Reaches the end, then Grounded (placed upright). Button pressed again, then Gliding. Death or respawn, then Grounded |

Rules that follow:

- The Land action is accepted in **Gliding** and in **Takeoff** (after `LAND_MIN_AIR_TIME`) with a feasible target. It is ignored (sunk) in Looping and during the first `LAND_MIN_AIR_TIME` of Takeoff.
- Approaching counts as a flight state (`IN_FLIGHT`), so the movers, flight controls and FOV tween are set up and torn down the same way. Gliding to Approaching keeps them; Approaching to Grounded runs the normal teardown.
- Approaching has its **own update**, not `flightUpdate`: it skips steering (`updateAttitude`, `getTargetDir`, `updateSpeed`), the landing check and the A/D swing. It still does the root-alive check and eases the FOV to normal.
- The target (spot, approach direction, curve table) is **stored** when the button is pressed, so free-look and camera movement do not affect it. Boost and brake are ignored (nothing reads them).
- If the current Settling flare needs its own animation later, split the last stretch into a separate Settling state. Not needed for now.
- Cancel always goes to **Gliding**, even if the approach started from Takeoff (kept simple on purpose). It keeps the current speed and direction: set `orient` from the tangent and carry `speed` over, set `birdHeading`, and reset `loopCooldownUntil`.

## Code touchpoints

| Area | Change |
|---|---|
| Tuning | New constants (see below) |
| Input | New `LAND_ACTION` bound in `bindFlightActions` (and unbound in `unbindFlightActions`) with `TOGGLE_KEY` and `ButtonA`, title "Land" at `TAKEOFF_BUTTON_POS`, handler calls `requestLanding()` and returns Sink. The takeoff action is unbound while flying, so there is no conflict |
| State table | Add `Approaching` (enter, exit, update) and add it to `IN_FLIGHT` |
| `flightUpdate` | Landing check runs only in Gliding and Looping (today it is skipped only in Takeoff). Call the targeting function each frame in Gliding and Takeoff |
| New functions | `updateTarget()` (raycasts, snap, spot), `buildCurve()`, `checkFeasible()`, `requestLanding()`, `approachUpdate(dt)` |
| Marker | Create once, reuse; filter it out of the targeting raycast |
| HUD | Optional line for the target distance |
| Notes | Update `keepinmind.md` when built |

## Proposed tuning constants (all guesses, tune in Studio)

| Constant | Starting value | Meaning |
|---|---|---|
| `LAND_TARGET_RANGE` | 300 | Max aim distance in studs |
| `LAND_MAX_SLOPE` | 35° | Max surface tilt from flat |
| `LAND_MATERIALS` | Grass, Mud, Sand, Ground | Terrain materials that count as landable |
| `LAND_SNAP_ANGLE` | 12° | Aim-snap cone half-angle |
| `LAND_SNAP_RAYS` | 8 | Extra rays on the snap ring |
| `LAND_GLIDE_SLOPE` | 15° | Slope of the last stretch of the approach |
| `BEZIER_SAMPLES` | 32 | Points in the arc-length table |
| `LAND_TURN_MARGIN` | 1.2 | Safety factor on the bird's turn radius |
| `LAND_MAX_DECEL` | 20 | Max deceleration (studs/s^2) the approach may need |
| `SETTLE_SPEED` | 5 | Speed at the end of the curve |
| `FLARE_PITCH` | 25° | Nose-up angle at the end |
| `FLARE_LENGTH` | 15 | Studs before the end where the flare begins |
| `LAND_ARRIVE_DIST` | 0.5 | Distance to the end that counts as arrived |
| `LAND_MIN_AIR_TIME` | 0.3 s | Time after Takeoff starts before Land is accepted |
| `LAND_MIN_BRANCH_WIDTH` | 2 | Minimum top-surface width of a landable branch, in studs (raised from 1.5 for the 5-stud bird) |

## Proposed defaults (not confirmed yet, say if you disagree)

- Top surfaces only. No clinging to walls or hanging from beams.
- Anchored perches only. No moving or unanchored parts.
- No retargeting mid-approach: press again to cancel, then aim at something else.
- Camera stays free during the approach (like free-look).
- Obstacles: reject up front with "Blocked", instead of steering around them.

## Open questions

Answered:

1. **Landable terrain materials:** Grass, Mud, Sand, Ground (assumed). Rock and snow are excluded.
2. **Perch-to-perch hop:** a **dedicated hop**. Land works from a perch right after takeoff starts (Land accepted in Takeoff, see "Decisions made").
3. **Feedback details (assumed):** text shown continuously on the marker, plus a short flash if Land is pressed while red. A target behind the bird still reads "Too close" (rename it, for example "Behind you", if that confuses).
4. **Thin branches:** the bird is a custom rig about 5 studs tall, so the minimum top-surface width is about 2 studs (`LAND_MIN_BRANCH_WIDTH`). The bird faces along the branch's long axis (later polish step).
5. **Landing animation:** none yet. Use a simple pose for now (nose-up flare in `orient`). A marked hook for wing animation is left in Approaching.
6. **FOV and HUD during landing (assumed):** the FOV eases back to normal during the approach, and the HUD gets a target-distance line.

Still open: none that block the build. Tuning questions for Studio: whether close or low perches read "Too close" too often during a hop, and whether `GROUND_CHECK_DIST` needs to change after the standing-offset measurement.

## Recommended steps

Done (steps 0 to 2 of the earlier plan):

- Saved a Studio version, fixed the ground-check filtering (`RespectCanCollide`) and added the runtime standing-offset measurement.
- Test map: grass patch, thick tagged branch, thin tagged branch, rock or snow patch, untagged control part.
- Targeting and marker only (green marker), with Land bound and doing nothing.

Next:

4. **Curve and feasibility:** `buildCurve` and `checkFeasible`, with the red marker and the reason text. Draw the curve with debug parts to check its shape. Test from far, near, behind, to the side, while boosting, and during Takeoff.
5. **Approaching state:** follow the curve with the speed profile (riskiest step, test before polish). It should arrive without orbiting or overshooting. Then flare (nose-up pitch blend only) and upright placement at the measured standing offset, then Grounded. Check that the takeoff control works again.
6. **Cancel, hop and edge cases:** cancel mid-approach (always back to Gliding), the hop from a perch, `LAND_MIN_AIR_TIME`, die mid-approach, Land in Looping, unlandable surfaces, thin branches, blocked paths. Then update `keepinmind.md` and this file.
7. **Polish (later):** wing animation (use the hook), sound, marker styling, retrying with other handle lengths, branch facing.

Work in checkpoints, with a short manual test list after each one before moving on.

**Optional: Python simulation first.** A simulation of the curve, the feasibility check and the speed profile, with random start positions, headings, speeds (including the slow takeoff speed) and targets, can catch orbiting or overshoot before it reaches Studio.

## Manual test list (once built)

1. Aim at a grass patch from far away and press Land. It follows the curve, slows, flares and sets down. Fly works again afterwards.
2. Aim at a rock or snow patch, or an untagged part. No marker, and pressing Land does nothing.
3. Aim slightly off a thin branch. Aim-snap picks it. The bird lands on top, facing along the approach.
4. Aim at a valid perch right next to you, to the side or behind. The marker is red and says "Too close". Aim at a far one while boosting, with the same result as "Too fast" until you slow down.
5. Press the button again mid-approach. It cancels to Gliding, keeping speed and direction, with no jerk.
6. Press the button while Looping: it is ignored. Press it in the first 0.3 s of Takeoff: ignored. After that, in Takeoff with a nearby perch targeted: the hop starts.
6b. Hop from a perch to a close perch. It either lands or reads "Too close" (tune in Studio). Double-tap F: no instant takeoff and landing.
7. Die during Approaching. Respawn is grounded with Fly working.
8. Aim at a perch just beyond `LAND_TARGET_RANGE`. No marker, no landing.
9. Land after boosting. The FOV eases back.