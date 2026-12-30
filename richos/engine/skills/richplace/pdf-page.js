// Run with /usr/bin/osascript -l JavaScript. Uses macOS frameworks without a GUI.
ObjC.import("AppKit");
ObjC.import("PDFKit");

function run(args) {
    const [source, number, mode, dpi = "144"] = args;
    if (args.length < 3 || args.length > 4 || !/^[1-9][0-9]*$/.test(dpi) || !/^[1-9][0-9]*$/.test(number) || !["text", "png"].includes(mode)) {
        throw new Error("Expected PDF path, page number starting at 1 and text or png");
    }
    const doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(source));
    if (!doc || doc.isNil() || doc.isLocked) throw new Error("Cannot read this PDF");
    if (Number(number) > doc.pageCount) throw new Error("PDF has " + doc.pageCount + " pages");
    const page = doc.pageAtIndex(Number(number) - 1);
    if (mode === "text") return ObjC.unwrap(page.string) || "";
    const size = page.boundsForBox($.kPDFDisplayBoxCropBox).size;
    const edge = Math.ceil(Math.max(size.width, size.height) * Number(dpi) / 72);
    if (!Number.isSafeInteger(edge) || edge < 1) throw new Error("Invalid page dimensions");
    const image = page.thumbnailOfSizeForBox($.NSMakeSize(edge, edge), $.kPDFDisplayBoxCropBox);
    const bitmap = $.NSBitmapImageRep.imageRepWithData(image.TIFFRepresentation);
    const png = bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
    if (!png || !png.length) throw new Error("Cannot render this page");
    $.NSFileHandle.fileHandleWithStandardOutput.writeData(png);
}
