import AppKit

/// Loads history thumbnails off the main thread. The cache is bounded and gives memory back under pressure.
@MainActor
final class ThumbnailLoader: ObservableObject {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        return c
    }()
    private static let queue = DispatchQueue(label: "Exposure.thumbnails", qos: .userInitiated, attributes: .concurrent)

    @Published private(set) var image: NSImage?
    private var wanted = ""

    func load(_ url: URL, version: Int) {
        let key = "\(url.path)#\(version)"
        guard key != wanted else { return }
        wanted = key
        if let hit = Self.cache.object(forKey: key as NSString) { image = hit; return }
        Self.queue.async { [weak self] in
            // Decoding here, not on first draw, is what keeps scrolling smooth.
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            let cg = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
            DispatchQueue.main.async {
                guard let cg else { return }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                Self.cache.setObject(img, forKey: key as NSString)
                if self?.wanted == key { self?.image = img }
            }
        }
    }
}
