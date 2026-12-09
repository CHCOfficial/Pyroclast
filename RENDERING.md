# Rendering

## Integration

The opaque pass stores linear world-space ray distance alongside HDR color and raster depth. For each low-resolution pixel, a camera ray clips against every visible local domain and stops at the opaque distance. A robust slab test accepts rays starting inside a volume and handles axes parallel to a box face. Outside all intervals the march jumps to the next entry. An occupancy cache permits longer steps across low-density regions, and the ray exits once transmittance falls below 0.014.

The lighting pass reduces the cells above the march’s occupancy threshold to per-slot bounds. Those bounds project to conservative screen rectangles, with a full-viewport rectangle when the bound crosses the near plane. The renderer writes a volume mask for each 16×8 tile. Pixels in empty tiles write transparent media and keep their scene depth for upsampling. In overlapping tiles, the ray still uses the original box intervals and sample phase. The mask only skips cache lookups for volumes that cannot contribute to that tile.

In a sample segment of length Δs, extinction σ and incoming transmittance T, the recurrence is

```text
segment_transmittance = exp(-σ Δs)
radiance += T × source × (1 - segment_transmittance) / σ
T *= segment_transmittance
```

For near-zero extinction, the source weight approaches Δs. With overlap, the integrator sums extinction and source in the shared world-space segment before applying attenuation. This lets smoke from one burst obscure another burst’s emission.

Short, jittered, world-space steps reduce bands. Broad billow noise displaces the sample position inside the volume. A second frequency erodes thin density and gates the emission so different parts of the advected field form ember-colored veins, hot pockets and soot. Fixed-seed tiled textures and slow domain drift keep neighbouring samples coherent.

## Light and fire

Each coarse cell stores estimated directional transmittance, nearby heat response and padded occupancy. Light samples march toward the sun at increasing spacing. The view pass applies a Henyey–Greenstein lobe with an artist-adjustable anisotropy parameter g. Its phase weight relative to isotropic is

```text
p(μ, g) = (1 - g²) / (1 + g² - 2gμ)^(3/2)
```

The cached ambient and heat terms approximate multiple scattering and internal bounce. They reveal structure in shadow and become inexpensive trilinear fetches in the march. An artistic temperature ramp and fuel-dependent reaction control HDR emission. Opaque surfaces receive an evolving warm flash and broad smoke shadow projected onto the ground. Conventional geometry shadows use a cached directional depth map and filtered comparison sampling.

Foreground smoke and opaque depth dim sparks and fragments. Smoke attenuation for each particle uses the representative depth of the volume, an approximation that is most reliable with a single layer.

## Resolution and compositing

The renderer stores premultiplied radiance and opacity along with representative distance, opaque distance and integrated heat. A bilateral four-tap reconstruction prevents low-resolution samples from freely crossing scene-depth boundaries. A bounded heat offset and a short-lived shock front refract the opaque image when depth agrees. Ground Impact also injects a shallow particulate front into the simulation. The composite stays linear HDR through particle blends and quarter-scene-resolution bloom, then passes through a filmic shoulder and the sRGB display transform.

Temporal resolve backtraces the representative world point with the dominant volume’s velocity and the elapsed simulation time before projecting into the previous camera. Hot regions use less of that displacement. Depth, opacity, heat, and the contributing volume constrain history. Four adjacent samples bound the reprojected RGB and alpha. History resets after camera cuts, changes to settings or dimensions, and changes to the visible volume set. Reference mode uses native-resolution sampling and a stable sample pattern. Its higher grid also changes the solution, so use a fixed High grid with `--scale 1 --temporal off` to isolate reconstruction.

The motion estimate uses one depth and one velocity per ray. Fine flame tongues and overlapping layers move within that footprint, which limits valid history at rapid ignition and when the camera moves through a plume. The renderer rejects uncertain history and retains a small amount of grain in those regions. [Schneider and Vos on practical real-time volume lighting and sampling](https://advances.realtimerendering.com/s2017/Nubis%20-%20Authoring%20Realtime%20Volumetric%20Cloudscapes%20with%20the%20Decima%20Engine%20-%20Final%20.pdf)

With MetalFX Spatial, the scene, composite and particles render at the chosen scene input scale. The volume scale applies within that input. MetalFX scales the completed RGBA16F color to the drawable size in HDR mode. The bloom and tone passes read that scaled image. Spatial mode requires color only, so the app can use its dedicated volume history without supplying guessed whole-scene motion vectors for evolving fire, smoke and particles. [Apple’s MetalFX HDR processing mode](https://developer.apple.com/documentation/metalfx/mtlfxspatialscalercolorprocessingmode/hdr)
