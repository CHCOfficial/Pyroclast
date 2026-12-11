
# Pyroclast

Pyroclast is a **real-time volumetric 'smoke sim' for Apple Silicon**. It simulates and lights evolving fire, smoke, and dust on the GPU. An interactive SwiftUI viewport lets you place bursts in a test range, fly through the plume, and inspect how it renders.

<img width="2160" height="2700" alt="pyroclast-showcase-collage" src="https://github.com/user-attachments/assets/617ea8f0-d167-4e06-9559-67b1210b8d9a" />

https://github.com/user-attachments/assets/b3611ba9-816e-4106-9358-d1e10075038f



<img width="1440" height="900" alt="image" src="https://github.com/user-attachments/assets/8698bcbd-56b3-4887-849e-45f38765a088" />


<img width="1440" height="900" alt="wide-showcase" src="https://github.com/user-attachments/assets/cdbd0525-f719-4d6d-92f7-1195ce7537d4" />


<img width="1440" height="900" alt="fireball" src="https://github.com/user-attachments/assets/3c382911-3513-4a31-8138-6cb1f41f2a44" />



https://github.com/user-attachments/assets/6ee0b16e-76b0-4a09-8136-cb6cf3067683

<img width="1440" height="900" alt="metalfx-spatial75" src="https://github.com/user-attachments/assets/c4c6563e-9c1c-4dc8-87a0-36b28c8f8a38" />
<img width="1440" height="900" alt="metalfx-native" src="https://github.com/user-attachments/assets/fbba8187-07ea-445f-a7ad-84abed090491" />


https://github.com/user-attachments/assets/062bd6e6-201e-4d64-83e8-c45c03577e93

<img width="1440" height="900" alt="impact" src="https://github.com/user-attachments/assets/1cd44a0d-eb39-4933-992c-7372e2817d47" />



https://github.com/user-attachments/assets/a94f7399-d80f-4f19-a910-e6ef4f2a2ab6

<img width="1440" height="900" alt="rockslide" src="https://github.com/user-attachments/assets/75c18e24-41d6-4c25-8a78-138c25d409a7" />
<img width="1440" height="900" alt="rockslide-minerals" src="https://github.com/user-attachments/assets/44fa293e-ca62-48ff-88af-94c77e9aebac" />
<img width="1440" height="900" alt="rockslide-detail" src="https://github.com/user-attachments/assets/273b05d7-807c-43e2-9263-d0e44c618124" />

## What you can explore

| Feature | What happens in the viewport |
| --- | --- |
| **GPU combustion and 3D transport** | Fixed-step grids carry fuel, temperature, density, and velocity. Buoyancy, wind, and toroidal forcing turn a seeded ignition into a cooling plume. |
| **Volumetric light and HDR fire** | A ray marcher integrates emission and scattering against scene depth. Directional lighting reveals the rim of a plume and darkens dense smoke. |
| **Props, sparks, and debris** | Smoke deflects around solid containers and barriers. Debris sweeps against box faces and rebounds, while heat and shock fronts refract the scene. |
| **MetalFX Spatial and smoke motion** | Scale the HDR scene input from 50% to 95%. The volume’s history follows smoke velocity, and empty tiles skip ray integration. |
| **Camera and playback** | Orbit, fly, or follow a cinematic Showcase sweep. Place bursts, slow playback, and step through individual simulation ticks. |
| **Detonation points and loop variations** | Alternate between the center and the container side, or lock the marker. Cycle presets, vary the plume seed, and pace the loop with an optional pause. |
| **Diagnostics and reproducibility** | Inspect fields and ray sample counts, watch CPU and GPU timings, and save seeds and settings as JSON. |

## Measured on the M2 Max

| Workload | Comparison | Offscreen GPU p95 |
| --- | --- | ---: |
| Medium burst, High at 2560×1440 | Native → MetalFX Spatial at 75% | 2.394 → 1.741 ms |
| Three bursts, Balanced at 1920×1080 | Empty tile culling off → on | 2.497 → 2.047 ms |

Each figure summarizes three runs of 420 measured frames. These are offscreen GPU timings. The performance report covers matched ray counts, scaling trade-offs, and raw distributions. 

## Build and run

Use an Apple silicon Mac with macOS 14 or later. Pyroclast 1.2 was built and verified on a 38-core M2 Max with 32 GB of unified memory.

To build in Xcode, open `Pyroclast.xcodeproj`, select the Pyroclast scheme and run it on My Mac. The project includes the Metal sources in its build phase.

To build with Apple Command Line Tools, run the following from the project directory. This path compiles Swift during the build and uses Metal’s runtime compiler at first launch.

```sh
./Scripts/build.sh
open .build/Pyroclast.app
```

The project has no third-party dependencies. [Apple’s Metal shader library documentation](https://developer.apple.com/documentation/metal/shader-libraries)

## Controls

| Input | Action |
| --- | --- |
| Drag and scroll in the viewport | Rotate and zoom in Orbit. Look and dolly in Free flight. |
| Showcase | Follow a cinematic camera sweep around the active burst. Manual camera input ends the sweep. |
| W A S D and Q E | Translate and descend or ascend. Hold Shift for faster travel. |
| Right-click | Place a custom detonation marker on the range. Adjust its elevation in Burst. |
| Shift-click | Set a detonation point and trigger the selected burst. |
| Space | Detonate at the next point and switch to manual triggering. |
| P and period | Pause or resume. Advance one 1/60-second simulation step. |
| R and C | Clear active bursts and trigger the selected preset. Reset the camera. |
| Waveform and question-mark buttons | Performance HUD and controls overlay. |
| Cmd-S and Cmd-O | Save and load a JSON configuration. |

The scene opens with a looping detonation at reduced speed. Trigger manually to queue additional bursts. Select a preset to play it immediately. Changes to size, intensity, expansion, duration and seed apply at the next trigger. Simulation and lighting controls also affect active playback. Changing the grid or particle allocation rebuilds the pool and replays the latest burst if the scene was active.

## Detonation points and loop variations

In **Burst → Detonation point**, **Alternate** starts at the center and switches to the container side at `(-6.7, 0, -0.8)` metres on the next trigger. Choose **Center**, **Container side**, or a **Placed marker** to stay at one spot. The height slider offsets any point above its surface. Showcase follows the burst that has fired as the next point changes.

Expand **Loop variations** to configure automatic repeats.

| Option | Effect |
| --- | --- |
| Cycle presets | Play the five looks in order, starting with the selected preset. Each other preset uses its own burst settings. |
| Vary plume seed | Derive repeatable seed variations on successive bursts. |
| Pause between bursts | Hold for up to five simulation seconds after the last burst expires. |

The variation options start off. Configuration files use JSON schema version 1 and save the detonation point, placed marker, height, loop variations, and MetalFX settings. Earlier files load with defaults for the new fields. The camera and current sequence position belong to the live session.

## Quality

| Profile | Priority grid | Volume scale | Ray budget | Particle capacity per priority burst | Target display rate |
| --- | ---: | ---: | ---: | ---: | ---: |
| Performance | 40³ | 41% | 44 | 1,200 | 90 Hz |
| Balanced | 56³ | 50% | 62 | 2,500 | 60 Hz |
| High | 72³ | 60% | 82 | 4,100 | 60 Hz |
| Cinematic | 88³ | 76% | 116 | 5,900 | 30 Hz |
| Reference | 96³ | 100% | 176 | 5,900 | 30 Hz |
| Custom | Adjustable | Adjustable | Adjustable | Adjustable | Adjustable |

Volume scale applies per axis relative to the scene input. Performance supports six simultaneous slots. The other profiles support up to ten by assigning lower storage and particle budgets to secondary slots. Optional dynamic resolution adjusts volume scale with hysteresis. Reference uses native-resolution rays and bypasses temporal filtering and MetalFX.

## MetalFX

Open **Perf** and choose **Spatial** under **MetalFX upscaling**. **Scene input scale** ranges from 50% to 95% of the drawable on each axis. The inspector reports the input and output pixel dimensions. Smaller inputs save work in the scene and volume passes and can soften fine smoke or geometry. Select **Off** for a native scene input. Diagnostic views and Reference quality use native scene input automatically.

Spatial reconstruction filters the HDR scene before bloom and the display transform. The volume’s **Track smoke motion** setting in **Render** controls Pyroclast’s volume history. **Skip empty volume tiles** in **Perf** compares the ray marcher with and without screen tile culling. **Smoke and debris hit props** in **Sim** controls interactions with large boxes in the test range.

## Test and benchmark

```sh
./Scripts/test.sh
./Scripts/benchmark.sh
.build/Pyroclast.app/Contents/MacOS/Pyroclast --help
```

The test runner uses an Apple silicon login session with GPU access. The benchmark suite writes JSON distributions for ten scenarios and two controlled reconstruction comparisons.

## Current limits

The flow model uses artist-directed forcing and static ground and prop boundaries. The signed-distance field resolves larger props at the local grid spacing. Independent grids couple optically when they overlap. Reprojection uses one representative depth and velocity per ray, so several layers of moving smoke can limit clean history. HDR lighting is tone-mapped to an sRGB drawable. The build script ad-hoc signs the local app. The Command Line Tools build, native launch, and GPU runs were verified on the M2 Max.

## Licence and credits

Created by **CHCOfficial**. The [Pyroclast Licence](LICENSE.md) permits reuse of the code and written documentation with creator credit and retained links. It also covers distribution of the app icon, screenshots, and showcase footage with the project.

[GitHub](https://github.com/CHCOfficial) · [DeviantArt](https://www.deviantart.com/chcofficial) · [Suno](https://suno.com/@artfulexpchc) · [Buy Me a Coffee](https://buymeacoffee.com/CHCOfficial)
