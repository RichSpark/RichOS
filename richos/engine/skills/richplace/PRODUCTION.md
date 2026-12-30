# RichPlace project files

Use `mcp__richos_work__place_draw`. The app provides a shared folder per assignment. In a standing session give it the current `obligation_id` from Stu. A bound session already knows it. Use relative file names inside the project. The returned folder is absolute. Everyone can work on the same files. Agree among yourselves who is editing each. Save alternatives under different names. Speak to Stu normally.

- `starter: true` copies missing starter files and leaves your edits alone. `read` lists text files to return. A call with just the assignment lists the folder. `write` maps file names to text, including JavaScript, design notes and the person's practical plan. `binary` maps files to base64.
- `photos` maps local names to original photo attachment paths from this conversation. They become local JPEG copies. Use them only for the intended purpose. `stock` downloads named public assets from [the catalog](sources.json) when authorized. Only the fixed public file requests leave the app.
- `scripts` gives JavaScript files in load order. `assets` names any other local files needed. They are available in `files` by name as base64. The offline worker has Three.js, OffscreenCanvas and no host or network access. Use `await bitmap(files[name])` for an image, `bytes(files[name])` for binary and `group(files, folder)` to gather a model's files. Include every required texture and buffer. `await placeModel(group(files, folder), THREE)` makes a builder for the catalog models. `placeFinish` handles the supplied floor maps.
- The scripts share a scope. Define `frame(index)` to return a canvas, image bitmap or renderer, possibly asynchronously. Reuse objects between frames. Compute the state from the absolute frame index so any section can be redrawn independently. `frame` in a tool call selects the first frame, starting at zero. `frames` selects how many to draw. `output` names the PNG or MP4. Video uses 24 frames per second. Three minutes is the technical export ceiling.
- `join` lists compatible MP4 clips in order for FFmpeg. Give `output` a fresh MP4 name. `look` names the actual file to inspect. On video, use `frame` to see a decoded frame or add `frames` to inspect a sequence in reading order. These are pictures, not continuous playback.
- Rich or Stu can hand over an existing file with `richos_files.attach_file` and its full path. Keep the originals private. Open the exported results and check that they agree. Save new work separately from files already handed over.

## Reviewing motion

Inspect the actual animatic and final export with `look`. Start with the sequence in order. Read consecutive frames across each camera move, transition, hold and loop seam. Use overlapping ranges to keep the lead-in and exit visible. For a close inspection, request one frame at a time. A partial final row of a contact sheet may contain blank cells.

For the app’s constant 24 fps export, frame n starts at n / 24 seconds. Count the intervals between observations. For a different source use its own presentation times. Follow a landmark in screen coordinates and compare its displacement per second with the camera path and angular change over the same interval. Use the scene code for transforms and the decoded image for visibility. Split the calculation at deliberate cuts. Check action phase and screen position across the cut separately. Look for a one-frame pop even when average speed is low.

Check the revision at the same action and the adjacent transitions. Report the frames and timing examined, any missing coverage and the effect of the repair. A frame review can establish a visible defect. It cannot establish an actual audience reaction.

## Editable starting points

[studio.js](starter/studio.js) supplies a camera, lighting, materials, geometry, furniture, a continuous path and side-by-side comparison. [people.js](starter/people.js) provides standing and seated figures for staging, with joints for gaze, gesture and contact. [workspace.js](starter/workspace.js) builds a desk and monitor at the intended size. Use the actual measurements and orient the chair toward the work. Replace staging geometry for close-ups. All can change.

For example, include `studio.js` before your own scripts. A project can create `const s = studio(width, height)`, add the actual shell and contents to `s.world`, set `s.daylight(target, direction, span)` with vectors and a shadow extent in metres and expose `function frame(i) { return s.view(eye(i), focus(i), lens); }`. Camera positions and targets are Three.js vectors. Draw a single moment with `scripts`, `frame` and `output`. No shot list is consumed by the tool.

Optional helpers include `parquet(x,y)` for seamless herringbone grain and `intersects(start,end,box,halfSize)` to sweep a moving envelope past a Three.js Box3. Check contact, opening arcs and visibility from actual viewpoints too. WebGL uses rasterized light. A photorealistic result must stand up to inspection. Use only renderers already available and authorized.
