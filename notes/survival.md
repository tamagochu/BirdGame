# Bird Flight: Survival Needs

Planned, not built. Read `keepinmind.md` first.

The bird has three needs: **food, water and rest**.

Food is found in specific terrain materials or bushes, and finding it is chance-based. Some patches of grass have food and some don't. Which ones do changes every few minutes, so it feels like actually searching for food.

- **Hints:** visual or audio clues show where food might be, like insects buzzing, small flowers, or birds chirping nearby.
- **Clusters:** food comes in groups rather than scattered evenly, so finding one patch means there's probably more close by.
- **Better spots:** some places are more reliable than others, like berry bushes compared to open grass.
- **Patches run out:** an eaten patch stays empty until it refreshes, so players compete for food.
- **Staggered refresh:** areas refresh at different times, so players can't learn one map-wide timer.
- **No stored patches:** divide the map into a grid and calculate whether a cell has food from its position and the current time. The server decides, so all players see the same food. Only eaten patches need tracking.
