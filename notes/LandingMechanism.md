# Bird Flight: Targeted Landing Mechanism

Design notes for a dedicated landing: point at a marked surface, press Q, and the bird navigates there and slowly sets down. Nothing here is built yet. Paste this file next to `keepinmind.md` in a session about this feature, and trust the script if the two disagree.

## Goal

Aim the camera at a marked perch (ground patch, branch, ledge), press Q, and the bird flies to it, slows, flares and settles onto it. Feel matters more than realism, and the landing should be smooth and readable, never a crash or an orbit around the target.

## Decisions made

- **Only marked surfaces are landable.** Nothing is landable just because it is solid.
- **Targeting follows the camera**, like steering: the aim point is where the camera looks, so it works the same on mouse, gamepad and touch.
- **Q starts the landing** on keyboard. Gamepad and mobile equivalents are still open (see questions).
- The existing **Landing** state (touch the ground while gliding, then skid) stays as it is. Targeted landing is a separate path.

## How a surface is marked (proposal)

Use `CollectionService` with a tag named `Perch` on a BasePart, or on a Model or Folder (all BaseParts inside count). A part attribute can override per-part settings later (for example `PerchRadius`).

Terrain cannot carry tags, so terrain ground is not landable by default. See open question 1 for options.

## Targeting

Every frame while flying (Gliding only, see below):

1. Raycast from the camera along its look vector, max range `LAND_TARGET_RANGE`, with the character filtered out and water ignored.
2. Accept the hit only if the instance (or an ancestor) has the `Perch` tag.
3. Convert the hit into a **landing spot**: find the perch's top surface under the hit point (raycast down from slightly above it). The bird lands on the top surface, never on the side of a branch.
4. Reject spots that are too steep: the surface normal must be within `LAND_MAX_SLOPE` of straight up.
5. Show a marker at the landing spot when valid, so the player knows Q will work. Hide it otherwise.

The root part's target position is the spot lifted by the height needed for the character to stand (hip height plus half the root part height).

## New states

Added to the state machine. Existing states are unchanged.

| State | What it owns | Leaves when |
|---|---|---|
| Approaching | Steering toward an approach point above the spot, scripted slowdown, no loops, no ground-contact landing check | Within `APPROACH_DONE_DIST` of the approach point, then Settling. Cancel, then Gliding. Blocked path, then Gliding |
| Settling | Flare (nose up), speed eased to a crawl, final glide down onto the spot | Reached the spot, then Grounded (placed upright). Cancel, then Gliding |

Rules that follow from this:

- Q is accepted only in **Gliding** with a valid target. Ignored in Takeoff and Looping.
- Both new states count as flight states (`IN_FLIGHT`), so the movers, flight controls and FOV tween are set up and torn down the same way. Settling ends in Grounded, which runs the normal teardown.
- The "touching ground, so Landing" check in `flightUpdate` must be off for Approaching and Settling. Today it is skipped only in Takeoff, so this becomes an explicit list of states where it runs (Gliding, Looping).
- Free-look, boost and brake: free-look can stay allowed (the target is stored, not re-read from the camera). Boost and brake are ignored while landing.
- Death or respawn goes straight to Grounded, as for every state.

## Navigation

Two options. Start with A and switch only if needed.

**A. Reuse the steering.** In Approaching, `getTargetDir` returns the direction to the approach point instead of the camera direction. The existing attitude code steers toward it. Speed is scripted: it falls from the current speed to `APPROACH_SPEED` as distance shrinks.

- Cheap, and most of the code already exists.
- Risk: arriving too fast or too close makes the bird orbit the point. Turn radius is roughly speed divided by yaw rate (about 25 studs at cruise speed with the current tuning), so the approach point must be far enough out and the slowdown must start early.
- Putting the approach point above the spot, back along the bird's approach direction, gives the final stretch a shallow downward slope.

**B. Follow a curve.** Build a Bezier from the bird's position and heading to the spot, with the end tangent along a shallow glide slope, and move the bird along it.

- Arrival is guaranteed and it looks like a real landing.
- More code, and it needs its own handling of path obstacles.

## Settling

- Inside the last stretch, pitch up by `FLARE_PITCH` (a flare), and reduce speed to `SETTLE_SPEED`.
- Move toward the spot with velocity scaled by remaining distance, so the last stud is a slow ease rather than a bump.
- On arrival: place the character upright at the spot, facing the approach heading, zero velocity, then `Grounded`. No skid, because the bird has already stopped.

## Cancel

Q again, F, or jump cancels back to Gliding with whatever speed the bird has, so the player can abort a bad approach.

## Code touchpoints

| Area | Change |
|---|---|
| Tuning | New constants (see below) |
| Input | Bind Q (and gamepad/touch equivalents) in `bindFlightActions`, plus a handler that calls `requestLanding()` |
| State table | Add Approaching and Settling with enter/exit/update, add both to `IN_FLIGHT` |
| `flightUpdate` | Landing check runs only in Gliding and Looping. Approaching and Settling use their own update |
| `getTargetDir` | In Approaching, return direction to the approach point |
| `updateSpeed` | Scripted speed in Approaching and Settling instead of the gravity/drag model |
| Targeting | New function run each frame in Gliding: raycast, tag check, top-surface lookup, slope check, marker |
| HUD | Optional line showing the target distance |
| Notes | Update `keepinmind.md` when built |

## Proposed tuning constants

| Constant | Starting value | Meaning |
|---|---|---|
| `LAND_TARGET_RANGE` | 300 | Max aim distance in studs |
| `LAND_MAX_SLOPE` | 35° | Max surface tilt from flat |
| `APPROACH_SPEED` | 20 | Speed at the end of the approach |
| `APPROACH_DONE_DIST` | 12 | Distance to the approach point that starts Settling |
| `APPROACH_HEIGHT` | 15 | How far above the spot the approach point sits |
| `FLARE_PITCH` | 25° | Nose-up angle while settling |
| `SETTLE_SPEED` | 5 | Speed during the final stretch |

All of these are guesses. Tune them in Studio.

## Open questions

1. **Terrain ground:** Terrain cannot be tagged. Should the ground be landable? Options: place tagged invisible parts on the ground areas you want, use terrain material as a second marking method, or leave terrain out entirely.
2. **Marking granularity:** Tag per part, per model, or both? Should the whole top face count, or should branches have a preferred landing line along their center?
3. **Aim point:** Is the aim the screen center (camera look vector, as in steering), or the mouse cursor position? This depends on whether the cursor is locked.
4. **Other inputs:** Gamepad button (Y?) and mobile button for the landing action, and which input cancels.
5. **Vertical or side surfaces:** Top surfaces only, or should the bird ever cling to walls or hang from beams?
6. **Minimum perch size:** Can the bird land on a thin branch (a few studs wide)? The character needs somewhere to stand, so the part must have collision and enough width.
7. **Obstacles:** If the path to the perch is blocked, should the landing abort, climb over, or be rejected up front by a line-of-sight check?
8. **Out of range or invalid target:** Silent no-op, a sound, or a "no perch" message?
9. **Landing animation:** There is no wing animation yet. Is the bird the default character with an animation set, or a custom rig? The landing needs at least a flare pose and a settle animation.
10. **Moving perches:** Anchored only, or should unanchored or moving parts be supported (the target would be re-read each frame)?
11. **Retargeting:** Can the player press Q on a different perch mid-approach, or must they cancel first?
12. **Camera during landing:** Free camera (like free-look), or a gentle pull toward the perch?
13. **FOV and HUD during landing:** Ease the FOV back during the approach and show the target distance?

## Recommended steps

Save a Studio version before starting, and change one thing at a time.

1. **Pick the answers** to questions 1, 3 and 4. They decide the marking method, the raycast origin, and the input bindings.
2. **Test setup:** place a few tagged perches in Studio: a flat ground patch, a thick branch, and a thin branch. Add one unmarked ground patch as a control.
3. **Targeting only:** raycast, tag check, top-surface lookup and the marker. Q is bound but does nothing yet. Test that only marked surfaces show a marker, from different distances and angles.
4. **Approaching (approach A):** Q enters Approaching, and the bird flies to a point above the spot. No settling yet; it just has to arrive without orbiting. Test from far, near, behind the perch and from the side.
5. **Settling and placement:** flare, slowdown, ease onto the spot, then Grounded. Test that the takeoff control works again afterward.
6. **Cancel and edge cases:** cancel mid-approach, die mid-approach, aim at an unmarked surface, and try Q while Looping or in Takeoff. Test thin branches.
7. **Polish:** landing animation, sound, marker styling, FOV. Switch to approach B (curve) only if orbiting is still a problem.
8. **Update `keepinmind.md`:** add the new states, constants and tests to it.

## Manual test list (once built)

1. Aim at a marked ground patch from far away and press Q. It approaches, slows and sets down, then Fly works again.
2. Aim at an unmarked surface and press Q. Nothing happens, no marker.
3. Approach a branch from the side, from above, and from behind. It lands on top, facing the approach heading.
4. Press Q again mid-approach. It cancels to Gliding.
5. Press Q while looping and during takeoff. It is ignored.
6. Die during Approaching and during Settling. Respawn is grounded with Fly working.
7. Aim at a perch just out of range. No marker, no landing.
8. Land after boosting. The FOV eases back.
