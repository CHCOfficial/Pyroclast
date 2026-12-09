# Testing

## Commands

Run from the source directory with the Command Line Tools or Xcode selected. The optional positional path selects an existing bundle.

```sh
./Scripts/build.sh
./Scripts/test.sh
```

The release was compiled with the macOS 27.2 SDK and Apple Swift 6.4.2. `Scripts/build.sh` runs an optimized ARM64 `swiftc` compile with warnings treated as errors, assembles the bundle, and verifies its ad-hoc signature. The equivalent Xcode build command is

```sh
xcodebuild -project Pyroclast.xcodeproj -scheme Pyroclast -configuration Release build
```

The extracted ARM64 app passed strict code-signature and runtime regression checks. The Xcode project and Info.plist passed `plutil -lint`. The full Xcode toolchain and its offline Metal compiler were unavailable on the test Mac. The native bundle instead compiled the full shader set with `MTLDevice.makeLibrary`, specialized both volume kernels, and rendered the tests on the Apple M2 Max.

## Coverage

| Suite | Result | Checks |
| --- | ---: | --- |
| CPU | 10 passed | Configuration validation, version 1 compatibility, fixed and alternating points, repeatable preset and seed variation, MetalFX settings, deterministic lobes, expiry, fixed-time scheduling, slot budgeting, camera transforms and Swift/Metal ABI |
| GPU and rendering | 16 passed | Original visual regression, finite grids, culling pixel parity, smoke motion, solid-cell exclusion, swept debris collisions, cross-burst momentum transfer and range, MetalFX resizing and native bypass |
| Native interaction | Smoke-tested | Launch from the 1.3 archive, adjust and disable burst interaction, restore the defaults, and trigger overlapping bursts. The 1.2 check covered placement, Showcase, and loop variations. |

GPU tests render using the shipping pipelines. Voxel readbacks inspect every scalar and velocity component in selected fields after initialization and sustained stepping. The burst interaction check compares the older smoke's density-weighted position and live particle positions with the effect enabled and disabled. A distant control burst checks the front's reach. The rendering regression compares a fixed-seed frame to `Validation/reference.json` using luminance regions and warm coverage. The 1.3 suite ran with Metal API validation enabled. [Pyroclast 1.1 test run](../Validation/Upgrade/test-run.txt)

```sh
APP=.build/Pyroclast.app/Contents/MacOS/Pyroclast
"$APP" --cpu-test
MTL_DEBUG_LAYER=1 "$APP" --validate --reference Validation/reference.json
"$APP" --snapshot --quality high --resolution 1440x900 --ages 0.33,0.47,2.0 --output .build/captures
```

Use `--write-reference` only when intentionally accepting a rendering change after image review. Each capture uses a fixed camera, seed and number of simulation ticks.

The runtime evidence covers one GPU generation and OS build. True out-of-memory injection, multi-GPU tolerance checks, and Instruments leak and bandwidth traces remain unverified. The renderer rejects invalid dimensions and falls back to a smaller preset after an interactive allocation error. The exercised slot reallocation, scene scale changes and window resizing completed with Metal API validation enabled.
