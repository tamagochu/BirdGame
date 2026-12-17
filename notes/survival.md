# Bird Flight: Survival Needs

Read `keepinmind.md` first. The **first version** (below) is written but not yet tested in Studio. Everything else is planned, not built.

## Decisions so far

- **Hardcore.** When a meter runs out, the bird dies and respawns. The run starts over.
- **Goal:** survive as many days as possible and raise children. Both earn coins.
- **Meters reset** when you rejoin. There is no saving of meters. (Whether coins are saved is still open, see below.)
- **Other creatures:** some birds eat other birds, there are wild NPC animals, and birds sometimes fight over territory. None of this is designed yet, but the survival design must leave room for it. For example, foraging on the ground should feel exposed.
- **Map:** 500 x 500 studs of terrain with grass, rocks, water and trees.
- **Forage key:** E on keyboard, B on gamepad and a "Peck" button on mobile. The same key eats or drinks, depending on what is in front of the bird.

## The three needs

The bird has three meters: **food, water and rest**. They drain over time and when one hits zero the bird dies.

| Meter | Drains | Refills |
|---|---|---|
| Food | Slowly all the time, faster when boosting (and later, flapping) | Pecking food from the ground, berry bushes |
| Water | Faster than food, so the player has to plan trips to water | Drinking at the water's edge or from tagged water sources |
| Rest | While in the air, faster at night | Sitting still on the ground, fastest when sleeping on a perch |

Starting guesses for how long a full meter lasts in normal flight: food 8 to 10 minutes, water 5 to 6 minutes, rest about one day (20 minutes).

Low meters could also make flying worse before death (less boost, slower takeoff). That is optional and comes after the basics work.

## Food

Food is found in specific terrain materials or bushes, and finding it is chance-based. Some patches of grass have food and some don't. Which ones do changes every few minutes, so it feels like actually searching for food.

- **Hints:** visual or audio clues show where food might be, like insects buzzing, small flowers, or birds chirping nearby. Hints should be right most of the time, but not always, so the player still has to search.
- **Clusters:** food comes in groups rather than scattered evenly, so finding one patch means there's probably more close by.
- **Better spots:** some places are more reliable than others, like berry bushes compared to open grass.
- **Patches run out:** an eaten patch stays empty until it refreshes, so players compete for food.
- **Staggered refresh:** areas refresh at different times, so players can't learn one map-wide timer.
- **No stored patches:** divide the map into a grid and calculate whether a cell has food from its position and the current time. The server decides, so all players see the same food. Only eaten patches need tracking.

### How the food grid works (planned)

- The map is split into cells of about 8 to 12 studs. The material under each cell is found once with a ray and cached, since terrain doesn't change.
- Each cell belongs to a larger region (about 100 studs). Each region has its own refresh time offset, so a whole region refreshes together but regions refresh at different times.
- A slow-moving noise value over the map gives each spot a "richness". This is what makes clusters, and the rich areas drift over time.
- A cell has food if a hash of its position and current refresh period is below its richness times a material bonus (for example grass 1, sand 0).
- Eaten cells are stored with the refresh period they were eaten in. When the period moves on, the entry no longer counts.
- **The client must not be able to calculate food itself**, because exploiters could read the code. The server keeps the seed and sends each player only the food and hints near them.

### Eating

Land, stand on a cell, and hold Forage for about 1 to 2 seconds. The bird is stuck on the ground while pecking. Pecking an empty cell gives nothing, which is what makes it feel like searching.

### Berry bushes

Berry bushes are tagged models, not part of the grid. Each one has a number of servings and its own refresh time. They are more reliable than grass, but players know where they are, so they get fought over.

## Water

- Sources are terrain `Water` and parts tagged `WaterSource` (puddles, birdbaths).
- The bird can't land on water. It drinks while standing on the ground with water just in front of it.
- Water never runs out. The challenge is getting there.

## Rest

- Sitting still on the ground slowly refills rest.
- Sitting still on a perch for a few seconds makes the bird sleep, which refills rest quickly.
- At night, flying drains rest faster and sleeping refills it faster, so night is the time to find a tree.
- Any input wakes the bird.

## Server and client

- The server owns the meters (player attributes) and applies drain, refills and death. The client only shows them.
- The client copies its flight state to an attribute so the server knows how fast to drain. The server loosely checks it against speed and height.
- Settings shared by server and client go in `ReplicatedStorage`, because the server can't see `BirdTuning` in StarterPlayerScripts.
- The survival HUD is for players and separate from the debug HUD.

## First version (build this first)

The aim is to play "get hungry, find something, eat it or die" as soon as possible. Everything else gets built on top later.

**In:**

- Three meters on the server, each draining at a fixed rate. Rest only drains while flying.
- Death when any meter reaches zero. Respawning refills all three.
- Food only from hand-placed `FoodSource` bushes. No grid yet.
- Water from terrain water.
- Rest refills while standing still on the ground. No sleep pose and no night effect.
- Forage (E / B / "Peck"), held for about 1.5 seconds.
- A player HUD with three colour-only vertical bars in the bottom left and a prompt when something can be eaten or drunk. "Day N" is only in the debug HUD.
- Low food or water blurs the screen, and low rest dims it a little (settings in `SurvivalTuning`).

**Left out:** the food grid, hints, clusters, staggered refresh, weaker flight at low meters, night effects, sleeping, coins, children, predators.

### Files

| File | Type | Contents |
|---|---|---|
| `ReplicatedStorage/SurvivalTuning.luau` | ModuleScript | All survival settings, shared by server and client. Also takes over the day length from `DayNightCycle`, so the day counter and the sky always agree |
| `ReplicatedStorage/SurvivalShared.luau` | ModuleScript | The bush and water range checks. The server uses them to decide; the client uses them only for the prompt |
| `ServerScriptService/Survival.legacy.luau` | Script | Meters, drain, death, bushes, the water check, and handling forage requests |
| `StarterPlayerScripts/BirdModules/BirdSurvival.luau` | ModuleScript | Client side: reports flight state, the forage binding, the HUD and the prompt |

The server creates the RemoteEvents in `ReplicatedStorage` at startup, so there are no hand-made instances to forget.

### Meters

- Stored as attributes on the Player: `Food`, `Water`, `Rest` (0 to 100) and `SpawnTime` (server time). Attributes replicate from server to client, so the HUD just reads them.
- The server updates them a few times a second.
- When one reaches zero, the server sets `Humanoid.Health = 0`. The cause (starved, dehydrated or exhausted) is sent to the client and shown on the death screen.
- On `CharacterAdded`, all three refill to 100 and `SpawnTime` resets.
- **Day counter:** `floor((now - SpawnTime) / day length) + 1`.

### Flight state on the server

**Gotcha:** attributes set by a client do not replicate to the server. So the client fires a RemoteEvent whenever `Bird.setState` changes state, and the server stores the latest state per player. Rest drains when that state is a flight state. It refills when the state is Grounded and the root is barely moving. The server trusts this loosely for now.

### Forage

- Bound together with takeoff and hop (`bindTakeoff` / `unbindTakeoff`), so it only works on the ground.
- Pressing sends "start" and releasing sends "stop". **The server does the timing:** after the hold time it checks again that the bird is alive, on the ground and still in range, then refills.
- What it does depends on what is near. Bush first, then water. If neither is in range, it does nothing.
- The client runs the same range checks only to show the prompt ("E: Eat" / "E: Drink"). The server's check is what counts.

### Bushes

- A Part or Model tagged `FoodSource`. Optional attributes: `Servings` (default 3), `FoodPerServing` (default 35), `RefillTime` (default 120 s).
- The server keeps `ServingsLeft` as an attribute on the bush, so every client can see it.
- In range means within `FORAGE_RANGE` of the bush's bounding box, so standing next to it or perched on top both count. A bush can also be tagged `Perch`.
- When it runs out, it refills completely after `RefillTime`.
- **Visuals:** if the bush has a child Folder called `Berries`, parts in it hide as servings are eaten. Bushes without one still work.

### Water

- A few short rays straight down, in a small circle in front of and around the bird. If any of them hits terrain with material `Water`, the bird can drink. Rays hit water by default (`IgnoreWater` is false).
- Each drink gives a fixed amount. Water never runs out.

### Starting numbers

These are guesses. The map is only 500 x 500, so things should feel tighter than the earlier guesses.

| Setting | Value |
|---|---|
| Food lasts | 6 min |
| Water lasts | 4 min |
| Rest lasts | 8 min of flying |
| Rest refill on the ground | Empty to full in 90 s |
| Forage hold | 1.5 s |
| Water per drink | 40 |

### Debug

In Studio only, with debug on (key 0), key 9 sets all meters to 15 so death and refills can be tested quickly. The server ignores this request outside Studio.

### Test list

1. Spawn: all bars full, Day 1.
2. Fly: rest drains. Land and stand still: it refills. Walk around: it doesn't.
3. Stand next to a bush: an "Eat" prompt. Hold E: food goes up and one berry disappears. Eat it empty: no prompt, then it refills after `RefillTime`.
4. Two players at the same bush see the same servings.
5. Release E early: nothing happens. Take off mid-hold: nothing happens.
6. Stand at a lake edge: a "Drink" prompt, and drinking works.
7. Let a meter run out: the bird dies, the death screen shows the cause, and respawning refills everything at Day 1.
8. Die while flying or holding E: after respawning, flying and foraging still work.

## Still open

- Are coins saved between sessions? This needs a DataStore.
- What does a "day survived" count as exactly: one full day/night cycle since spawning?
- Children: nests, eggs, feeding chicks. Not designed yet.
- Predators, NPC animals and territory fights. Not designed yet.
- Should low meters weaken flight before death?
