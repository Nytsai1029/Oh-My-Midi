# The concert grand

The Real Piano and Concert Grand looks show one modelled instrument from two fixed cameras. The app does not render it from scratch. It relights and plays pictures that `GrandBake` made beforehand.

## The model

`Sources/GrandBake/Plan.swift` holds the layout in metres and `Grand.swift` builds the parts. The overall size and the string count follow a 274 cm concert grand: 88 notes, 243 strings, the lowest 20 notes wound in copper and strung over the tenor. Everything else was worked out from string length and hammer line and checked by eye against photographs, so it is a likeness and not a technical drawing. The lettering on the plate is this project's own.

## The pictures

`Trace.metal` is a path tracer that runs on Metal's ray tracing. Surfaces are layered: a base (metal or matte) under a clear coat. Light comes from a softbox, five stage lamps and the room, each kept in a picture of its own so the app can mix them.

For each camera, `GrandBake bake` writes a folder in `Sources/OMMRender/Grand`:

| File | Content |
| --- | --- |
| `light0`…`light2.heic` | The piano at rest under the softbox, the lamps and the room |
| `bare.heic` | The same without strings: what shows behind a string that swings |
| `down0`…`down3.heic` | The change when every fourth note is played: key, hammer and damper |
| `albedo.heic` | Surface colour, for light added later |
| `near.bin` | For each of the four, the note a point belongs to |
| `keys.bin` | The key seen at each pixel. 255 marks parts that cover the strings, and 254 the bass strings, which cover the tenor ones |
| `plan.json` | Positions of strings and keys in the picture |

Light is stored in ten bits on a log curve. `Bake.swift` writes it and `Grand.metal` reads it.

## Playing it

`GrandScene.swift` works out the position of every key, damper and string from the notes alone, so any frame can be drawn without the ones before it. A swinging string is drawn as a camera sees it: smeared over its path by the share of time it spends at each point.

## Making the pictures again

```bash
swift run -c release GrandBake bake
```

This takes about 15 minutes of GPU time at 384 samples. `--samples` sets the quality (0 rewrites only the maps), `--view` picks one camera, and `--denoiser` takes the path of Open Image Denoise's `oidnDenoise`, which the shipped pictures used. `GrandBake still` renders a single picture for a quick look.
