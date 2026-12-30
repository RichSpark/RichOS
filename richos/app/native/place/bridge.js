// This is the only code in the page. Project JavaScript runs in a separate
// blob worker with no window, file URL, native handler or network access.
function installPlaceWorker(library) {
  window.placeSetup = async ({scripts, files, first, frames, fps = 24, trace = false}) => {
    // WebKit cannot read image Blobs in this offline worker. Decode only
    // embedded raster images here, then transfer them with the first frame.
    const pictures = new Map();
    for (const encoded of Object.values(files)) {
      const mime = encoded.startsWith("iVBORw0KGgo") ? "png" :
        encoded.startsWith("/9j/") ? "jpeg" :
        /^UklGR.{6}XRUJQ/.test(encoded) ? "webp" : null;
      if (!mime || pictures.has(encoded)) continue;
      const image = new Image();
      image.src = "data:image/" + mime + ";base64," + encoded;
      await image.decode();
      pictures.set(encoded, await createImageBitmap(image));
    }
    const script = [
      library,
      "\n;let drawFrame, shot;\nself.onmessage = async ({data}) => {\ntry {\n",
      "if (data.files) { bitmap.pictures = data.pictures; self.placeFPS = data.fps; }\n",
      "if (data.files) drawFrame = await (async (files) => {\n",
      scripts.join("\n;\n"),
      "\n;return frame;\n})(data.files);\n",
      "if (data.trace) {\n",
      "  if (!shot) shot = await drawFrame(data.index, data.frames);\n",
      "  const {done,value} = await shot.next();\n",
      "  if (done) postMessage({done}); else postMessage({scene:value}, [value]);\n",
      "  return;\n",
      "}\n",
      "const surface = await drawFrame(data.index);\n",
      "const picture = await createImageBitmap(surface.domElement || surface);\n",
      "postMessage({picture}, [picture]);\n",
      "} catch (e) { postMessage({error:String(e), stack:e.stack}); }\n};"
    ];
    const url = URL.createObjectURL(new Blob(script, {type:"text/javascript"}));
    let worker;
    const canvas = document.createElement("canvas");
    const context = canvas.getContext("2d");
    window.placeFrame = index => new Promise((resolve, reject) => {
      if (!worker) {
        worker = new Worker(url);
        URL.revokeObjectURL(url);
      }
      worker.onerror = e => reject(new Error(e.message + " at line " + e.lineno));
      worker.onmessage = ({data}) => {
        try {
          if (data.error) throw Error(data.error + "\n" + (data.stack || ""));
          if (trace) {
            if (data.done) return resolve("");
            if (!(data.scene instanceof ArrayBuffer) || !data.scene.byteLength) throw Error("Expected traceScene output");
            const bytes = new Uint8Array(data.scene), parts = [];
            // Full triples until the final chunk. Avoid spreading an entire scene on the stack.
            for (let i=0; i<bytes.length; i+=24576) {
              parts.push(btoa(String.fromCharCode(...bytes.subarray(i,i+24576))));
            }
            resolve(parts.join(""));
            return;
          }
          const {picture} = data;
          canvas.width = picture.width;
          canvas.height = picture.height;
          context.drawImage(picture, 0, 0);
          picture.close();
          resolve(canvas.toDataURL("image/png").split(",")[1]);
        } catch (e) {
          reject(e);
        }
      };
      if (index === 0) {
        worker.postMessage({index:first, files, pictures, trace, frames, fps}, [...pictures.values()]);
        pictures.clear();
      } else {
        worker.postMessage({index:first + index, trace});
      }
    });
  };
}
