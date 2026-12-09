# Architecture

Pyroclast is a native SwiftUI and Metal effects lab. The engine uses right-handed world coordinates with Y up and a flat ground at Y = 0. Its simulation distances and rates are expressed in virtual metres and seconds. Pressure-front parameters control visual distortion and dust.

## Decision

| Approach | Fidelity and interaction | GPU cost and scalability | Decision |
| --- | --- | --- | --- |
| Dense Eulerian flow with pressure projection | Coherent transport and obstacle boundaries. Pressure projection resolves incompressible flow. | Velocity, pressure, divergence and several solver sweeps per event. Large grids spend bandwidth on empty cells. | Retain grid advection and buoyancy. Leave pressure projection for a measured comparison. |
| Analytic field synthesis | Strong silhouette control, inexpensive event replay, and typically limited material persistence. | Small state. Noise and evaluation cost move into the ray march. | Use it for source lobes, velocity forcing and subvoxel detail. |
| Particle-to-density reconstruction | Local impulses and flexible emitters. Density quality depends on reconstruction and coverage. | Splatting introduces scatter, overdraw, contention or sorting. | Keep particles for sparks and fragments. |
| Hybrid local grids and procedural detail | Advected smoke, fuel and temperature with art-directed breakup and coherent rolling motion. | Two field sets and one light cache per slot. Lower grid and particle budgets for secondary events. | Shipped. |

Semi-Lagrangian transport gives stable backtracing with hardware interpolation. Repeated interpolation still smooths the field. Render-space detail restores part of the spectrum at a lower application cost than stepping a larger volume at 60 Hz. A grid with pressure projection would improve flow around obstacles and provide a stronger velocity model at the cost of additional sweeps. [Stam’s Stable Fluids publications](https://www.dgp.toronto.edu/~stam/reality/Research/pub.html), [Crane, Llamas and Tariq](https://www.cs.cmu.edu/~kmcrane/Projects/GPUFluid/paper.pdf), [Guerrilla’s Nubis³](https://www.guerrilla-games.com/read/nubis-cubed)

## Frame flow

```mermaid
flowchart TD
  UI[SwiftUI inspector and MTKView input] --> Timeline[Fixed-step clock and burst slots]
  Timeline --> Fields[Private 3D media and velocity ping-pong]
  Timeline --> Particles[Private GPU particle buffers]
  Fields --> Cache[Half-grid light and occupancy cache]
  Cache --> Tiles[Conservative screen tile mask]
  Tiles --> March[Local bounds and shared ray integration]
  Scene[Instanced range geometry and sun shadow map] --> Depth[Scene-resolution HDR and ray distance]
  Fields --> March[Local bounds and shared ray integration]
  Cache --> March
  Depth --> March
  March --> History[Flow-aware volume history]
  History --> Composite[Depth-aware upsample and distortion]
  Depth --> Composite
  Particles --> Composite
  Composite --> Spatial[Optional MetalFX HDR spatial upscale]
  Spatial --> Output[Bloom and sRGB display transform]
```

The viewport and offscreen tool share `Renderer`. The application owns input, camera, preset files, frame pacing and metrics. `VolumeSimulation` owns event placement, expiry, slot reuse, compute dispatch and field identity. `TestRange` owns the small static scene and ray picking. `PipelinePasses` contains rendering and presentation encoders. `Shaders` contains separate source files for simulation, lighting, scene, noise, particles, integration and post-processing.

An event starts with eight deterministic sources. A reset flag initializes the output grid and particle buffer without a separate clear. The fixed 60 Hz tick advects with an RK2 trace, consumes fuel, emits soot and cools the media. Radial forcing, directional variation, solenoidal flow, a rolling toroidal force, wind and buoyancy drive movement. Each event bakes signed distances to nearby solid props into the spare channel of its velocity grid. Solid cells exclude smoke, and the distance gradient removes inward flow near a wall. Debris tests its travel segment against the same box proxies and rebounds from the first face. Raster depth handles visual occlusion.

At each simulation tick, the encoder snapshots the expanding pressure fronts from fresh events in world space. A slot receives fronts from other bursts, and the volume update tests its bounds against each front before dispatch. The existing media and particle kernels apply a bounded radial impulse as a front passes. Old velocities carry the disturbance into subsequent transport, and sparks respond more strongly than debris. Particle positions are tested in world space even when they have left their original grid.

## Storage and scheduling

| Storage | Format and lifetime |
| --- | --- |
| Media | Two private RGBA16F 3D textures per slot for density, temperature, fuel and voxel age |
| Motion | Two private RGBA16F 3D textures per slot for XYZ velocity and the static signed distance to props |
| Light / occupancy | One private half-grid RGBA16F 3D texture per slot |
| Noise | One 64³ private RGBA8 3D texture baked at startup |
| Particles | One private array of 48-byte records per slot |
| Opaque and HDR scene | RGBA16F scene and composite, R32F ray distance and depth32Float at scene input resolution |
| Tile culling | Small per-slot occupancy bounds and one 32-bit mask per 16×8 volume tile |
| Reconstruction | Five private RGBA16F textures at the volume render resolution |
| MetalFX output | One drawable-sized RGBA16F image when Spatial is active |
| Bloom and sun map | Two quarter-scene-resolution RGBA16F images and one 1024² depth32Float map |
| CPU-visible resources | Constant blocks, instance data and sampled diagnostics |

All interactive work uses a serial Metal queue. Metal tracks cross-encoder dependencies for the private textures. Compute barriers separate dependent substeps within the same encoder. The interactive driver admits two frames in flight and drops new draws when both entries are busy. Resizing swaps target sets while Metal retains the previous resources for already-submitted work. Synchronous waits are confined to startup and offscreen tools. [Apple’s Metal resource storage guidance](https://developer.apple.com/documentation/metal/setting-resource-storage-modes)

Priority slots hold denser grids and more particles. A distant trigger prefers a secondary slot. Saturated pools replace the least prominent event by age and distance. Active events maintain simulation continuity off-camera while frustum rejection skips their lighting and rendering. Separate Metal function-constant specializations cover single and overlapping domains. Current CPU/GPU buffer layouts are checked at startup and in tests.

Dense local slots guarantee predictable allocation and permit uniform texture filtering. Sparse bricks would need indirection and filtering across brick seams. The light cache reduces occupied cells to conservative rectangles before each march. This preserves sampling in tiles with visible material and skips integration in empty tiles. When only the volume scale changes, the renderer reuses the scene textures and MetalFX scaler.

The optional MetalFX path scales the fully composed HDR color. Its private input and output textures use the formats and resource usage specified by the scaler. Pyroclast’s volume history uses simulation velocities. Whole-scene temporal scaling would also require motion vectors and reactive data for the opaque scene, transparent particles and changing emission. [Apple’s spatial scaler](https://developer.apple.com/documentation/metalfx/mtlfxspatialscalerbase) · [Apple’s temporal scaler](https://developer.apple.com/documentation/metalfx/mtlfxtemporalscalerbase)
