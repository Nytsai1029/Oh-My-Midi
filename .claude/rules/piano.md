---
paths:
  - "Sources/OMMGrand/**"
  - "Sources/GrandBake/**"
  - "Sources/OMMRender/Grand/**"
  - "Sources/OMMRender/Grand*.swift"
  - "Sources/OMMRender/Darkroom.swift"
---

# The real piano

docs/GRAND.md explains how the pictures are made and played.

- After changing the model, the materials or the lights:
  1. Raise the number at the start of `Order.name` in `Darkroom.swift`. Otherwise people keep seeing pictures cached from the old model.
  2. Bake the two shipped views again, which takes about 10 minutes of GPU time on an M4: `scripts/denoiser.sh`, `scripts/build.sh release`, then `.build/release/GrandBake bake --denoiser .build/denoiser/lib`.
- After changing only the maps (`near`, `keys`, `pressed`) or `plan.json`, add `--samples 0` to that command. It takes seconds.
- For a quick look while modelling: `.build/release/GrandBake still --around 62,20,3.9,0,1.15,-0.12 --samples 32 --out x.png`.
- Lengths are in metres. x runs from bass to treble with 0 at the middle of the keyboard, y from the player's edge to the tail, z up from the tops of the white keys.
- `OMMGrand` compiles with `-O` in debug builds too. Without it the model takes minutes to build.
