// Run with /usr/bin/osascript -l JavaScript. Uses macOS frameworks without a GUI.
ObjC.import("AppKit");
ObjC.import("PDFKit");

function run(args) {
    const [source, number, mode] = args;
    if (args.length !== 3 || !/^[1-9][0-9]*$/.test(number) || !["text", "png"].includes(mode)) {
        throw new Error("Expected PDF path, page number starting at 1 and text or png");
    }
    const doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(source));
    if (!doc || doc.isNil() || doc.isLocked) throw new Error("Cannot read this PDF");
    if (Number(number) > doc.pageCount) throw new Error("PDF has " + doc.pageCount + " pages");
    const page = doc.pageAtIndex(Number(number) - 1);
    if (mode === "text") return ObjC.unwrap(page.string) || "";
    const image = page.thumbnailOfSizeForBox($.NSMakeSize(2400, 2400), $.kPDFDisplayBoxCropBox);
    const bitmap = $.NSBitmapImageRep.imageRepWithData(image.TIFFRepresentation);
    const png = bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
    if (!png || !png.length) throw new Error("Cannot render this page");
    $.NSFileHandle.fileHandleWithStandardOutput.writeData(png);
}
