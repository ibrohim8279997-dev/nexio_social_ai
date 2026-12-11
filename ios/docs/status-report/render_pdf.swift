// Renders an HTML file to a paginated landscape A4 PDF with WebKit. Usage: swiftc render_pdf.swift -o render_pdf && ./render_pdf in.html out.pdf
import AppKit
import WebKit

final class Printer: NSObject, WKNavigationDelegate {
    let out: URL
    var web: WKWebView!
    var window: NSWindow!
    init(out: URL) { self.out = out }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 842, height: 595)
        info.orientation = .landscape
        info.topMargin = 30; info.bottomMargin = 30; info.leftMargin = 30; info.rightMargin = 30
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        let op = w.printOperation(with: info)
        op.showsPrintPanel = false; op.showsProgressPanel = false
        op.runModal(for: window, delegate: self, didRun: #selector(done(_:success:contextInfo:)), contextInfo: nil)
    }
    @objc func done(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        print(success ? "ok" : "fail"); exit(success ? 0 : 1)
    }
}

let args = CommandLine.arguments
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let printer = Printer(out: URL(fileURLWithPath: args[2]))
printer.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 782, height: 535), styleMask: [.titled], backing: .buffered, defer: false)
printer.web = WKWebView(frame: NSRect(x: 0, y: 0, width: 782, height: 535))
printer.web.navigationDelegate = printer
printer.window.contentView = printer.web
printer.web.loadHTMLString(try! String(contentsOfFile: args[1], encoding: .utf8), baseURL: nil)
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("timeout"); exit(2) }
app.run()
