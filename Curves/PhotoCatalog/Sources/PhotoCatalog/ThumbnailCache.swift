import Foundation
import CoreGraphics

public final class ThumbnailCache: @unchecked Sendable {
    public static let shared = ThumbnailCache()

    private final class CGImageBox {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSString, CGImageBox>()

    /// Bounded by decoded bytes, not just count. A 640px grid thumbnail is ~1MB decoded and a
    /// culling/edited preview at 2048px ~12MB, so a count limit alone let a 1700-photo library keep
    /// roughly 2GB of bitmaps resident once you'd scrolled through it — memory pressure that made
    /// the whole app slower the bigger the library got. ~512MB still holds several screens of grid
    /// thumbnails plus the culling view's prefetched previews; anything evicted just re-decodes
    /// (off the main thread) the next time its cell scrolls into view.
    private static let byteLimit = 512 * 1024 * 1024

    private init() {
        cache.countLimit = 2000
        cache.totalCostLimit = Self.byteLimit
    }

    public func image(for key: String) -> CGImage? {
        cache.object(forKey: key as NSString)?.image
    }

    public func setImage(_ image: CGImage, for key: String) {
        cache.setObject(CGImageBox(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
    }
}
