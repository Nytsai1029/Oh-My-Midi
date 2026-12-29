# The concert grand

The Real Piano and Concert Grand looks show one modelled instrument. The app does not trace it anew for every frame. It relights and plays a set of pictures, one set per camera. Two sets ship with the app, both from straight above. Any other camera, and every view with the lid on, gets its set made on the spot.

## The model

`Sources/OMMGrand/Plan.swift` holds the layout in metres and `Grand.swift` builds the parts. The overall size and the string count follow a 274 cm concert grand: 88 notes, 243 strings, the lowest 20 notes wound in copper and strung over the tenor. Everything else was worked out from string length and hammer line and checked by eye against photographs, so it is a likeness and not a technical drawing. The lettering on the plate and fallboard is this project's own. The lid can be on or off. The shipped pictures are without it, as in photographs taken from above. With it, every view is traced on the spot.

## The pictures

`Trace.metal` is a path tracer that runs on Metal's ray tracing. Surfaces are layered: a base (metal or matte) under a clear coat. Light comes from a softbox, five stage lamps and the room, each kept in a picture of its own so the app can mix them. Open Image Denoise takes out the grain.

For each camera, `Studio.develop` makes:

| File | Content |
| --- | --- |
| `light0`…`light2.heic` | The piano at rest under the softbox, the lamps and the room |
| `bare.heic` | The same without strings: what shows behind a string that swings |
| `down0`…`down3.heic` | The change when every fourth note is played: key, hammer and damper |
| `albedo.heic` | Surface colour, for light added later |
| `near.bin` | For each of the four, the note whose movement a point follows. The top bit marks dampers, which the pedal lifts too |
| `keys.bin` | The key seen at each pixel. 255 marks parts that cover the strings, 253 those that also keep a string's glow in, and 254 the bass strings, which cover the tenor ones |
| `pressed.bin` | The key seen at each pixel in each of the four pictures of pressed keys |
| `plan.json` | The camera, and the positions of the strings in the picture |

Light is stored in ten bits on a log curve. `Studio.swift` writes it and `Grand.metal` reads it.

## Moving the camera

`Darkroom.swift` serves cameras that have no set yet. While the camera moves it traces four samples a pixel at low resolution. Once the camera rests, it makes the full set in slices of a few milliseconds, so the music's own picture keeps its share of the GPU. Better versions replace rougher ones as they are ready: light first, then swinging strings and moving keys, then the last of the polish. On an M4 this takes 25 to 45 seconds, depending on the view.

Finished sets are kept in `~/Library/Caches/io.github.nytsai1029.ohmymidi/Grand`, the twenty most recent of them. The folder can be deleted at any time. When the model or the light changes, change the number at the start of `Order.name` so old sets are not used.

## Playing it

`GrandScene.swift` works out the position of every key, damper and string from the notes alone, so any frame can be drawn without the ones before it. A swinging string is drawn as a camera sees it: smeared over its path by the share of time it spends at each point. Falling notes travel on a plane that starts at the back of the keys and leans towards the camera.

## The pedals

`Pedals.swift` models the three pedals on their own, and `GrandBake pedals` photographs them at eight depths into `pedals.heic`, one picture under the other. `Words.swift` draws each pedal from the picture of its own depth, so any combination can be shown.

## Making the shipped pictures again

```bash
scripts/denoiser.sh
scripts/build.sh release
.build/release/GrandBake bake --denoiser .build/denoiser/lib
.build/release/GrandBake pedals --denoiser .build/denoiser/lib
```

This takes about 10 minutes of GPU time on an M4 at 384 samples. `--samples` sets the quality (0 rewrites only the maps) and `--view` picks one camera. `GrandBake still --around TURN,TILT,DISTANCE,X,Y,Z` renders a single picture for a quick look, and `--lid 1` puts the lid on.
