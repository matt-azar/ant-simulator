# Ant Simulator

Watch a colony excavate its nest, move soil, find food and raise brood. You can change the habitat and follow individual ants. Each colony runs on [Geonomos](https://github.com/matt-azar/Geonomos) with a seeded Zig simulation shared by the browser and command line.

![A sandy cutaway showing the queen chamber, excavated tunnels and the surface mound](docs/cutaway.jpg)

## Watch a colony form

Download the **ant-simulator** artifact from a successful [build](https://github.com/matt-azar/ant-simulator/actions/workflows/ci.yml), extract the ZIP and open `ant-simulator.html` in a modern browser. The single file runs offline.

The opening view shows a colony started with 360 workers and seed 7, advanced 1,320 ticks.

1. Open **Sandbox**, select **Lone queen**, set **Habitat depth** and choose **Start at tick 0**. A queen digs the shaft, carries each load outside, widens her chamber and raises the first workers. Starting with workers skips the founding trips.
2. Drag the **Cutaway** to rotate. Zoom from **10% to 600%** with the wheel or **+/−**. The habitat stays centered below 100%. Drag to pan above 100%. Tap an ant to follow it and see its age, crop fullness, water and fatigue. **Home** fits the habitat and **Esc** releases the ant. Pause with **Space** or step with **.**
3. Try **Surface** to add food or rocks and see scent trails. An amber dot marks depleted surface food. Large colonies can starve without new food. Select **+ Food** and tap the ground to replenish patches. Save a colony, turn off scent detection and compare the result with a replay from the same save.

**Habitat depth** sets the physical front-to-back extent of a new nest from 1 to 41 layers. One layer gives a flat ant farm. A deeper habitat lets ants dig past each other at different depths. **Visible slice** controls how much of the rotating view you see. Camera settings never change the simulation.

## What the model tracks

- Each ant chooses a new task between trips. Age, scent near the entrance, colony size and the memory of a successful find affect the odds. Unsuccessful scouts eventually return home. Returning food carriers leave a trail that spreads and evaporates.
- Workers claim an excavation face, walk to it and remove one load at a time. Tunnels branch according to local clearance, heading and a preference for digging down. Chambers take several trips to widen.
- **Excavated soil = soil in transit + surface deposits + loose loads underground.** The queen and workers carry loads to the entrance and deposit them on adjacent ground. Each cell stores its loose soil height. Loads roll downhill, steep climbs discourage exploration, and removing a rock can cause a pile to settle. When a hauler dies underground, its load stays in that passage until another worker retrieves it. Both views read the same soil map.
- Food moves from finite patches to carriers and then into storage. A lone queen can fund six eggs from her reserves. Later eggs cost 12 stored units each. Eggs, larvae and pupae each last 80 ticks.

## Worker physiology

A worker burns through its crop (its internal food reservoir) faster while hauling and digging. It can rest to recover from fatigue, drink at a pond edge, eat at a remembered store or share food with a worker in the same chamber. A remembered store may have emptied since the worker last visited. Workers can die from starvation, dehydration and age. **Sandbox** reports those causes separately along with feeding, resting and excavation counts.

The food-sharing rule uses a measurement from Greenwald, Baltiansky and Feinerman (2018), [Individual crop loads provide local control for collective food intake in ant colonies](https://doi.org/10.7554/eLife.31730). For positive transfers from a forager to a recipient in *Camponotus sanctus*, the mean was about 14% of the recipient’s remaining crop capacity. The simulator samples an exponential distribution with that mean, caps transfers to protect donor reserves and applies the rule to eligible worker pairs. A test checks the mean across all 256 sample values at three fullness levels.

This is an early behavioral model. Metabolism, water loss, fatigue, lifespan, brood timing, chamber volumes and soil slopes are illustrative. Worker physiology does not yet apply to the queen or brood. The nest has one entrance and at most 768 connected nodes. Workers can share cells and use a shared route home. Time runs at eight ticks per second at 1×.

## Build and run

Use Zig 0.17.1 and Python 3. The first build fetches the pinned Geonomos revision.

```sh
zig build web
# Open zig-out/web/ant-simulator.html

zig build run -- --ants 0 --depth 11 --seed 42 --ticks 900 --save queen.ants
zig build run -- --load queen.ants --ticks 600 --threads 4
```

Browser and native hosts exchange `.ants` checkpoints. Original saves load with full worker crops and water reserves. New saves require the updated simulator. Match the seed, starting workers, depth, scent settings and timed edits to reproduce a run. The CLI defaults to 180 workers, one layer, seed 42 and 600 ticks. Use `--sensing off` or `--decay 1` through `--decay 20` to vary scent behavior. The population limit is 10,000 workers including pending brood.

## Verify

```sh
zig fmt --check build.zig build.zig.zon src
zig build test --summary all
zig build -Doptimize=ReleaseFast
zig build web
node tools/parity.mjs
```

The Node.js check compares native and WebAssembly saves byte for byte across edits, reloads, worker counts and habitat depths. For a browser smoke test, install Python Playwright with Chromium and run `python3 tools/check_view.py`.
