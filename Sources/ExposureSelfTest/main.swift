import CoreGraphics
import ExposureCore
import Foundation

// Minimal check runner: `swift run ExposureSelfTest` (XCTest/swift-testing need full Xcode).
// Optional argument: a substring to run only matching checks.

var failures = 0
var ran = 0
/// Recorded from the plain implementation before the unsafe-buffer versions replaced it.
let golden = "RGB8(r: 204, g: 217, b: 206); IntRect(x: 0, y: 0, width: 1, height: 1); IntRect(x: 0, y: 0, width: 66, height: 42); IntRect(x: 0, y: 0, width: 264, height: 168); IntRect(x: 308, y: 210, width: 9, height: 1); f18c646fdbe28261; 666a408d5a97e367; 4dfe3802635b1457; cabf8a05181f9806; 1 0 0 1043834507 false; 37 0 0 1043151884 false; 90 0 0 1041431084 false"
let filter = CommandLine.arguments.dropFirst().first

func check(_ name: String, _ body: () throws -> Void) {
    if let f = filter, !name.localizedCaseInsensitiveContains(f) { return }
    ran += 1
    do { try body(); print("✓ \(name)") } catch { failures += 1; print("✗ \(name): \(error)") }
}

struct Failure: Error, CustomStringConvertible { let description: String }

func expect(_ cond: @autoclosure () -> Bool, _ msg: @autoclosure () -> String = "", line: Int = #line) throws {
    if !cond() { throw Failure(description: "line \(line): \(msg())") }
}

func near(_ a: Double, _ b: Double, _ eps: Double) -> Bool { abs(a - b) <= eps }

// MARK: Colour

check("OKLCH of pure red matches CSS reference") {
    let c = ColorMath.oklch(RGB8(255, 0, 0))
    try expect(c.css == "oklch(62.8% 0.258 29.2)", c.css)
}
check("WCAG black on white is 21:1") {
    try expect(near(ColorMath.wcagContrast(RGB8(0, 0, 0), RGB8(255, 255, 255)), 21, 0.01))
}
check("WCAG #777 on white ~4.48") {
    let v = ColorMath.wcagContrast(RGB8(0x77, 0x77, 0x77), RGB8(255, 255, 255))
    try expect(near(v, 4.48, 0.02), "\(v)")
}
check("APCA black on white ~106, white on black ~-108") {
    let a = ColorMath.apcaContrast(text: RGB8(0, 0, 0), background: RGB8(255, 255, 255))
    let b = ColorMath.apcaContrast(text: RGB8(255, 255, 255), background: RGB8(0, 0, 0))
    try expect(near(a, 106.04, 0.1), "\(a)")
    try expect(near(b, -107.88, 0.1), "\(b)")
}
check("APCA #888 on white ~63") {
    let a = ColorMath.apcaContrast(text: RGB8(0x88, 0x88, 0x88), background: RGB8(255, 255, 255))
    try expect(near(a, 63.06, 0.2), "\(a)")
}
check("hex round trip") {
    try expect(ColorMath.hex(RGB8(18, 52, 86)) == "#123456")
    try expect(ColorMath.parseHex("#123456") == RGB8(18, 52, 86))
}
check("text colour choice") {
    try expect(ColorMath.prefersDarkText(on: RGB8(255, 220, 0)))
    try expect(!ColorMath.prefersDarkText(on: RGB8(20, 60, 200)))
}

// MARK: Image analysis

/// White canvas with a red "button" at (40,30)-(80,50) containing white "text" pixels.
func buttonImage() -> PixelBuffer {
    var b = PixelBuffer(width: 120, height: 90)
    b.fillRect(IntRect(x: 40, y: 30, width: 40, height: 20), with: RGB8(220, 30, 30))
    b.fillRect(IntRect(x: 50, y: 38, width: 10, height: 3), with: RGB8(255, 255, 255))
    return b
}

check("auto-adjust shrinks a loose selection onto the button") {
    let r = ImageAnalysis.autoAdjust(buttonImage(), IntRect(x: 20, y: 10, width: 90, height: 70))
    try expect(r == IntRect(x: 40, y: 30, width: 40, height: 20), "\(r)")
}
check("auto-adjust grows a selection that cuts through the button") {
    let r = ImageAnalysis.autoAdjust(buttonImage(), IntRect(x: 30, y: 35, width: 30, height: 30))
    try expect(r == IntRect(x: 40, y: 30, width: 40, height: 20), "\(r)")
}
check("auto-adjust inside a flat area trims onto the content there") {
    let r = ImageAnalysis.autoAdjust(buttonImage(), IntRect(x: 45, y: 35, width: 20, height: 8))
    try expect(r == IntRect(x: 50, y: 38, width: 10, height: 3), "\(r)")
}
check("single-edge adjust touches only that edge") {
    let r = ImageAnalysis.adjustEdge(buttonImage(), IntRect(x: 20, y: 10, width: 90, height: 70), edge: .top)
    try expect(r == IntRect(x: 20, y: 30, width: 90, height: 50), "\(r)")
}
check("auto-adjust at the bottom image edge does not crash") {
    var b = PixelBuffer(width: 50, height: 40)
    b.fillRect(IntRect(x: 10, y: 20, width: 20, height: 20), with: RGB8(0, 0, 0))
    let r = ImageAnalysis.autoAdjust(b, IntRect(x: 0, y: 25, width: 50, height: 15))
    try expect(r.maxY <= 40, "\(r)")
}
check("balanced selection centres the content") {
    let r = ImageAnalysis.balanced(buttonImage(), IntRect(x: 30, y: 25, width: 60, height: 35))
    try expect(r == IntRect(x: 30, y: 20, width: 60, height: 40), "\(r)")
}
check("cmd-click picks the button") {
    let r = ImageAnalysis.objectBounds(buttonImage(), x: 42, y: 32)
    try expect(r == IntRect(x: 40, y: 30, width: 40, height: 20), "\(String(describing: r))")
}
check("ruler measures the button height and outer distance") {
    let m = ImageAnalysis.measure(buttonImage(), x: 45, y: 40, axis: .vertical, threshold: 8)
    try expect(m?.length == 20 && m?.start == 30, "\(String(describing: m))")
    let w = ImageAnalysis.measure(buttonImage(), x: 45, y: 40, axis: .horizontal, threshold: 8)
    try expect(w == ImageAnalysis.Measurement(start: 40, end: 50), "\(String(describing: w))")
    let o = ImageAnalysis.measure(buttonImage(), x: 55, y: 39, axis: .vertical, threshold: 8, outer: true)
    try expect(o == ImageAnalysis.Measurement(start: 30, end: 50), "\(String(describing: o))")
}
check("pipette: darkest pixel and linear average") {
    var b = PixelBuffer(width: 20, height: 20)
    b.setPixel(11, 9, RGB8(10, 10, 10))
    try expect(ImageAnalysis.darkestNear(b, x: 10, y: 10) == RGB8(10, 10, 10))
    var half = PixelBuffer(width: 2, height: 1)
    half.setPixel(0, 0, RGB8(0, 0, 0))
    // Linear-light mean of black and white is ~#BCBCBC, not #808080.
    try expect(ImageAnalysis.averageColor(half, IntRect(x: 0, y: 0, width: 2, height: 1)) == RGB8(188, 188, 188))
}
check("contrast pair finds text on background") {
    var b = PixelBuffer(width: 40, height: 20)
    b.fillRect(IntRect(x: 5, y: 5, width: 6, height: 2), with: RGB8(30, 30, 30))
    let p = ImageAnalysis.contrastPair(b, IntRect(x: 0, y: 0, width: 40, height: 20))
    try expect(p?.text == RGB8(30, 30, 30) && p?.background == RGB8(255, 255, 255))
}

// MARK: Redaction

check("erase on uniform background removes content") {
    var b = buttonImage()
    Redaction.erase(&b, IntRect(x: 38, y: 28, width: 44, height: 24))
    try expect(ImageAnalysis.isUniform(b, IntRect(x: 0, y: 0, width: 120, height: 90), tolerance: 0))
}
check("erase on a gradient interpolates") {
    var b = PixelBuffer(width: 100, height: 10)
    for x in 0..<100 { for y in 0..<10 { b.setPixel(x, y, RGB8(UInt8(x * 2), 0, 0)) } }
    b.fillRect(IntRect(x: 40, y: 2, width: 20, height: 6), with: RGB8(0, 255, 0))
    Redaction.erase(&b, IntRect(x: 40, y: 2, width: 20, height: 6))
    try expect(b.pixel(50, 5).distance(to: RGB8(100, 0, 0)) <= 2, "\(b.pixel(50, 5))")
}
check("erase on a busy background inpaints without leftovers") {
    var b = PixelBuffer(width: 60, height: 60)
    for x in 0..<60 { for y in 0..<60 { b.setPixel(x, y, (x / 3 + y / 3) % 2 == 0 ? RGB8(0, 0, 0) : RGB8(255, 255, 255)) } }
    b.fillRect(IntRect(x: 20, y: 20, width: 10, height: 10), with: RGB8(0, 255, 0))
    Redaction.erase(&b, IntRect(x: 20, y: 20, width: 10, height: 10))
    try expect((20..<30).allSatisfy { x in (20..<30).allSatisfy { y in b.pixel(x, y).g < 255 || b.pixel(x, y).r > 0 } })
}
check("pixelate changes the region into blocks") {
    var b = buttonImage()
    Redaction.pixelate(&b, IntRect(x: 40, y: 30, width: 40, height: 20), block: 10)
    try expect(b.pixel(50, 38) == b.pixel(51, 39), "block not uniform")
    try expect(b.pixel(5, 5) == RGB8(255, 255, 255), "outside changed")
}

// MARK: Stitching

/// A synthetic "web page": rows with distinct patterns, sticky header (20 rows) and footer (10 rows).
func page(height: Int) -> PixelBuffer {
    var b = PixelBuffer(width: 64, height: height)
    for y in 0..<height {
        for x in 0..<64 {
            let v = UInt8((x * 7 + y * 13 + (y / 9) * 31 + (x / 5) * (y % 17)) % 251)
            b.setPixel(x, y, RGB8(v, UInt8((Int(v) * 3) % 256), UInt8(y % 256)))
        }
    }
    return b
}
func viewport(_ p: PixelBuffer, scroll: Int, h: Int) -> PixelBuffer {
    var v = p.rows(scroll, scroll + h)
    v.fillRect(IntRect(x: 0, y: 0, width: 64, height: 20), with: RGB8(40, 40, 200))   // header
    for x in 0..<64 where x % 9 == 0 { v.setPixel(x, 5, RGB8(255, 255, 255)) }
    v.fillRect(IntRect(x: 0, y: h - 10, width: 64, height: 10), with: RGB8(10, 120, 10)) // footer
    return v
}

check("offset finder recovers scroll distance and sticky zones") {
    let p = page(height: 600)
    let a = viewport(p, scroll: 0, h: 200), b = viewport(p, scroll: 87, h: 200)
    let off = Stitcher.findOffset(prev: GrayFrame(a), next: GrayFrame(b), expected: 90)
    try expect(off?.dy == 87, "\(String(describing: off))")
    try expect(off?.staticTop == 20 && off?.staticBottom == 10, "\(String(describing: off))")
}
check("offset finder reports 0 at end of page") {
    let p = page(height: 300)
    let a = viewport(p, scroll: 100, h: 200)
    try expect(Stitcher.findOffset(prev: GrayFrame(a), next: GrayFrame(a))?.dy == 0)
}
check("accumulator rebuilds the page with header once and footer once") {
    let p = page(height: 500), h = 200
    var acc = StitchAccumulator()
    var prev = viewport(p, scroll: 0, h: h)
    acc.start(with: prev)
    for s in [70, 140, 210, 280, 300] {
        let f = viewport(p, scroll: s, h: h)
        guard let off = Stitcher.findOffset(prev: GrayFrame(prev), next: GrayFrame(f), expected: 70), off.dy > 0 else { continue }
        acc.append(f, offset: off)
        prev = f
    }
    let out = acc.assemble()!
    // Header 20 + page body rows 20..<(300+190) + footer 10
    try expect(out.height == 20 + (490 - 20) + 10, "height \(out.height)")
    try expect(out.pixel(30, 250) == p.pixel(30, 250), "content mismatch")
}
check("upward stitching prepends") {
    let p = page(height: 500), h = 200
    var acc = StitchAccumulator(direction: .up)
    var prev = viewport(p, scroll: 300, h: h)
    acc.start(with: prev)
    for s in [230, 160] {
        let f = viewport(p, scroll: s, h: h)
        let off = Stitcher.findOffset(prev: GrayFrame(f), next: GrayFrame(prev), expected: 70)!
        acc.append(f, offset: off)
        prev = f
    }
    let out = acc.assemble()!
    try expect(out.height == 200 + 140, "height \(out.height)")
    try expect(out.pixel(30, 100) == p.pixel(30, 160 + 100), "content mismatch")
}

// MARK: OCR layout

check("OCR layout keeps lines, indentation and paragraphs") {
    let f = [
        TextFragment(text: "func", box: CGRect(x: 0, y: 0, width: 40, height: 20)),
        TextFragment(text: "a()", box: CGRect(x: 50, y: 1, width: 30, height: 20)),
        TextFragment(text: "return", box: CGRect(x: 40, y: 25, width: 60, height: 20)),
        TextFragment(text: "end", box: CGRect(x: 0, y: 100, width: 30, height: 20)),
    ]
    let s = TextLayout.compose(f)
    try expect(s == "func a()\n    return\n\nend", s.debugDescription)
}
check("remove line breaks joins paragraphs and hyphenation") {
    let s = TextLayout.removeLineBreaks("Ein Bei-\nspiel mit\nUmbruch\n\nNeuer Absatz")
    try expect(s == "Ein Beispiel mit Umbruch\n\nNeuer Absatz", s.debugDescription)
}

// MARK: Naming, URL, S3

check("timecode is fixed-length alphabetic and sortable") {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let d0 = Date(timeIntervalSince1970: 0)
    try expect(FileNaming.timecode(d0, calendar: cal) == "aaa")
    let d1 = Date(timeIntervalSince1970: 3718), d2 = Date(timeIntervalSince1970: 86_399)
    let a = FileNaming.timecode(d1, calendar: cal), b = FileNaming.timecode(d2, calendar: cal)
    try expect(a.count == 3 && b == "zzz" && a < b, "\(a) \(b)")
}
check("filename template") {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    var ctx = FileNaming.Context()
    ctx.date = Date(timeIntervalSince1970: 1_658_102_400) // 2022-07-18 00:00 UTC
    ctx.width = 10; ctx.height = 20; ctx.app = "Safari/Web"
    let n = FileNaming.name(template: "{app}-{date}-{timecode}-{width}x{height}", context: ctx, calendar: cal)
    try expect(n == "Safari-Web-20220718-aaa-10x20", n)
}
check("file names step aside for existing files") {
    let taken: Set = ["a.png", "a 2.png"]
    try expect(FileNaming.available("a", extension: "png") { taken.contains($0) } == "a 3.png")
    try expect(FileNaming.available("a", extension: "jpg") { taken.contains($0) } == "a.jpg")
}
check("sxcu: headers that differ only in case do not crash") {
    let r = try CustomUploader(name: "x", requestURL: "https://example.com").parse(response: Data("https://a.b".utf8), status: 200,
                                                                                  headers: ["X-A": "1", "x-a": "2"], responseURL: nil, fileName: "f")
    try expect(r.url == "https://a.b")
}
check("URL commands parse") {
    try expect(URLCommand.parse(URL(string: "exposure://grab/fullscreen?then=save,pin")!) == .grab(.fullscreen, delay: nil, then: [.save, .pin]))
    try expect(URLCommand.parse(URL(string: "exposure://grab/delayed=10")!) == .grab(.delayed, delay: 10, then: []))
    try expect(URLCommand.parse(URL(string: "exposure://grab/delayed")!) == .grab(.delayed, delay: 3, then: []))
    try expect(URLCommand.parse(URL(string: "exposure://grab/scrolling/reverse")!) == .grab(.scrollingReverse, delay: nil, then: []))
    try expect(URLCommand.parse(URL(string: "exposure://load/clipboard")!) == .loadClipboard)
    try expect(URLCommand.parse(URL(string: "other://grab/area")!) == nil)
}
check("SigV4 matches the AWS get-vanilla test vector") {
    var req = URLRequest(url: URL(string: "https://example.amazonaws.com/")!)
    req.httpMethod = "GET"
    SigV4.sign(&req, body: Data(), accessKey: "AKIDEXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
               region: "us-east-1", service: "service", date: Date(timeIntervalSince1970: 1_440_938_160), includeContentHash: false)
    let auth = req.value(forHTTPHeaderField: "Authorization") ?? ""
    try expect(auth.hasSuffix("Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"), auth)
}
check("S3 dotted bucket forces path style") {
    var c = S3Config()
    c.bucket = "shots.example.com"; c.endpoint = "https://s3.eu-central-1.amazonaws.com"
    try expect(c.objectURL(key: "a b.png")?.absoluteString == "https://s3.eu-central-1.amazonaws.com/shots.example.com/a%20b.png")
}


// MARK: Custom uploaders

check("sxcu import and template functions") {
    let json = """
    {"Version":"17.0.0","Name":"Example","DestinationType":"ImageUploader, FileUploader","RequestMethod":"POST",
     "RequestURL":"https://example.com/upload.php","Parameters":{"key":"abc"},"Headers":{"Authorization":"Basic {base64:user:pw}"},
     "Body":"MultipartFormData","Arguments":{"name":"{filename}"},"FileFormName":"file",
     "URL":"{json:files[0].url}","DeletionURL":"https://example.com/d/{json:files[0].id}","ErrorMessage":"{json:error}"}
    """
    let u = try CustomUploader.load(sxcu: Data(json.utf8))
    try expect(u.displayName == "Example" && u.body == .multipartFormData)
    let req = try u.makeRequest(file: Data([1, 2, 3]), fileName: "shot.png", mimeType: "image/png")
    try expect(req.url?.absoluteString == "https://example.com/upload.php?key=abc", req.url?.absoluteString ?? "")
    try expect(req.value(forHTTPHeaderField: "Authorization") == "Basic dXNlcjpwdw==")
    let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
    try expect(body.contains("name=\"name\"\r\n\r\nshot.png") && body.contains("filename=\"shot.png\""), body)
    let r = try u.parse(response: Data(#"{"files":[{"url":"https://x.io/a.png","id":"q1"}]}"#.utf8), status: 200, headers: [:], responseURL: nil, fileName: "shot.png")
    try expect(r == CustomUploader.Result(url: "https://x.io/a.png", thumbnailURL: nil, deletionURL: "https://example.com/d/q1"), "\(r)")
    do {
        _ = try u.parse(response: Data(#"{"error":"Too big"}"#.utf8), status: 413, headers: [:], responseURL: nil, fileName: "a")
        throw Failure(description: "no error")
    } catch let e as CustomUploader.UploadError { try expect(e == .server("Too big")) }
}
check("template: escapes, regex groups, headers, plain response") {
    var ctx = TemplateContext()
    ctx.response = #"<a href="https://h.io/x">x</a>"#
    ctx.responseHeaders = ["location": "https://loc.io/1"]
    try expect(UploaderTemplate.expand(#"{regex:href="(.+)"|1}"#, context: ctx) == "https://h.io/x")
    try expect(UploaderTemplate.expand(#"{regex:href="(?<url>[^"]+)"|url}"#, context: ctx) == "https://h.io/x")
    try expect(UploaderTemplate.expand("{header:Location}", context: ctx) == "https://loc.io/1")
    try expect(UploaderTemplate.expand(#"a\{b\}c"#, context: ctx) == "a{b}c")
    try expect(UploaderTemplate.jsonValue(#"{"data":{"link":"L","n":3}}"#, path: "data.n") == "3")
    try expect(UploaderTemplate.xmlValue("<files><file><url>U</url></file></files>", xpath: "/files/file[1]/url") == "U")
    let u = CustomUploader.presets[0]
    let r = try u.parse(response: Data("https://files.catbox.moe/abc.png\n".utf8), status: 200, headers: [:], responseURL: nil, fileName: "a")
    try expect(r.url == "https://files.catbox.moe/abc.png")
}

// MARK: Selection

check("selection: grips, moving and resizing stay in bounds") {
    let b = CGRect(x: 0, y: 0, width: 100, height: 80), r = CGRect(x: 20, y: 20, width: 40, height: 30)
    typealias G = SelectionGeometry
    try expect(G.grip(at: CGPoint(x: 40, y: 35), of: r, slop: 5) == .inside)
    try expect(G.grip(at: CGPoint(x: 18, y: 18), of: r, slop: 5) == .edge(dx: -1, dy: -1))
    try expect(G.grip(at: CGPoint(x: 61, y: 35), of: r, slop: 5) == .edge(dx: 1, dy: 0))
    try expect(G.grip(at: CGPoint(x: 90, y: 35), of: r, slop: 5) == nil)
    try expect(G.move(r, dx: 500, dy: -500, in: b) == CGRect(x: 60, y: 0, width: 40, height: 30))
    try expect(G.resize(r, dx: 1, dy: 0, to: CGPoint(x: 10, y: 0), ratio: nil, in: b) == CGRect(x: 10, y: 20, width: 10, height: 30), "no flip")
}
check("selection: a locked ratio holds in every direction, also at the edge") {
    let b = CGRect(x: 0, y: 0, width: 100, height: 80), a = CGPoint(x: 50, y: 40)
    for p in [CGPoint(x: 90, y: 50), CGPoint(x: 0, y: 0), CGPoint(x: 300, y: 45), CGPoint(x: 55, y: 200), CGPoint(x: 20, y: 70)] {
        let r = SelectionGeometry.rect(from: a, to: p, ratio: 16 / 9, in: b), k = r.width / r.height
        try expect(near(k, 16.0 / 9, 0.001) || near(k, 9.0 / 16, 0.001), "\(p): \(r)")
        try expect(b.insetBy(dx: -0.001, dy: -0.001).contains(r), "\(p): \(r) leaves the screen")
    }
}

// MARK: Results that must survive speed work

/// Text-like rows with some noise, so every algorithm has real edges to deal with.
func textured(width: Int, height: Int, from top: Int = 0) -> PixelBuffer {
    var b = PixelBuffer(width: width, height: height, fill: RGB8(240, 242, 245))
    for y in 0..<height {
        let row = y + top
        var rng = SeededRandom(seed: UInt64(row))
        for x in 0..<width where (row / 7 + x / 11) % 3 == 0 {
            let v = rng.next()
            b.setPixel(x, y, RGB8(UInt8(v & 0x7F), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0x3F)))
        }
    }
    return b
}

/// FNV-1a over the pixels.
func digest(_ b: PixelBuffer) -> UInt64 {
    b.data.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
}

check("golden: pixel results are unchanged") {
    let b = textured(width: 317, height: 211)
    var out: [String] = []
    out.append("\(ImageAnalysis.averageColor(b, IntRect(x: 3, y: 5, width: 200, height: 150))!)")
    for (x, y) in [(0, 0), (12, 30), (100, 100), (316, 210)] { out.append("\(ImageAnalysis.objectBounds(b, x: x, y: y, tolerance: 40)!)") }
    var p = b
    Redaction.pixelate(&p, IntRect(x: 20, y: 20, width: 131, height: 77), block: 9)
    out.append(String(digest(p), radix: 16))
    var e = b
    Redaction.erase(&e, IntRect(x: 50, y: 60, width: 41, height: 23))
    out.append(String(digest(e), radix: 16))
    out.append(String(digest(PixelBuffer.vstack([b.rows(0, 40), b.rows(100, 170)])!), radix: 16))
    out.append(String(digest(b.cropped(IntRect(x: 9, y: 4, width: 100, height: 90))), radix: 16))
    for dy in [1, 37, 90] {
        var next = textured(width: 317, height: 211, from: dy)
        for x in stride(from: 0, to: 317, by: 3) { next.setPixel(x, (x * 7) % 211, RGB8(90, 90, 90)) }
        let o = Stitcher.findOffset(prev: GrayFrame(b), next: GrayFrame(next), expected: dy == 37 ? 30 : nil)!
        out.append("\(o.dy) \(o.staticTop) \(o.staticBottom) \(o.score.bitPattern) \(o.ambiguous)")
    }
    let got = out.joined(separator: "; ")
    try expect(got == golden, got)
}

check("object pick matches a plain flood fill") {
    /// The obvious pixel-by-pixel version, as the reference.
    func reference(_ b: PixelBuffer, _ x: Int, _ y: Int, _ tol: Int) -> IntRect {
        let seed = b.pixel(x, y)
        var seen = Set([y * b.width + x]), stack = [(x, y)]
        var (x0, x1, y0, y1) = (x, x, y, y)
        while let (px, py) = stack.popLast() {
            x0 = min(x0, px); x1 = max(x1, px); y0 = min(y0, py); y1 = max(y1, py)
            for (nx, ny) in [(px + 1, py), (px - 1, py), (px, py + 1), (px, py - 1)]
            where b.contains(nx, ny) && b.pixel(nx, ny).matches(seed, tolerance: tol) && seen.insert(ny * b.width + nx).inserted { stack.append((nx, ny)) }
        }
        return IntRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
    var rng = SeededRandom(seed: 9)
    for round in 0..<60 {
        var b = PixelBuffer(width: 23, height: 17)
        for y in 0..<17 { for x in 0..<23 where rng.next() % 100 < 38 { b.setPixel(x, y, RGB8(0, 0, 0)) } }
        let x = Int(rng.next() % 23), y = Int(rng.next() % 17)
        let got = ImageAnalysis.objectBounds(b, x: x, y: y)!, want = reference(b, x, y, 6)
        try expect(got == want, "round \(round): \(got) instead of \(want)")
    }
}
check("erase on a textured area finishes") {
    // Used to take exponential time: a selection this size never came back.
    var b = textured(width: 400, height: 300)
    let r = IntRect(x: 60, y: 50, width: 240, height: 180)
    let start = Date()
    Redaction.erase(&b, r)
    try expect(Date().timeIntervalSince(start) < 20, "too slow")
    try expect(b.pixel(5, 5) == textured(width: 400, height: 300).pixel(5, 5), "changed pixels outside the selection")
    try expect(b.pixel(180, 140) != textured(width: 400, height: 300).pixel(180, 140), "content survived")
}

// MARK: Model

check("annotation rotation keeps geometry consistent") {
    var a = Annotation(kind: .rect(CGRect(x: 10, y: 20, width: 30, height: 40)), color: .palette[0], strokeWidth: 4)
    // Rotate 90° clockwise in a 100×200 image: (x, y) -> (H - y, x)
    a.apply(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 200, ty: 0))
    guard case let .rect(r) = a.kind else { throw Failure(description: "kind") }
    try expect(r == CGRect(x: 140, y: 10, width: 40, height: 30), "\(r)")
}
check("document codable round trip") {
    var d = ShotDocument(pixelsPerPoint: 2, colorSpaceName: "sRGB", imageSize: CGSize(width: 100, height: 50))
    d.annotations = [Annotation(kind: .counter(center: CGPoint(x: 5, y: 5), value: 3, pointer: nil), color: .palette[1], strokeWidth: 3)]
    d.backdrop = Backdrop.presets[0]
    let back = try JSONDecoder().decode(ShotDocument.self, from: JSONEncoder().encode(d))
    try expect(back.annotations == d.annotations && back.backdrop == d.backdrop)
}
check("content rect grows with annotations, capped") {
    var d = ShotDocument(pixelsPerPoint: 1, colorSpaceName: "sRGB", imageSize: CGSize(width: 100, height: 100))
    d.annotations = [Annotation(kind: .line(start: .zero, end: CGPoint(x: 200, y: 50)), color: .palette[0], strokeWidth: 2)]
    try expect(d.contentRect.maxX > 200)
    d.annotations = [Annotation(kind: .line(start: .zero, end: CGPoint(x: 99_999, y: 50)), color: .palette[0], strokeWidth: 2)]
    try expect(d.contentRect.maxX <= 100 + 6000)
}
check("RDP simplification keeps corners") {
    let pts = (0...10).map { CGPoint(x: Double($0), y: 0) } + (1...10).map { CGPoint(x: 10, y: Double($0)) }
    try expect(Geometry.simplify(pts, epsilon: 0.5) == [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)])
}

MainActor.assumeIsolated { KitChecks.run() }

print(failures == 0 ? "\nAll \(ran) checks passed." : "\n\(failures) of \(ran) checks FAILED.")
exit(failures == 0 ? 0 : 1)
