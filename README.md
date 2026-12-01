# SuperIntelligence Royale

An offline, top-down battle royale written in Julia: you against 79 AI bots, last one standing wins.

![Title screen](results/title.png)

It is a Julia port of the open-source game [suroi](https://github.com/HasangerGames/suroi), built on the
[JulGame](https://github.com/Kyjor/JulGame.jl) engine (SDL2). All game logic, bots, rendering, audio,
HUD and menus are Julia.

## Screenshots

| Gameplay | Fighting |
|---|---|
| ![Gameplay with HUD](results/gameplay.png) | ![Bots fighting](results/fight.png) |

| Inside a building | Victory |
|---|---|
| ![Inside a building, roof faded](results/inside.png) | ![Win screen](results/won.png) |

![Death screen](results/dead.png)

## Run it

Requires Julia 1.10+ (tested on 1.13). On first run Julia downloads the dependencies, including the SDL2 libraries.

```sh
git clone <this repo>
cd SuperIntelligenceRoyale
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=. --gcthreads=1 run.jl
```

`--gcthreads=1` keeps garbage collection from causing frame stutters (and avoids a GC crash seen on Apple silicon).

## Controls

| Key | Action |
|---|---|
| WASD / arrows | Move |
| Mouse | Aim |
| Left click | Shoot / punch |
| R | Reload |
| 1 / 2 / 3 | Switch slot |
| Q | Swap guns |
| F or E | Pick up |
| M | Mute |
| Space | Spectate next player (after death) |
| Enter | Play again |
| Esc | Back / quit |

## What's in it

- 80-player matches on maps produced by suroi's map generator, with suroi's guns, loot tables and gas stages.
- A fixed 40 Hz simulation that allocates nothing per tick, with bots that loot, fight using line of sight and flee the gas.
- Suroi's sprites and sounds, with distance-based volume and panning, ceilings that fade when you go inside, a minimap and a kill feed.

Not yet included: healing, armour, scopes, throwables, melee weapons, multi-floor buildings, particles.

## Tests

```sh
julia --project=. --gcthreads=1 test/runtests.jl     # data loading, full headless matches, zero-allocation ticks
julia --project=. --gcthreads=1 run.jl --autoplay --shots   # scripted playtest in a real window
```

## Credits

This project stands on other people's work. Thank you to:

- **[Suroi](https://github.com/HasangerGames/suroi)** by **HasangerGames** and the suroi contributors: the game design,
  the game data (guns, obstacles, buildings, loot tables, gas), the map generator (`tools/dump-map.ts` runs it to produce `maps/`),
  and all the art and sound used here. Suroi is itself inspired by surviv.io.
- **Suroi's artists and sound designers**, credited individually in [`assets/credits/img-credits.txt`](assets/credits/img-credits.txt)
  and [`assets/credits/audio-credits.txt`](assets/credits/audio-credits.txt), including hasanger, Leia, Slapdap, Skullboi249,
  Asultra, ScaredPenguinXXL, Pirelli, EndermanKing, Arman, pap, Dablux and Lil Craw, plus third-party sources such as
  Freepik, Fesliyan Studios, Pixabay and SoundBible. Each third-party asset keeps its own terms.
- **[JulGame.jl](https://github.com/Kyjor/JulGame.jl)** by **Kyjor**: the engine (window, input, audio, scenes).
- **[SDL2](https://www.libsdl.org/)** and its satellite libraries (SDL_image, SDL_mixer, SDL_ttf).
- **[Inter](https://rsms.me/inter/)** by Rasmus Andersson, under the SIL Open Font License ([`assets/fonts/LICENSE-Inter.txt`](assets/fonts/LICENSE-Inter.txt)).

## License

GPL-3.0, the same as suroi, from which this is derived. See [LICENSE](LICENSE). Third-party assets listed in
`assets/credits/` keep their own licences.
