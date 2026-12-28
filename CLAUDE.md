# Oh My Midi

Native macOS MIDI visualizer in Swift and Metal. SwiftPM only: there is no Xcode project, and it must build with just the Command Line Tools. README.md lists the modules under "Inside".

<!-- Maintainers: keep this under 100 lines and to things the code does not show at a glance. Rules for one part of the code belong in .claude/rules with a `paths` header. -->

## Commands

- Build: `scripts/build.sh` (debug) or `scripts/build.sh release`. Not plain `swift build`: the script picks an SDK that works without Xcode.
- Test: `scripts/test.sh`, or one suite with `scripts/test.sh --filter LanguageTests`. The whole suite takes about 20 seconds. Run it before committing.
- After changing code that uses unsafe pointers or `inParallel`: `scripts/test.sh --scratch-path .build/asan --sanitize=address`. It has found a bug that plain tests hit once in fifty runs.
- After editing any `.metal` file: `.build/debug/OhMyMidi check-shaders`. Shaders compile when the app runs, so a build does not catch their errors.
- Package: `scripts/app.sh` replaces `dist/Oh My Midi.app`. Check `pgrep -x OhMyMidi` first and leave a running app alone. `scripts/app.sh install` also copies it to Applications; only do that when asked.

## Look at what you change

Judge visual work from rendered pictures, not from the code.

- One look: `.build/debug/OhMyMidi snapshot --look Real+Piano --time 66 --size 1600x1000 --out x.png`. Write spaces as `+`. Other options are in `CommandLineTool.swift`.
- The real interface, without disturbing whoever is using the Mac:
  `OMM_INSPECT=/tmp/shots OMM_STEPS="size:1360x860,wait:1,look:Lamplight,panel:adjust,tab:Shape,wait:1,shot:shape" .build/debug/OhMyMidi`
  It clicks, drags and types with real events, stays muted, writes no settings, and works while the display sleeps. `Inspector.swift` has every step.
- Add `-AppleLanguages "(de)"` to see another language.
- Measure speed in the release build: `.build/release/OhMyMidi bench`, with `--look Zenith` for one look or `--song file.mid` for a heavy file. Above 7.2 ms a look drops from 120 to 60 frames per second.

## Things that go wrong

- **Saved looks are user data.** A new field in `Look` or `WordItem` needs a `decodeIfPresent` line with a default, or looks people saved stop opening.
- **Exports and thumbnails draw off the main thread.** Code in `OMMRender` must not use AppKit objects that belong to it.
- **Every frame must follow from the time alone**, because exports and scrubbing draw frames out of order. Take randomness from a hash of the note or the time. Ink is the one exception and is run up to the moment.
- **Do not go back to Apple's sampler for `.sf2` files.** It falls silent on fonts of several gigabytes, which is why `OMMSound` exists.
- **Test runs must not write to the app's settings.** Saving a new setting checks `remembers` in `AppModel.swift`, as the others do.

## Conventions

- Design rules for pictures and panels are in docs/DESIGN.md. When something looks weak, remove before adding.
- Comments say why, or state a limit the code cannot show.
- No new package dependencies.
- Commits follow Conventional Commits, in English, with no co-author or tool credits.
