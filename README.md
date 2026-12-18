# Ant Simulator

Watch a colony excavate its nest, move soil, find food and raise brood. You can change the habitat and follow individual ants. Each colony runs on [Geonomos](https://github.com/matt-azar/Geonomos) with a seeded Zig simulation shared by the browser and command line.

![A sandy cutaway showing the queen chamber, excavated tunnels and the surface mound](docs/cutaway.jpg)

## Watch a colony form

Download the **ant-simulator** artifact from a successful [build](https://github.com/matt-azar/ant-simulator/actions/workflows/ci.yml), extract the ZIP and open `ant-simulator.html` in a modern browser. The single file runs offline.

The opening view starts with 360 workers and seed 7, advanced 1,320 ticks. The screenshot shows the same colony at tick 5,000.

1. Open **Sandbox**, select **Lone queen**, set **Front-to-back layers** and choose **Start at tick 0**. A queen digs the shaft, carries each load outside, widens her chamber and raises the first workers. Starting with workers skips the founding trips.
2. Drag the **Cutaway** to rotate. Use the wheel or **+/−** to zoom from **10% to 600%** in the cutaway and up to **1,800%** on the surface. The habitat stays centered below 100%. Drag to pan above 100%. Tap an ant to follow it and see its age, crop fullness, water and fatigue. **Home** fits the habitat and **Esc** releases the ant. Pause with **Space** or step with **.**
3. Select **Brood** or tap the queen to inspect her reserves, hydration and age. Watch individual stage counts, feedings and losses. Try changing the nest temperature or relative humidity in **Sandbox**.
4. In **Surface**, choose **+ Wall**, hold the left mouse button and drag. Use **− Wall** the same way to erase. Choose **Observe** to pan when zoomed in. The brush skips ants, the entrance, food, water and soil piles. A segment that would cut open ground off from the nest is rejected.
5. Turn on scent trails to watch foragers find a new route around a wall. An amber dot marks depleted surface food. Large colonies can starve without new food. Select **+ Food** and tap the ground to replenish patches. Save a colony, turn off scent detection and compare the result with a replay from the same save.

The surface is **288 × 180 cells**, nine times the original area. New colonies have 15 food patches and four ponds. Some scouts concentrate their searches near the entrance while others range across the meadow.

A colony can dig up to **124 cells below the surface**. The cutaway fits the deepest tunnel as the nest grows. Check **Sandbox** for its current depth. **Front-to-back layers** sets the thickness of a new nest from 1 to 41 layers. One layer gives a flat ant farm. Increasing the thickness lets ants dig past each other in different planes. **Visible slice** controls how much of the rotating view you see. Camera settings never change the simulation.

## What the model tracks

- Each ant chooses a new task between trips. Age, scent near the entrance, colony size and the memory of a successful find affect the odds. Scouts weigh fatigue, food and water reserves against the length of the open route home. A remembered find, nearby food odor or a strong scent trail makes them willing to search longer. Temperature and humidity apply to both the nest and surface. Hot or dry conditions increase water use and fatigue outside.
- Scouts can follow a wall around corners and through openings, then break away to explore. Food odor reaches up to four passable steps from a food cell. Returning carriers leave a separate pheromone trail. Both signals can travel around barriers and through gaps. Neither crosses solid walls or slips between touching corners. Placing a wall clears the covered trail. Scent already on either side continues to dissipate.
- **Scent loss per pass** defaults to **1.00%**. Type a value from **0.01% to 20.00%** in Sandbox and press Enter or leave the field. A pass occurs every three ticks. Fractional losses accumulate even on faint trails. Turning off **Workers follow scent** disables pheromone guidance. Workers can still detect nearby food and remember successful trips.
- Workers claim an excavation face, walk to it and remove one load at a time. Tunnels branch according to local clearance, heading and a preference for digging down. Chambers take several trips to widen.
- **Excavated soil + fallen roof loads = soil in transit + surface deposits + loose underground loads + blocked passages.** The queen and workers carry loads to the entrance and deposit them on adjacent ground. Each cell stores its loose soil height. Loads roll downhill, steep climbs discourage exploration, and removing a wall can cause a pile to settle. When a hauler dies underground, its load stays in that passage until another worker retrieves it. Both views read the same soil map.
- Food moves from finite patches to carriers and then into storage. Workers can eat from these stores and share their crop contents with the queen and hungry larvae. The simulator accounts for food in storage, partial servings, living ants and brood, along with metabolism and losses.

## How the nest grows

The colony estimates how much space it needs from worker crowding, brood count and food in storage. Diggers favor unfinished rooms and open tunnel tips. Excavation slows when there is enough space and resumes when demand rises. Each new room takes several soil loads to complete. Workers tend to widen moist passages for brood and drier, shallower passages for storage.

Soil hardness varies by layer and patch, reproducibly for a given seed. Depth and the humidity setting influence local moisture. Hard, very dry and very wet soil take more effort to dig. To compare layouts, start the same seed twice with different humidity settings.

A digger can break through into a nearby tunnel. This costs one load of soil and creates a connection visible in the rotating cutaway. Returning ants can use it if it shortens the trip. Outbound workers still follow the original branches. **Sandbox** shows the number of connections and how often workers have used them.

## Soil, water and tunnel stability

In **Sandbox**, raise **Soil moisture** to 100% and leave **Soil compaction** at 60%. Run at 4× and watch the cutaway. Water enters at the surface, seeps through the soil and collects in low spots as blue pools. Lower moisture again to see the pools recede. Repeat with loose soil to see how the roofs respond. Air humidity is a separate control.

The simulator uses [Geonomos cell and graph physics](https://github.com/matt-azar/Geonomos/blob/cdb2a7d230cb537c219714feb3d34fb1e17b5971/docs/physics.md). Every eight ticks it updates a shared column of 125 soil layers and the passages the colony has excavated. Undisturbed earth outside that column needs no individual particle updates.

- **Water** moves between layers according to moisture differences, gravity and permeability. Wet soil seeps into the nest. Water can flow along branches and shortcuts. Debris seals the blocked passage. Dry soil can absorb water again. The simulator checks that starting water plus inflow equals water in the soil and tunnels plus outflow through drainage and evaporation. Water units describe the soil and tunnel model only. Surface ponds and drinking water are separate.
- **Roof load** depends on soil density, depth, passage width, water and the surface mound above. Neighboring spans share excess load. Compaction strengthens contacts, moderate moisture binds grains and saturation weakens them. Damage accumulates under overload and can subside before a roof fails.
- **Debris** falls in single loads. A plug can slide downhill one passage per update. Turn on **Labels** to identify blockages. Returning ants can use a shorter connection or wait. Workers on the entrance side clear the plug and carry the load outside. Loose or saturated surface piles settle at a shallower slope.
- **Traffic** slows when several ants try to enter a narrow space together. Carriers need more room, a loaded climb costs extra effort and water reduces grip. **Delayed steps** counts unsuccessful movement attempts due to congestion or traction.

Only tunnels and junctions beyond the founding shaft can collapse. Each roof has three potentially loose loads, with stronger material exposed after each fall. Workers can share cells. There are no individual grain collisions, body impacts or crushing injuries. The material parameters are illustrative. Each colony has one entrance and up to 768 excavated nodes, including the entrance.

## Queen and brood

A lone queen draws on finite body reserves to excavate, lay eggs and feed her first larvae. She limits laying to leave enough food for the brood she already has. Her first workers, called nanitics, grow on smaller rations and emerge smaller. Once workers arrive, attendants can feed the queen, give her water and carry eggs from her chamber to nurseries. Queen death stops new laying. Surviving brood can still develop.

Each egg has an identity and a location. At 25 °C an egg takes 80 ticks to hatch. A larva needs at least 128 ticks and 16 meals for a nanitic, or 160 ticks and 32 meals for a later worker. Growth stalls if meals fall behind. Pupae need no feeding and take 112 ticks to emerge. A worker must reach the brood’s location to feed it. The queen can also feed larvae in her chamber while the colony is small.

Cold slows or stops development. Sustained heat, low humidity, hunger and lack of care can kill brood. The queen can die of starvation, dehydration, heat or age. To see the effect of temperature, save a colony with eggs, run it at 15 °C, then reload and run for the same number of ticks at 25 °C.

The importance of social feeding for larval development is supported by LeBoeuf et al. (2016), [Oral transfer of chemical cues, growth proteins and hormones in social insects](https://doi.org/10.7554/eLife.20375). The simulation simplifies this to food transfers. It assumes one mated queen, worker offspring, a single food type and one nest climate shared by the queen and brood. Timing, rations, body sizes and stress thresholds are illustrative and have not been calibrated to a particular species.

## Worker physiology

A worker burns through its crop (its internal food reservoir) faster while hauling and digging. It can rest to recover from fatigue, drink at a pond edge, eat at a remembered store or share food with a worker in the same chamber. A remembered store may have emptied since the worker last visited. Workers can die from starvation, dehydration and age. **Sandbox** reports those causes separately along with feeding, resting and excavation counts.

The food-sharing rule uses a measurement from Greenwald, Baltiansky and Feinerman (2018), [Individual crop loads provide local control for collective food intake in ant colonies](https://doi.org/10.7554/eLife.31730). For positive transfers from a forager to a recipient in *Camponotus sanctus*, the mean was about 14% of the recipient’s remaining crop capacity. The simulator samples an exponential distribution with that mean, caps transfers to protect donor reserves and applies the rule to eligible worker pairs. A test checks the mean across all 256 sample values at three fullness levels.

This is an early behavioral model. Worker metabolism, water loss, fatigue, lifespan, chamber volumes and soil slopes are illustrative. Workers can share cells and use a shared route home. Time runs at eight ticks per second at 1×.

## Build and run

Use Zig 0.17.1 and Python 3. The first build fetches the pinned Geonomos revision.

```sh
zig build web
# Open zig-out/web/ant-simulator.html

zig build run -- --ants 0 --depth 11 --seed 42 --ticks 900 --save queen.ants
zig build run -- --load queen.ants --ticks 600 --threads 4
```

Browser and native hosts exchange `.ants` checkpoints. Version 7 reads all six earlier save formats. Version 6 retains its full meadow, roof damage, debris and moisture profile. Its saved water becomes the starting balance. For versions 1–5 the old meadow occupies the center of the expanded surface. The surrounding ground starts empty so saved colonies retain their food and soil totals. Older whole-percent scent settings retain their values. Original saves start workers with full crops and water. Previously paid brood retain their food credit, and old rocks become erasable walls. New saves require the updated simulator. Match the seed, starting workers, depth, climate, soil settings, scent settings and timed edits to reproduce a run. The CLI defaults to 180 workers, one layer, seed 42 and 600 ticks. Use `--sensing off` or `--decay 0.01` through `--decay 20.00` to vary scent behavior. Use `--temperature` (12–38 °C, default 25) and `--humidity` (35–100% RH, default 80) to set the nest climate. Use `--moisture` and `--compaction` (both 0–100, defaults 45 and 60) to set the soil conditions. The population limit is 10,000 workers including up to 96 developing brood.

## Verify

```sh
zig fmt --check build.zig build.zig.zon src
zig build test --summary all
zig build -Doptimize=ReleaseFast
zig build web
node tools/parity.mjs
```

The Node.js check compares native and WebAssembly saves byte for byte across edits, reloads, worker counts and habitat depths. For a browser smoke test, install Python Playwright with Chromium and run `python3 tools/check_view.py`.
