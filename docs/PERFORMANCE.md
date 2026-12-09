# Performance

## Pyroclast 1.3 burst interaction

At 1920×1080 with Balanced quality, the rapid scenario reached ten active bursts. Two runs of 420 measured frames per setting produced GPU p95 times of 7.88–7.89 ms with interaction disabled and 8.21–8.27 ms with it enabled at 1×. These are serialized offscreen timings on the M2 Max after 90 warm-up frames.

## Pyroclast 1.1 measurements

The 9 December 2026 comparison used the 38-core M2 Max on AC power with macOS 27.2.1. Each row summarizes three runs of 420 frames after 120 warm-up frames. GPU and wall percentiles are the medians of the three runs’ reported percentiles. Thermal state was nominal at both ends of all runs. Timings are for the deterministic offscreen workload.

### MetalFX Spatial at 2560×1440

| Medium burst, High simulation | Scene input | Volume input | GPU p50 / p95 | Tracked MiB |
| --- | ---: | ---: | ---: | ---: |
| Pyroclast 1.0 native | 2560×1440 | 1536×864 | 2.290 / 2.457 ms | 267.0 |
| Pyroclast 1.1 native | 2560×1440 | 1536×864 | 2.189 / 2.394 ms | 267.1 |
| MetalFX at 90% | 2304×1296 | 1382×778 | 2.166 / 2.374 ms | 271.9 |
| MetalFX at 75% | 1920×1080 | 1152×648 | 1.612 / 1.741 ms | 235.2 |
| MetalFX at 60% | 1536×864 | 922×518 | 1.234 / 1.327 ms | 207.3 |
| MetalFX at 75%, matching native volume input | 1920×1080 | 1536×864 | 2.232 / 2.404 ms | 256.3 |

With the standard High volume scale, 75% Spatial reduced GPU p95 by 27% compared with 1.1 native. Holding the ray count equal brought GPU p95 within 0.010 ms of native. Most of the gain comes from marching fewer volume pixels. Finer smoke structure and edge quality favor a larger input. Tracked memory includes the scaler output texture. MetalFX’s internal storage lies outside that figure. [Side-by-side captures](GALLERY.md)

The desktop smoke test also confirmed the scaler changed the input from 1550×986 at 75% to 1240×788 at 60% while presenting a 2066×1314 drawable. The Balanced Showcase preview at 75% reported 57.4 FPS over its recent display window. This live window-sharing sample was separate from the benchmark.

### Tile culling at 1920×1080

| Scenario | GPU p95, culling off | GPU p95, culling on | Median march span, off → on |
| --- | ---: | ---: | ---: |
| Small burst, High | 0.866 ms | 0.809 ms | 0.349 → 0.287 ms |
| Three bursts, Balanced | 2.497 ms | 2.047 ms | 1.603 → 1.332 ms |
| Ten bursts, Balanced | 2.581 ms | 2.319 ms | 1.491 → 1.238 ms |
| Camera through smoke, High | 1.984 ms | 1.997 ms | 0.851 → 0.851 ms |

The largest measured gains came from scenes where several plumes occupy different parts of the frame. In the camera-through-smoke case, the mask often covers the viewport and GPU cost stays about the same. The GPU regression suite compared every unfiltered volume pixel with culling on and off, including an overlapping pair and a camera inside the domain.

```sh
APP=.build/Pyroclast.app/Contents/MacOS/Pyroclast
"$APP" --benchmark --scenario single-medium --resolution 2560x1440 --frames 420 --warmup 120 --metalfx spatial --scene-scale 0.75
"$APP" --benchmark --scenario single-medium --resolution 2560x1440 --frames 420 --warmup 120 --metalfx spatial --scene-scale 0.75 --scale 0.8
"$APP" --benchmark --scenario triple --resolution 1920x1080 --frames 420 --warmup 120 --tile-culling off
```

[Raw 1.1 benchmark distributions](../Validation/Upgrade) · [Run log](../Validation/Upgrade/benchmark-run.txt)

## Pyroclast 1.0 results

## Test conditions

Measurements on 17 November 2026 used a 2023 MacBook Pro (Mac14,6) with a 12-core M2 Max CPU, 38-core GPU and 32 GB of unified memory. The Mac ran macOS 27.2.1 (26B131) on AC power. Low Power Mode was off and the reported thermal state was nominal for the short runs.

The runner uses the shipping render passes and fixed deterministic input. It warms up 90 frames, restarts the scenario and advances one simulated 1/60-second tick per frame. The 360-frame cases cover six simulated seconds. The 420-frame cases cover seven simulated seconds. The sustained run cycles the seven-second scenario while measuring actual elapsed time. Dynamic scaling is disabled for reproducibility.

The CPU timer covers encoding and renderer preparation. Metal’s command-buffer timestamp pair measures GPU execution. Offscreen wall time covers encoding, submission and completion in serialized order. Every thirteenth frame samples stage boundaries and counts particles. Those frames are excluded from the overall CPU, GPU and wall distributions. Stage spans can overlap or include waits for dependent passes. Use whole-command timings for budgets and controlled variants for comparisons. [Apple’s explanation of Metal GPU time](https://developer.apple.com/documentation/xcode/understanding-metal-performance-hud-metrics)

## Measured workloads

| Scenario | Output | Profile | Frames | GPU p50 / p95 | Wall p95 | Tracked MiB |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Medium detonation | 2560×1440 | High | 420 | 2.30 / 2.65 ms | 3.00 ms | 267 |
| Three overlapping bursts | 1920×1080 | Balanced | 420 | 2.19 / 2.54 ms | 2.88 ms | 99 |
| Ten lightweight bursts | 1920×1080 | Balanced | 420 | 2.36 / 2.75 ms | 3.22 ms | 99 |
| Small detonation | 1920×1080 | High | 360 | 0.82 / 0.96 ms | 1.34 ms | 207 |
| Large fireball | 1920×1080 | Cinematic | 360 | 2.53 / 2.82 ms | 3.25 ms | 250 |
| Dust and smoke | 1920×1080 | High | 360 | 1.28 / 1.52 ms | 2.25 ms | 207 |
| Sustained fuel | 1920×1080 | High | 360 | 1.35 / 1.65 ms | 2.03 ms | 207 |
| Camera through smoke | 1920×1080 | High | 360 | 1.35 / 1.98 ms | 2.34 ms | 207 |
| Rapid triggers | 1920×1080 | Performance | 360 | 2.68 / 3.08 ms | 3.51 ms | 79 |
| Sustained medium detonation | 2560×1440 | High | 43,670 | 2.31 / 2.65 ms | 3.28 ms | 267 |

The sustained run lasted 120.002 seconds and reported nominal thermal state at both ends. The tracked resource peak matched the short 1440p High case. Maximum measured GPU execution was 9.33 ms.

Tracked memory sums current engine-owned allocations. Drawable surfaces, driver memory and resources retained temporarily during resize are outside that figure. The 1440p High case reported 0.060 ms CPU p95 for offscreen preparation. During desktop smoke testing at a 2066×1314 drawable, one live Balanced HUD sample reported a 16.7 ms display median, 25.2 ms p95 and 56.1 FPS average over its recent presentation window. Window sharing was active. The display sample and offscreen time series use different workloads and clocks.

The target frame budgets are 16.67 ms at 60 FPS and 33.33 ms at 30 FPS. The tested offscreen cases fit within their GPU budgets. Refresh rate, window composition, display synchronization and concurrent GPU use affect presentation cadence.

## Controlled reconstruction comparison

All variants use the 72³ High simulation, the same seed, the same camera, 420 measured frames and 2560×1440 output. The native-ray run keeps the scene, particles and steps at the same settings while disabling temporal resolve.

| Volume path | Internal volume image | GPU p95 | Median volume-march span |
| --- | --- | ---: | ---: |
| Native rays | 2560×1440 | 5.31 ms | 3.77 ms |
| Spatial reconstruction | 1536×864 | 2.49 ms | 1.42 ms |
| Spatial and temporal reconstruction | 1536×864 | 2.65 ms | 1.43 ms |

Reducing both axes to 60% removed 64% of march pixels and reduced whole-command p95 by about half with temporal resolve enabled. Temporal resolve cost a median sampled span of 0.08 ms in the reduced case. The native reference exposes more detail near occlusion edges and in fast-moving emissions. Conservative history rejection accepts some grain to suppress trails. [Native ray and reduced-resolution captures](GALLERY.md)

The controlled scale change identifies volume integration as the strongest measured cost lever. The grid update and lighting cache were smaller measured contributors in the sampled medium case. Resource reuse, bounded slots, occupancy steps, early termination, function constants and front-to-back overlap integration are in the release. The comparison isolates scale and temporal reconstruction. It leaves the contribution of group shape, texture formats and individual skip heuristics unquantified.

## Reproduce and inspect

```sh
./Scripts/benchmark.sh
APP=.build/Pyroclast.app/Contents/MacOS/Pyroclast
"$APP" --benchmark --scenario single-medium --quality high --resolution 2560x1440 --output medium.json
MTL_CAPTURE_ENABLED=1 "$APP" --benchmark --scenario single-medium --resolution 1280x720 --trace pyroclast-frame.gputrace
```

The app exported a Metal trace from a frame at about 0.88 simulated seconds. Recreate it locally with the capture command above. The command-buffer timings and timestamp samples were available on the M2 Max. Xcode’s debugger and Instruments could not be run on the Command Line Tools installation. The relative costs of shader arithmetic, texture latency, memory bandwidth and occupancy remain unmeasured. The march is the immediate optimization target. Xcode replay can test whether conserving volume samples or improving texture locality yields the larger gain. [Apple’s capture instructions](https://developer.apple.com/documentation/xcode/capturing-a-metal-workload-programmatically)

Full distributions, elapsed duration, environment and configuration for each case are in [Validation/Benchmarks](../Validation/Benchmarks).
