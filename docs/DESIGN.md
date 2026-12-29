# Design rules

Every scene, control and export is checked against this list. When something looks weak, remove before adding.

## The idea

The music decides what matters. The app finds the melody and builds the picture around it. A ball that hops along the melody is available in every scene and is off by default. New looks open as a circle from the melody's current position.

## Colour

- A look has a ground, an ink and one accent. The accent belongs to the melody.
- Track colours sit in one narrow band of lightness and chroma, so they differ in hue without shouting. The melody's track takes the accent.
- Accompaniment is a step between ground and ink. A sounding note goes to full ink; a sounding melody note goes to full accent.
- A picture in place of the ground recedes until most of it is within 18 steps of lightness of a dark ground, or 9 of a light one, so notes and words stay readable.
- No pure black or white. No blue-purple gradients, neon, glass panels or heavy outer shadows. Zenith is the exception: black and full-strength colours are what that style is.
- Ink on ground has a contrast of at least 4.5:1, accent on ground at least 3:1. `PaletteTests` enforces both.
- The piano roll colours by track. In Stream the melody's track lies in front, and tracks behind it are smaller and slower but cross the playhead on time. Stage scenes colour the melody and leave the rest in ink, except the concert grand, whose strings each show their own track.

## Composition

- At least a third of the picture stays empty.
- Squint test: with the image blurred, one focal point remains.
- Prefer left alignment and asymmetry to centring.
- Spacing sits on an 8 pt grid. Gaps between groups are at least twice the gaps inside them. One corner radius.

## Type

- Built-in looks use system faces only; people may choose any font for their own. Large and small sizes differ by 4:1 or more; nothing sits in between without a reason.
- Text never lies on a keyboard. The page it is laid out on ends where the keys begin.
- No captions that restate a label. Monospace is for code only.

## Motion

- Everything that moves has a cause: a note, a hand, gravity.
- No linear easing and no stock transitions. A new look opens as a circle from the melody's position.
- Light comes from sounding notes and falls off as light does.

## Panels

- Three levels, told apart by size, shape and where they begin. The name of a part is 15 pt, bare, at the panel's edge. Its settings are bars with 13 pt words inside, 16 pt further in. What belongs to a single setting, such as the numbers of a camera's place or a signal on a value, is another 16 pt in.
- Everything sits on 28 pt lines: name on the left, number or choice on the right, edges shared down the whole panel. Nothing to click is smaller than 24 pt.
- What is chosen wears one mark for its kind: a ring round a cell, a line at the foot of a bar or a tab, a soft fill behind a line of a list. A solid block of ink is kept for the one main button.
- Numbers count from 0 to 100 unless the value has a unit of its own, such as seconds, metres or a zoom.
- Space and a heading separate sections. No lines between them.
- What most people never need is folded away under its name. The chevron always shows.
- Quiet text has a contrast of at least 4.5:1 and marks at least 3:1, on the filled part of a bar too. `Palette.panel` works out the shades for each look, and a mid-tone ground gets a deeper panel. `PaletteTests` enforces both.
- Increase Contrast and Reduce Motion are respected.
- Values that were changed show in full ink, untouched ones recede. A section offers to put its values back only when there is something to put back.
- A value shows its number at all times. It can be dragged anywhere along its bar, typed, or double-clicked to reset.
- A choice shows all its options if they fit on one line, and opens a menu if they do not.
- Panels take their colours from the look, so picture and controls read as one surface wherever the contrast allows it.
