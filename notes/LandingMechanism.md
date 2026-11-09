# Bird Flight: Targeted Landing and Perches

Read `keepinmind.md` first. If these notes and the code disagree, trust the code. Code is in `BirdModules/BirdLanding.luau` and in `approachUpdate` in `BirdFlight.local.luau`. Settings are in the `Land` table in `BirdTuning.luau`.

## What the player does

Aim the camera at a landable surface. A disk appears on it: green means reachable, red means not.

- **In the air:** Q (gamepad A, mobile "Land") flies a smooth curve to the spot. Pressing it again cancels back to Gliding. Accepted in Gliding, and in Takeoff after `Land.MIN_AIR_TIME`. Ignored while Looping.
- **On the ground or during a skid:** Q (gamepad X, mobile "Hop") hops to the spot. With a red marker or no target it does nothing.
- **F only takes off**, and never lands or hops. This was a deliberate choice, because the camera often points at nearby ground.
- With debug on (key 0), pressing on a red marker prints the reason to Output: `Too close`, `Behind you`, `Turn too sharp` or `Blocked`.

## Marking surfaces

A surface is landable if it is terrain with a material in `Land.MATERIALS`, or a part with the `Perch` tag on itself or any ancestor. Tagging a Folder or Model covers everything inside it.

The aim ray can hit invisible, non-colliding Perch parts, but the bird always stands on a real `CanCollide` surface, found by a second ray straight down. Surfaces steeper than `Land.MAX_SLOPE` are rejected, and only top surfaces work.

## Targeting

Tagged perches are scored directly instead of relying on rays hitting them, because thin branches slipped between rays and far-away ground beat nearby branches.

1. `scanPerches` finds the point on each perch's top closest to the aim, and keeps those within `Land.PERCH_SNAP_ANGLE`. The perch already targeted gets `Land.PERCH_STICKY_BONUS`, so the marker doesn't drop off it. The perch being stood on is skipped.
2. The best `Land.PERCH_MAX_CANDIDATES` are checked for visibility, standing spot and a flyable curve. Reachable beats closer.
3. If no perch is reachable, `scanAimRays` (centre ray, then two rings of snap rays) covers terrain and anything else. A reachable result from it beats a red perch.

## Building trees

Recommended setup: the Blender mesh is only for looks, and simple invisible parts handle landing.

```
Tree (Model)
├─ TreeMesh (CanCollide off)
├─ TrunkCollider (invisible, CanCollide on)
└─ Perches (Folder, tagged Perch)
    └─ flat invisible blocks along the branch tops (CanCollide on, CanQuery on)
```

- Real mesh branches often have collision steeper than 35°, which gives red markers and bumpy standing.
- Tags can't come from Blender. Add them in Studio. Script Sync ignores tags, so avoid putting them on scripts.
- Keep leaves `CanCollide` off, or they block approach paths.
- Keep the outer side of perches clear. The bird arrives on a shallow 15° descent and needs a gap of `Land.PATH_RADIUS`.
- Branch tops should be at least about 3 studs wide. The bird is about 5 studs tall. On a round cylinder only about 57% of the diameter passes the slope check.

## Approach curve

A cubic bezier from the root to where the root ends up when standing (the surface plus the measured stand offset).

- **P1** continues the bird's current direction. **P2** sits behind the spot along a shallow descent (`Land.APPROACH_PITCH`). Handle lengths are fractions of the distance.
- A **hop** is the same curve, but starts at `Land.HOP_PITCH` upward toward the target at `TAKEOFF_START_SPEED`. It skips the angle and turn-rate checks.
- The curve is sampled into an arc-length table. It is checked when shown and again on the button press.

**Rejected when:** closer than `Land.MIN_DISTANCE`, more than `Land.MAX_TURN_ANGLE` from the nose, too tight for `Land.MAX_TURN_RATE`, or a sphere along the path hits something. Targets within `Land.FRONT_ANGLE` of the nose can be as close as `Land.FRONT_MIN_DISTANCE` and skip the turn check within `Land.FRONT_RANGE`. The sphere radius always stays below the stand offset, or it would hit the landing surface.

## Flying the approach

- **Speed** is a function of progress along the curve, not eased over time. It starts exactly at entry speed, ends exactly at `Land.TOUCHDOWN_SPEED`, and slows over the whole curve. Birds slower than `Land.MIN_APPROACH_SPEED` speed up early, so a landing from a brake or hop doesn't crawl. Far hops go up to `Land.HOP_FAR_SPEED` and start slowing later, scaled between `Land.HOP_NEAR_DISTANCE` and `Land.HOP_FAR_DISTANCE`.
- **Flare** equals the descent angle, so the nose is level at touchdown and standing upright causes no visible snap.
- **Banking** is measured from the curve just ahead, not between frames, so a frame spike can't kick it.
- **Touchdown:** the approach ends at the end of the curve, or within `Land.TOUCHDOWN_MARGIN` of standing height late in the curve. A targeted landing keeps full speed into the skid (`APPROACH_SKID_SPEED_FACTOR = 1`), so there is no sudden change of speed. Skids from an ordinary ground hit keep half.
- If the bird ends up more than `Land.MAX_PATH_ERROR` from the curve, the approach cancels to Gliding.
- Boosted landings on short curves brake hard. That is the cost of always reaching touchdown speed.

## Perch edge guard

While Grounded or Landing, on a Perch-tagged surface, the bird can't walk, jump or skid off. It runs in `PreSimulation`, right before physics, in `guardPerchEdge`.

- It looks `PERCH_EDGE_MARGIN` ahead along the movement. If there's nothing to stand on within `PERCH_MAX_DROP`, the bird is held back.
- Coming in at an angle, it slides along the edge. Walking straight at the edge or into a corner, it stops.
- Stepping onto other ground at about the same height is allowed, so tagged ground patches don't trap the bird.
- Lower `PERCH_EDGE_MARGIN` if thin branches feel too tight.

## Perch facing

On a branch-shaped Perch the bird looks straight out from one of the long sides, never along the branch toward its tip or the trunk. Walking still follows the camera, so it appears to shuffle sideways. `updatePerchFacing` turns off `Humanoid.AutoRotate` and turns the root itself.

- The side is whichever one the camera points toward. Turning the camera around swaps it, with `PERCH_FACE_FLIP_MARGIN` stopping flicker when the camera looks along the branch. Holding free-look (C) keeps the current side.
- The branch direction comes from the part's own shape: the longer of the two axes seen from above. So each branch or perch block must be its own part, and rotated parts work.
- Parts wider than `PERCH_MAX_WIDTH` or not `PERCH_MIN_LENGTH_RATIO` times longer than wide aren't branches, so the bird turns normally on them.

## Stand offset

The distance from root to surface is measured at runtime while Grounded, so any rig works. Until measured, it falls back to `HipHeight + root.Size.Y / 2`.

## Current decisions

- Top surfaces only. No clinging or hanging.
- Anchored perches only.
- No retargeting mid-approach: cancel, then aim again.
- Obstacles reject the landing. The bird doesn't steer around them.
- Camera stays free during the approach.

## Test list

1. Land on grass from far away: it follows the curve, slows, flares and sets down. Takeoff works afterwards.
2. Aim at an untagged part: no marker, and Q does nothing.
3. Aim slightly off a thin branch: aim-snap finds it and the bird lands on top.
4. Land on a branch very close in front.
5. Aim at a spot behind or blocked: red marker, and the reason prints with debug on.
6. Press Q mid-approach: cancels to Gliding without a jerk.
7. Hop branch to branch and along the ground, including to a lower branch.
8. On a perch, walk into an edge straight on and at an angle, jump near an edge, and land with a skid toward an edge.
9. Step from a tagged patch onto untagged ground at the same height.
10. Die during an approach: respawn is grounded and flying still works.

## Not built yet

- Maybe make the ground not targetable while perched. Try this later, once there are more tree types to test it on.
- Wing animation and sound for the flare.
- Retrying a failed curve with other handle lengths before showing red.
- Player-facing feedback for why a marker is red. It is debug-only by choice.
