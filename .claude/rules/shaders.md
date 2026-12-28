---
paths:
  - "Sources/OMMRender/Shaders/**"
  - "Sources/OMMRender/Look.swift"
  - "Sources/OMMRender/GPUTypes.swift"
  - "Sources/OMMRender/*Scene*.swift"
---

# Scenes and their values

- A scene's values reach its shader as `f.p[i]`, where `i` is the place in `Schema.scene(kind)`. Shared values are `f.s[...]`, named by the `SharedParam` enum in `Common.metal` in the order of `Schema.shared`. Add new ones at the end of both. Each array holds 16.
- Give every new value a place in `Schema.sections`, or it never shows in the panel. A test checks this.
- `GPUFrame` in Swift mirrors `Frame` in `Common.metal`. Change both together, field by field.
- A new `SceneKind` case also needs: a renderer in `Renderer.scene`, a `.metal` file named after it, a look in `LookLibrary`, and its name in every language.
- Colours in shaders are linear Display P3. `finalFragment` in `Post.metal` converts them.
- The film stage and text come after the scene. A scene should not add its own grain, vignette or tone curve.
