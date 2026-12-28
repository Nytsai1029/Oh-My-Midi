# Design rules

Every scene, control and export is checked against this list. When something looks weak, remove before adding.

## The idea

One dot carries the melody. It hops from note to note, lands exactly on each onset, and rests while a note is held. It appears in every scene, it is the play control and the playhead, and it is the app's icon. It is the only saturated thing on screen.

## Colour

- A look has a ground, an ink and one accent. The accent belongs to the melody and the dot.
- Accompaniment is a step between ground and ink. A sounding note goes to full ink; a sounding melody note goes to full accent.
- No pure black or white. No blue-purple gradients, neon, glass panels or heavy outer shadows.
- Ink on ground has a contrast of at least 4.5:1, accent on ground at least 3:1. `PaletteTests` enforces both.
- Multi-colour mappings exist for people who want them. They are never the default.

## Composition

- At least a third of the picture stays empty.
- Squint test: with the image blurred, one focal point remains.
- Prefer left alignment and asymmetry to centring.
- Spacing sits on an 8 pt grid. Gaps between groups are at least twice the gaps inside them. One corner radius.

## Type

- System faces only. Large and small sizes differ by 4:1 or more; nothing sits in between without a reason.
- No captions that restate a label. Monospace is for code only.

## Motion

- Everything that moves has a cause: a note, a hand, gravity.
- No linear easing and no stock transitions. A new look opens as a circle from wherever the dot is.
- Light comes from sounding notes and falls off as light does.
