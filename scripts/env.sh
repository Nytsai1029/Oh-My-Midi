# Sourced by the other scripts. Makes SwiftPM usable with only the Command Line Tools installed.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEV_DIR="$(xcode-select -p)"
SWIFT_FLAGS=(--build-system native)
TEST_FLAGS=()

if [[ "$DEV_DIR" == *CommandLineTools* ]]; then
  # The SwiftUI macro plugin ships only with Xcode, and SDKs from macOS 27 on need it for @State.
  for sdk in "$DEV_DIR"/SDKs/MacOSX26.[0-9]*.sdk; do [[ -d "$sdk" ]] && export SDKROOT="$sdk"; done

  # Some CLT updates leave outdated private interfaces that shadow the current PackageDescription module.
  if compgen -G "$DEV_DIR/usr/lib/swift/pm/ManifestAPI/PackageDescription.swiftmodule/*.private.swiftinterface" >/dev/null; then
    PMLIBS="$ROOT/.build/pmlibs"
    if [[ ! -d "$PMLIBS" ]]; then
      mkdir -p "$PMLIBS"
      cp -R "$DEV_DIR/usr/lib/swift/pm/" "$PMLIBS/"
      find "$PMLIBS" -name "*.private.swiftinterface" -delete
    fi
    export SWIFTPM_CUSTOM_LIBS_DIR="$PMLIBS"
  fi

  FW="$DEV_DIR/Library/Developer/Frameworks"
  TEST_FLAGS=(-Xswiftc "-F$FW" -Xlinker "-F$FW" -Xlinker -rpath -Xlinker "$FW"
    -Xlinker -rpath -Xlinker "$DEV_DIR/Library/Developer/usr/lib"
    -Xswiftc -plugin-path -Xswiftc "$DEV_DIR/usr/lib/swift/host/plugins/testing")
fi
