# Bird Model Notes

## Birds to add

- Sparrow
- Pigeon
- Magpie
- Crow
- Gulls

## Emotes (bird-universal)

Ideas for emotes every bird species can do, sorted from easiest to hardest to implement.

1. **Stand on one leg, sleep** — static pose: tuck one leg, head turned back into the feathers, eyes closed. Mostly a held pose with a slow breathing bob.
2. **Puff up feathers** — scale the body/feather parts outward for a moment, then settle back. Simple tween, no complex motion.
3. **Shake** — fast side-to-side oscillation of the body, ruffling feathers, then settle. Short procedural loop.
4. **Stretch wings and legs** — extend one wing and the same-side leg back together, then the other side. Needs several joints moving in sequence.
5. **Preen self** — head reaches into the wing/chest feathers with small nibbling motions. Needs the head to hit specific targets on the body (IK or hand-keyed per species).
6. **Preen others** — like preening self, but aimed at another player's bird. Needs targeting, positioning both birds, and syncing the animation between two players.
