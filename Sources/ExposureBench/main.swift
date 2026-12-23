import CoreGraphics
import ExposureCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Timings for the pixel code at 5K: `swift run -c release ExposureBench [name filter]`.
// Debug builds are many times slower and say nothing about the app people run.

let filter = CommandLine.arguments.dropFirst().first
let width = 5120, height = 2880

/// Screen-like content: flat panels, rows of text-like marks and a noisy photo area.
func screen(width: Int, height: Int, scrolledBy dy: Int = 0) -> PixelBuffer {
    var b = PixelBuffer(width: width, height: height, fill: RGB8(246, 246, 248))
    for y in 0..<height {
        let row = y + dy
        guard row % 40 < 22 else { continue }
        var rng = SeededRandom(seed: UInt64(row / 40))
        var x = 60
        while x < width - 80 {
            let w = 8 + Int(rng.next() % 60)
            let ink = UInt8(20 + (rng.next() % 90))
            if (row % 40 + x) % 5 != 0 { for i in x..<min(x + w, width) { b.setPixel(i, y, RGB8(ink, ink, ink)) } }
            x += w + 12
        }
    }
    return b
}

func measure(_ name: String, runs: Int = 7, _ body: () -> Void) {
    if let f = filter, !name.localizedCaseInsensitiveContains(f) { return }
    var times: [Double] = []
    for _ in 0..<runs {
        let t = DispatchTime.now().uptimeNanoseconds
        body()
        times.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
    }
    times.sort()
    let label = name.padding(toLength: 34, withPad: " ", startingAt: 0)
    print("\(label) median \(String(format: "%9.2f", times[runs / 2])) ms   best \(String(format: "%9.2f", times[0])) ms")
}

// Results land here so the optimiser cannot drop the work.
var sink = 0

let frame = screen(width: width, height: height)
let flat = PixelBuffer(width: width, height: height, fill: RGB8(30, 90, 160))
let image = frame.makeImage()!
let full = IntRect(x: 0, y: 0, width: width, height: height)

measure("decode image to pixels") { sink += PixelBuffer(cgImage: image)!.data.count }
measure("object pick, whole screen", runs: 3) { sink += ImageAnalysis.objectBounds(flat, x: 10, y: 10)!.width }
measure("auto-adjust, whole screen") { sink += ImageAnalysis.autoAdjust(frame, full).width }
measure("average colour, whole screen") { sink += Int(ImageAnalysis.averageColor(frame, full)!.r) }
measure("contrast pair, whole screen") { sink += Int(ImageAnalysis.contrastPair(frame, full)!.text.r) }
do {
    var work = frame
    measure("pixelate 1600 x 900") { Redaction.pixelate(&work, IntRect(x: 400, y: 400, width: 1600, height: 900), block: 12); sink += Int(work.data[0]) }
    measure("erase 400 x 200") { Redaction.erase(&work, IntRect(x: 2400, y: 1500, width: 400, height: 200)); sink += Int(work.data[0]) }
}
do {
    let a = screen(width: 2400, height: 1600), b = screen(width: 2400, height: 1600, scrolledBy: 640)
    measure("stitch: prepare frame") { sink += GrayFrame(a).height }
    let ga = GrayFrame(a), gb = GrayFrame(b)
    measure("stitch: find offset") { sink += Stitcher.findOffset(prev: ga, next: gb, expected: 640)?.dy ?? 0 }
    let strips = (0..<20).map { a.rows($0 * 50, $0 * 50 + 640) }
    measure("stitch: join 20 strips") { sink += PixelBuffer.vstack(strips)!.height }
}
measure("encode PNG, whole screen", runs: 3) {
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    sink += out.length
}
print("done (\(sink == 0 ? "empty" : "ok"))")
