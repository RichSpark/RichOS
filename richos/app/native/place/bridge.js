// This is the only code in the page. Project JavaScript runs in a separate
// blob worker with no window, file URL, native handler or network access.
function installPlaceWorker(library) {
  window.placeSetup = ({scripts, files, first}) => {
    const script = [
      library,
      "\n;let drawFrame;\nself.onmessage = async ({data}) => {\ntry {\n",
      "if (data.files) drawFrame = await (async (files) => {\n",
      scripts.join("\n;\n"),
      "\n;return frame;\n})(data.files);\n",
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
      worker.postMessage({index:first + index, files:index === 0 ? files : null});
    });
  };
}
