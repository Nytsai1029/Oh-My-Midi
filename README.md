# Oh My Midi

A MIDI visualizer for macOS, written in Swift and Metal.

**[Download the app](https://github.com/Nytsai1029/Oh-My-Midi/releases/latest)** for Macs with Apple silicon and macOS 26 or later. It is not notarized by Apple, so the first time, allow it under **System Settings → Privacy & Security → Open Anyway**.

It finds the melody by itself. Give every track its own colour, or let the melody take the only colour in the picture.

![A concert grand from above, its sounding strings lit in the colour of each track](docs/images/grand-night.jpg)

## Two modes

**Roll** is a piano roll. Sounding notes light the wall and the keys around them, and waiting notes filter that light like coloured glass. In **Real Piano** the keyboard belongs to a concert grand. **Zenith** is the classic look for dense files: saturated notes on black, a glossy keyboard and a note counter. **Stream** leaves the keyboard out: every track is a stream of thin lines through the middle of the picture, and each struck note gives way, lights up and carries a marker until it is let go.

| | |
|---|---|
| ![Piano roll](docs/images/roll.jpg) Drawn | ![Zenith](docs/images/zenith.jpg) Zenith |
| ![Real Piano](docs/images/real-piano.jpg) Real Piano, from above | ![Real Piano from the side](docs/images/real-piano-side.jpg) Real Piano, camera moved |
| ![Stream](docs/images/stream.jpg) Stream | ![Stream with brush strokes](docs/images/stream-brush.jpg) Stream, with brush strokes and round markers |

**Stage** has nine scenes for the same music.

| | |
|---|---|
| ![Concert Grand](docs/images/grand.jpg) **Concert Grand** — keys, dampers and strings move as they are played | ![The same piano by night, camera at the strings](docs/images/grand-close.jpg) Move its camera, and turn its softbox, stage lamps and room light up or down |
| ![Line](docs/images/line.jpg) **Line** — the melody as one drawn line | ![Strings](docs/images/harp.jpg) **Strings** — a harp, plucked by the music |
| ![Record](docs/images/record.jpg) **Record** — the score pressed into a disc | ![Ink](docs/images/ink.jpg) **Ink** — drops in water, simulated as a fluid |
| ![Garden](docs/images/garden.jpg) **Garden** — a paper flower per note | ![Nave](docs/images/nave.jpg) **Nave** — glass fins in a concrete hall |
| ![Lattice](docs/images/lattice.jpg) **Lattice** — chords as triangles on a map of harmony | ![Changing looks](docs/images/iris.jpg) A new look opens out of the melody |

The ninth is **Shader Lab**: write a Metal function and the picture updates as you type.

## Make it yours

![Adjust panel](docs/images/adjust.jpg)

- Colour by track, melody, pitch, register, velocity or harmony, and pick any track's colour yourself.
- Every scene has its own values, plus light, surface and film controls, down to colour temperature, faded blacks and cinema bars. Drag a value anywhere along its bar, hold Shift for small steps, click the number to type, or double-click to reset it.
- Move the real piano's camera: drag the picture to turn it, scroll or pinch to move closer, hold Option to slide, or set its position, height and angles by number. The app traces the new view in the background and sharpens it while you watch. **Adjust → Shape** has ready places such as Pianist, Audience and Strings, and a switch for the lid.
- **Melody ball** adds a ball that hops along the tune and lands exactly on each note.
- Open **Signals** at the foot of **Adjust → Shape** and drag one, such as Bass, Tension or Beat, onto any value: the music moves it. The coloured mark on the slider shows where the music is holding it.
- Set ground, ink and accent, or drop a photo on the window to take its colours.
- Put a picture of your own behind the music, as dim and as soft as you like. Notes shine on it, and the real piano stands on it. Shared looks bring their picture along.
- **Surprise me** makes a new look inside the same rules. Save it, or share it as a small `.ommlook` file.
- Turn on titles, chord names, lyrics or a note counter, then drag them in the picture. Each can use any font on your Mac, with its own weight, spacing, colour, italics and capitals.
- Copy a look and paste it over another with ⌥⌘C and ⌥⌘V.

## Sound and files

- Opens `.mid`, `.midi`, `.kar` and `.rmi`. Drop files anywhere on the window.
- Plays through Apple's General MIDI bank or any SoundFont. Parts the font has no instrument for stay with Apple's bank. Large ones are streamed from disk. Fonts are found in `~/Library/Audio/Sounds/Banks`, and others can be added from any file or folder. Drop an audio recording to use that instead.
- Shows the soft, sostenuto and sustain pedals going down, half-way too, as a photograph of brass pedals or as a plain symbol. Switch them on under **Adjust → Words**.
- Finds the melody, chords and key by itself. In **Tracks** you can choose the melody yourself.
- Drop a recording of the piece on the window to hear it in place of the synth. The app finds where it begins by comparing it with the notes, and exports it with the picture.
- **Play live** listens to connected MIDI keyboards and to the Mac's own keys, names the chords you hold, and appears in other apps as a MIDI destination called "Oh My Midi". Takes are saved as MIDI files in `Music/Oh My Midi`, pedal included, and can be replayed or exported.
- Exports up to 4K at 120 frames per second in HEVC, H.264 or ProRes 4444, wide, tall or square, as a whole or in part. The panel shows the picture in the chosen format. HEVC and ProRes films and PNG frames can leave the background out, to lie over other footage.

## Languages

![The Shape panel in six languages](docs/images/languages.jpg)

English, 简体中文, 繁體中文, 日本語, 한국어, Español, Français and Deutsch. The app follows the Mac's language; choose another under **Oh My Midi → Language**.

The texts are in `Sources/OMMCore/Languages`, one folder per language. No native speaker has checked the translations yet, so corrections are welcome. To add a language, copy a folder, translate the right-hand side, and list it in `Language.swift`. The tests report any text that is missing.

## Build

Needs macOS 26 or later. Xcode is not required; the Command Line Tools are enough.

```bash
scripts/app.sh install
```

This builds `dist/Oh My Midi.app` and copies it to Applications. Leave out `install` to only build it. The first time, it downloads [Open Image Denoise](https://www.openimagedenoise.org) (Apache-2.0, 51 MB), which the app uses to clean up the piano's pictures.

```bash
scripts/test.sh
```

## Keys

| Key | |
|---|---|
| Space | Play or pause |
| ← → | Move 2 seconds, 10 with Shift |
| Tab | Switch between Roll and Stage |
| [ ] | Previous or next look |
| L | Loop four bars |
| R | Back to the start |
| X | Surprise me |
| A | Adjust panel |
| C | Next camera place, for the real piano |
| Double-click | Full screen |
| Drag, scroll | Move the real piano's camera |

## Inside

- `OMMCore` reads MIDI, finds melody, chords and key, and turns the music into signals.
- `OMMRender` draws. Flat scenes share a light solver based on radiance cascades. Shaders are compiled when the app starts.
- `OMMSound` plays SoundFonts, streaming the samples from disk.
- `OMMGrand` models the concert grand and path traces it. [docs/GRAND.md](docs/GRAND.md) explains how it works.
- `OhMyMidi` is the app: player, live input, interface and export.
- `GrandBake` is the tool that made the pictures of the piano that ship with the app.

The design rules are in [docs/DESIGN.md](docs/DESIGN.md), and the tests enforce some of them, such as text contrast and keeping at least a third of every drawn picture empty.
