// Writes each page of a PDF as a PNG, to look at the result. Usage: ./page_images in.pdf outdir
import PDFKit
import AppKit
let a = CommandLine.arguments
let doc = PDFDocument(url: URL(fileURLWithPath: a[1]))!
print("pages:", doc.pageCount)
for i in 0..<doc.pageCount {
    let p = doc.page(at: i)!
    let r = p.bounds(for: .mediaBox)
    let img = p.thumbnail(of: NSSize(width: r.width * 1.6, height: r.height * 1.6), for: .mediaBox)
    try! NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(a[2])/p\(i + 1).png"))
}
