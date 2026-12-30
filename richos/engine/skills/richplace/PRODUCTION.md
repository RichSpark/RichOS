# RichPlace project files

This is a tool reference. Consult the relevant section when you need it. Examples show how to call a tool. Choose the assets, techniques, viewpoints and outputs for the current brief.

Use `mcp__richos_work__place_draw`. For an independent session include the current `obligation_id` from Stan on **every** call, including the examples here. An assignment-bound session already has that ID. Ask Stan if it is unclear. Keep the same assignment for related work.

A call with just the assignment lists project files. The first returned path is the absolute project folder. Use absolute paths with Read, Write and Edit. Run local commands from that folder. Tool arguments for project files are relative to it. Give Stan absolute paths for delivery. Coordinate edits through Stan and use separate names for alternatives. Save new work separately from files already handed over.

When the user asks to revise or carry on, Stan uses `continue_from` with the earlier project’s obligation_id in this conversation **before** dispatching anyone. This copies its files into the empty new assignment. A stopped or failed job stays closed. Inspect which outputs are sound and reuse them. Work only under the new ID.

## Working in the shared folder

- `starter: true` copies missing helper scripts without overwriting edits. Write the scene itself in a separate project script. When resuming, inspect the actual local copies before using a newer helper signature.
- `photos` maps a relative file name to an absolute attachment path in this conversation. Keep the extension to preserve the entire file, including original pixels or all PDF sheets. A JPEG conversion uses the original resolution. Converting a PDF to a JPEG also keeps the full PDF beside that preview. Treat source metadata as private.
- To inspect a PDF sheet use `{"look":"plan.pdf","page":2,"dpi":200,"output":"sheet-2.png"}`. Pages start at one. Choose resolution for the details that matter. With a PNG output you get a smaller preview and the full raster on disk. Keep the source PDF for text, vectors and measurements.
- To inspect any page of an authorized local PDF in Bash, use `/usr/bin/osascript -l JavaScript "$RICHOS_ENGINE_ROOT/skills/richplace/pdf-page.js" "$pdf" 2 text` with the absolute PDF path and a page number starting at 1. For a scan or drawing, replace `2 text` with `2 png > sheet-2.png` and Read the new file. Use a fresh name in the project. Check the image for labels and dimension lines even when text extraction works.
- `stock` accepts authorized asset names from [the catalog](sources.json). Catalog downloads use fixed public URLs. Keep private material out of web queries.
- `scripts` lists project scripts in execution order. They share one scope in an offline worker with Three.js and OffscreenCanvas. Put `studio.js` first when using the starter. It already defines `V` as `THREE.Vector3`. Put the script defining `frame(index)` last. Return a canvas, image bitmap or renderer, optionally asynchronously.
- `assets` lists individual project files needed by this view. Include the buffers and textures a model uses. The worker receives base64 in `files[name]`. Use `await bitmap(files[name])` for images and `bytes(files[name])` for binary. For a catalog model, `const build = await placeModel(group(files, folder), THREE)` returns a builder. Place `build({size})` in the scene. For floor maps use `await placeFinish(group(files, folder), THREE)`.
- Keep just the assets the view needs in memory. Use `trace.textures` for image maps needed only by the path tracer.

## Rendering and inspecting

For example, after writing `scene.js`, draw a still with `{"scripts":["studio.js","scene.js"],"frame":48,"output":"view.png"}`. Include any other scripts and assets the scene uses. The tool returns a preview up to 1024 pixels on the long side. Inspect the saved full-resolution PNG for detail. Independent renders can run at the same time. Use fresh output names. Writers to the same file wait for one another and a render can replace an existing file. Wait for an input to finish before using it in another call.

If WebKit reports only “Script error” at line zero, check the combined source for syntax errors and repeated declarations. In the project folder, list the same scripts in the same order as the draw call. This parses the shared scope without running it.

```bash
{ printf '(async (files) => {\n'; for f in studio.js scene.js; do cat "$f"; printf '\n;\n'; done; printf 'return frame;\n});\n'; } | node --check -
```

For a film use an MP4 `output` and supply `frames`, the number of frames to draw. It defaults to one. `frame` sets the first **scene** index, starting at zero. Compute each pose from the supplied index so it can be redrawn independently. The resulting clip starts at **file** index zero even when rendering from scene index 48. Inspect its first frame with `{"look":"clip.mp4","frame":0}` in a separate call. Use the actual output name. The returned range and times refer to that file.

The renderer writes silent Rec. 709 video. Set `fps` to the selected frame rate, for example `30` or `"30000/1001"`. Existing scripts default to 24. Use `globalThis.placeFPS` in scene scripts to evaluate motion at the export rate. Use a common rate for clips joined without re-encoding. For a straight assembly, `join` takes project MP4 names in edit order and `output` takes a fresh MP4 name. Keep dimensions and encoding consistent. This copies video only. The three-minute technical ceiling applies to the assembled export. Reopen and inspect the exact files Rich or Stu will attach with `richos_files.attach_file`.

## Path tracing

Use the bundled Metal renderer for physically lit scenes. No compiler, downloads or custom binaries are needed. Keep the same geometry and camera choreography across previs and finishing. Choose the frame size and quality for the detail that has to survive the export. Check a demanding frame before committing the shot.

Include `trace.js` from `starter`. In the shot script return a scene buffer instead of a canvas. For example, given a Three.js scene named `world`, a mesh named `panel` and a camera function `viewAt`:

```js
function frame(first, frames) {
  return traceScene({world, first, frames, pose(t) {
    panel.rotation.y = angleAt(t);
    const {eye, target, fov} = viewAt(t);
    return {eye, target, fov};
  }});
}
```

Draw with `{"scripts":["trace.js","geometry.js","shot.js"],"trace":{"width":1280,"height":720,"samples":16},"output":"light.png"}`. For a shot use MP4 and the selected frame range. Use `pose(t)` to set absolute transforms for fractional scene frames including shutter samples. Specify vertical FOV in degrees, focus distance or point and aperture radius in metres. The default shutter spans half a frame with two motion samples for animation. Set `sub` to change motion samples, no higher than `trace.samples`. Use `warm` in trace settings to settle temporal filtering on the first pose.

- Use one material per mesh. Split material groups and instances first. Mark helpers with `userData.lookSkip=true` on each excluded mesh. Keep topology, visibility and materials fixed per shot. Rigid motion, skinning and morphs export automatically. Mark other animated vertices with `mesh.userData.deform=true`. For dense point caches render in sections with handles and inspect continuity.
- Set `material.userData.look` on standard materials. Supported kinds include paint, planks, wood, weave, rug, stone, steel, sheer, glass, skin, hair, knit, rib and texture. Use metre UVs for fabric with `pitch` in metres. For mapped surfaces specify e.g. `{kind:"texture",texture:"linen.png",scale:1}` with normalized UVs and include the image in `trace.textures`, e.g. `"textures":["linen.png"]` inside `trace`. These PNG and JPEG maps go straight to Metal without using the worker input allowance. Use `assets` for files that JavaScript itself reads. Texture RGB multiplies linear base colour. Set `normal` to a tangent-space normal map, `relief` to its strength and `flip:true` for inverted V coordinates. Include the normal map in `trace.textures` too. Atlas large collections if they exceed the 31 texture bindings.
- Use `trace.state` to replace default sky lighting. For a window add `portals:[{p,u,v}]` to traceScene. Give a corner and two full edge vectors whose cross product faces outdoors. Model the actual openings. Sky uses linear RGB arrays for zenith, horizon and ground multiplied by level. Optional sun uses elevation and azimuth in degrees from +Z toward +X, lux, kelvin and angular softness.
- Place practicals on fixed scene nodes with e.g. `node.userData.lamp={id:"task",lm:600,radius:.03,kelvin:2900}`. For an emitting rectangle use `rect:[width,height]` and nits. Set dimmers and exposure in `trace.state`, e.g. `{"lamps":{"task":1},"picture":{"ev100":6,"whiteKelvin":3600}}`. Use `fade:{from,until,to}` for a transition to a second lighting state in clip-local frames. Match light positions and sun direction across the fade. Inspect shadows on both sides of any moving occluder.

## Fabric in motion

Use `cloth.js` for an indexed sheet or garment. Call `const drape = placeCloth(mesh,{frames, pin, contacts, floor})` once before the shot. In `pose(t)`, call `drape(t)` to sample or revisit the baked motion. Include the whole frame range, with a lead-in for settling. Use mesh-local metres throughout.

- Return a moving Three.js vector from `pin(vertexIndex,t)` for attached vertices and null for free fabric. Return an array of `{a,b,radius}` from `contacts(t)` for body and furniture capsules, using vector endpoints. Omit b for a sphere.
- Tune stretch and bend compliance, damping and contact thickness. Optional `self` is particle separation in metres. Set it below the shortest edge. Inspect collisions and folds at the tightest poses. Particle contact can miss a thin edge or a fast move. Refine the mesh, collision shapes and substeps where the shot needs it.

## Generating and editing images

Use a separate `place_draw` call for image generation. Set `generate` to the visual brief and `output` to a fresh PNG name. Add `references` with the project PNG or JPEG names for an edit. Use `transparent: true` for cutouts. For this generation request, OpenAI receives the brief and selected images through the connected Codex account. When permission covers only descriptions and generated references, exclude source files and their crops, tracings or identifiable derivatives. This permission is separate from the team's use of its model provider. Use authorized material, crop out irrelevant details first and omit names and locations. Never send the whole project or ask for a key.

For example, `{"generate":"Keep the weave and scale. Remove the folds and uneven illumination for seamless upholstery albedo.","references":["swatch.png"],"output":"linen.png"}`. The tool returns a preview and the project file. Open the full result. Compare proportions, viewpoint, light, material response and identity against the sources. Check actual alpha over light and dark backgrounds. Describe specific corrections with the previous PNG as a reference. Preserve successful versions. If a call is interrupted, check the project and report uncertain completion to Stan before requesting another generation. Tell Stan if the connection or allowance is unavailable.

Keep measured geometry authoritative. Use images for design studies, look development and production textures. Fit them to the model with appropriate UVs, depth, occlusion and contact shadows. Check the result in motion across the actual camera move.

## Reviewing motion

Use the installed `watch-video` skill for a reference film, the animatic and the actual final export. In Bash change to the project folder first. Set `tools="$RICHOS_ENGINE_ROOT/skills/watch-video"` and `work="$(mktemp -d "$PWD/video-XXXXXX")"`. Run `"$tools/watch.sh" "$film" "$work" --every 1` with the absolute local film path. Read `watched.md` and the indexed images from start to finish. Silence needs no transcription. For a closer view use `"$tools/frames-at.sh" "$film" "$work/detail" --at "$times"` with comma-separated presentation times. Follow the skill’s cleanup instructions. Use `look` for exact frame indices and contact sheets when needed. Read consecutive frames across each camera move, transition, hold and loop seam. For contact sheets, start with 12 consecutive frames per picture. Overlap ranges to keep the lead-in and exit visible. For a close inspection, request one frame at a time. A partial final row of a contact sheet may contain blank cells.

In a constant-rate export frame n starts at n divided by the frame rate in seconds. Count the intervals between observations. For a different source use its own presentation times. Follow a landmark in screen coordinates and compare its displacement per second with the camera path and angular change over the same interval. Use the scene code for transforms and the decoded image for visibility. Split the calculation at deliberate cuts. Check action phase and screen position across the cut separately. Look for a one-frame pop even when average speed is low.

Check the revision at the same action and the adjacent transitions. Report the frames and timing examined, any missing coverage and the effect of the repair. A frame review can establish a visible defect. It cannot establish an actual audience reaction.

## Editable starting points

[studio.js](starter/studio.js) supplies a camera, lighting, materials, geometry, furniture, a continuous path and side-by-side comparison. [people.js](starter/people.js) provides standing and seated figures for staging, with joints for gaze, gesture and contact. [workspace.js](starter/workspace.js) builds a desk and monitor at the intended size. Use the actual measurements and orient the chair toward the work. Replace staging geometry for close-ups. All can change.

A project can create `const s = studio(width, height)`, add the actual shell and contents to `s.world`, set `s.daylight(target, direction, span)` with vectors and a shadow extent in metres and expose `function frame(i) { return s.view(eye(i), focus(i), lens); }`. Camera positions and targets are Three.js vectors. Draw a single moment with `scripts`, `frame` and `output`. No shot list is consumed by the tool.

Optional helpers include `parquet(x,y)` for seamless herringbone grain and `intersects(start,end,box,halfSize)` to sweep a moving envelope past a Three.js Box3. Check contact, opening arcs and visibility from actual viewpoints too. WebGL uses rasterized light. A photorealistic result must stand up to inspection. Use only renderers already available and authorized.

## Finishing a scene

Call `starter: true` again on an existing assignment to obtain missing helpers. Read and edit the copies. Pass only the scripts in use, starting with `studio.js` and ending with your own script. All examples below assume metres, positive Y up and an existing `const s = studio(width, height)`. Derive dimensions, openings, fixtures and camera positions from the project. Preserve an untouched copy of the chosen design.

- [interiors.js](starter/interiors.js) supplies `const kit = placeInteriors(s, textures)`. Give it a Map keyed by `"wood"` and `"cloth"` with color textures in sRGB. Set the repeat from the measured grain or weave. `kit.finish({shape,size,position,rotation,color})` uses the existing furniture shapes, metre dimensions and centre, with yaw from `rotation[1]` in degrees. Direct calls to `s.place` take yaw in radians. It adds seam piping, supports and optional lamp power. `kit.table(diameter,height,floorPoint)` and `kit.cup(parent,x,y,z,yaw)` use the support surface as origin. Check lip thickness, daylight through the handle, contact and reach at the closest shot. `kit.contact(parent,x,y,z,width,depth,weight)` adds short-range soft contact to a horizontal surface. Avoid doubling baked shade.
- [planting.js](starter/planting.js) supplies `placePlant({height,spread,tree,seed,color})`. Place at soil height. Choose the habit, silhouette and branch distribution from evidence. Vary seeds between plants, keep them fixed between frames and layer real depths for parallax. Check clearances on the finished mesh.
- [daylight.js](starter/daylight.js) bakes a filtered 3D occupancy field. After furnishing, call `placeDaylight(s,{bounds,openings,staticRoot})` with a THREE.Box3 enclosing the space and an array of windows. Give each window a world centre `center`, inward `normal` (both THREE.Vector3) and `area` in square metres. Pass the static group or flag moving meshes with `userData.dynamic = true`. Rebuild after changing fixed geometry. Dispose the previous bake first. Inspect occlusion at chair legs, corners and under furniture. Large oblique objects can over-shade their bounding boxes. Split the geometry or exclude them as appropriate.
- `kit.glazing(panes)` takes window boxes in the same coordinates as furniture. Call `capture(point)` on its return value with a THREE.Vector3 near the room side of the pane. Use separate reflection probes for distinct sightlines. Inspect glazing from each camera. The static cubemap cannot reflect moving subjects accurately. Keep private material out of reflected views.
- [casting.js](starter/casting.js) supplies `placePortrait` for sampling matching views, `placeLoft` for fitted volumes, `placeExpression` for local facial morphs, `placeHand` for articulated fingers and `placeReach` for a two-bone reach. Read its coordinate conventions. Fit closed contours at the actual camera angles. Identify joints and landmarks before fitting. For a side photograph measured in pixels (forward coordinate z, down coordinate y), pass a textured material and `uv:(x,y,z)=>[z/width,1-y/height]` instead of `paint` when the map uses bottom-left UVs. Trace sections in the same image space as the UVs. If the contour coordinates were mirrored, reverse the horizontal UV to sample the original photograph. Check texture orientation with one landmark. Use separate fitted volumes for head, torso, sleeves and hands. Keep the UVs in the bind pose when the joints move. Register side, front and reverse photographs against the same body. Preserve a textured reference for direct comparison. Use neutral light and test against the room light. Model occluded surfaces revealed by the move. Check hands, head turns, eyelids and fabric tension at shot resolution. Solve the wrist from the finger pad contact, then the elbow from the shoulder, wrist and pole. A null result means the target cannot be reached in that pose.
- [optics.js](starter/optics.js) supplies a focus pass, depth-aware contact shadows, highlight roll-off and subframe integration. Start with `const lens = placeLens(s,{sun,samples:1})`. Define `function frame(i){return lens.capture(i,pose);}` where `pose(t)` sets all animation at fractional frame t and returns `{eye,target,focus,fov}`. Use world vectors, vertical field of view in degrees and a subject point or axial focus distance. Use `lens.capture(i,pose,{cut:true})` at a cut to avoid sampling the adjacent shot. Compare the same move with a higher sample count and a shutter fraction chosen for the action. Inspect fine edges, temporal noise, reflections and exposure across adjacent frames. Adjust aperture, softness and exposure at the working resolution. Check the returned `hdr` flag before relying on highlight recovery.
