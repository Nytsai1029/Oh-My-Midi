---
paths:
  - "Sources/OhMyMidi/**"
  - "Sources/OMMCore/Languages/**"
  - "Sources/OMMCore/Language.swift"
---

# Interface and languages

- Every text a person can see goes through `tr("English text")`. Where one English word means two things, add `in: "context"` and the key `"context:word"`. Names that may be the user's own, such as tracks and saved looks, go through `trName`.
- A new or changed text needs its line in all eight `Languages/*.lproj/Localizable.strings`. `LanguageTests` fails on texts that are missing and on ones no longer used.
- German and French run longest. Check a new control in both.
- Panels are built from the parts in `Controls.swift`: `PanelSection`, `ValueRow`, `ChoiceRow`, `MenuRow`, `SwitchRow`, `Swatch`. Each fills one 28 pt line. Add a part there before styling a one-off in a panel.
- What moves with the music is a `Follower`, which moves its own layer. A SwiftUI view that reads the time on every frame lays the whole window out again.
- No captions that explain a control. If one is needed, use `.help`.
- Change the look only through `model.edit`, which also records the undo step.
