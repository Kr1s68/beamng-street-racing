# Street Racing: a BeamNG.drive career mode mod

Adds an underground street racing path to BeamNG.drive career mode. You get random point-to-point races against AI drivers, bets that grow as you level up, part bets, boss races and pink slips.

## Features

- **New career path, "Street Racing"**, with 5 levels: Rookie, Regular, Contender, Pro and Legend. Winning races earns street rep (XP).
- **Random races.** Every race picks a new route on the current map, starting from where you are.
- **Bets depend on your level.** Each level has a minimum and a maximum bet, and both go up as you level:

  | Level | Cash bets | Part bets |
  |---|---|---|
  | Rookie | $100 to $1,000 | none |
  | Regular | $500 to $5,000 | $300 to $3,000 |
  | Contender | $2,000 to $15,000 | $1,000 to $10,000 |
  | Pro | $10,000 to $50,000 | $3,000 to $25,000 |
  | Legend | $25,000 to $150,000 | $10,000 to $60,000 |

- **Part bets.** The opponent bets a part that fits your car. You match its value with cash or with one of your stored parts.
- **Boss races:**
  - **Viki Drifta, Nai Dobriq** (level 2) drives a Golf R32 (MK4). The prize is a stage 3 turbo for your car.
  - **Sasho** (level 3) drives a turbocharged E36 328i M-pack. This is a pink slip race.
- **Pink slip races.** After you beat Sasho, regular racers will bet their car against yours. The winner keeps both cars.
- **Race meets on the map.** Red light beams mark places where races start. Drive into one to open the race board. You can also open the board from any garage computer.
- **Only your own car can race.** Loaner and rental cars can't.
- **Opponents match your car.** AI opponents use the game's racing AI, and their cars are picked to be in the same class as yours.
- **mobile.bg car marketplace.** An online seller in the game's own car shop on the computer. It lists only modded German cars, in four kinds: worn-out old cars with 280,000 to 480,000 km, well-kept old cars with 60,000 to 180,000 km (about $3,000 to $20,000), brand new luxury cars, and race-spec builds (race, rally, drift and track setups). Cars you buy are delivered to your garage.

## Requirements

- BeamNG.drive with career mode.
- For the boss races (all other races work without them):
  - The **Volkswagen Golf MK4** mod (vehicle folder `Golf4`, with the `R32` setup) for Viki Drifta.
  - The **BMW E36** mod (vehicle folder `BMW_E36`) for Sasho.
- Download links for these and every other mod we play with are in [MODS.md](MODS.md).

## Install

1. Download `streetRacing.zip` from the [Releases](../../releases) page.
2. Put it in your BeamNG mods folder, which is usually `%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\mods\`.
3. Start a career and open the race board from a garage computer, or drive into a red race meet beam.

## Console commands

Press `~` to open the console, then type:

| Command | What it does |
|---|---|
| `streetRacing.openBoard()` | Opens the race board |
| `streetRacing.toggleOverlay()` | Shows or hides the box that points to the nearest race meet |
| `streetRacing.regenerateSpots()` | Moves the race meets to new places |

## Building from source

```powershell
.\build.ps1
```

This creates `Documents\streetRacing-build\streetRacing.zip` with `lua/`, `scripts/`, `gameplay/` and `vehicles/` at the top level of the zip. Pass `-OutDir <folder>` to build elsewhere, but never inside `mods/`: BeamNG loads every zip it finds there, so a build inside the mod folder runs as a second, stale copy of the mod.

## Tests

```powershell
.\tests\run.ps1
```

Runs the mod's extensions inside a fake BeamNG career (`tests/lib/beamng_mock.lua`): board UI, every race type from start to finish, bosses, pink slips, saving and reloading, race meets and the mobile.bg shop filter. It needs `luajit` or Neovim (`nvim`, which ships LuaJIT). When BeamNG is installed, the tests use the game's own value calculator, shop filter and imgui function list; set `BEAMNG_GAME_DIR` if the game isn't in the default Steam folder. Accessing a global variable that doesn't exist, or creating a new one, fails the test.

## Files

- `lua/ge/extensions/streetRacing.lua` holds all the game logic: race offers, races, bets, bosses, the race board and race meets.
- `lua/ge/extensions/mobileBg.lua` adds the mobile.bg marketplace to the car shop.
- `scripts/streetRacing/modScript.lua` loads the mod when the game starts.
- `gameplay/mobileBg/preview.jpg` is the marketplace picture in the shop.
- `gameplay/domains/streetRacing/` defines the career path and its 5 levels.
- `vehicles/BMW_E36/sasho_boss.pc` is Sasho's car setup. It needs the E36 mod.
- `tests/` holds the tests and the fake game they run in. They are not part of the built mod.
