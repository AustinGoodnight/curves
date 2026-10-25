import Foundation
import SwiftData

@MainActor
public final class LibraryImporter {
    public init() {}

    /// `rawOnly` keeps only `RawFileType.extensions` (skipping JPEG/HEIC/TIFF/PNG etc.) — for
    /// cards shot RAW+JPEG where the JPEGs would otherwise double every frame in the session.
    public func scanFolder(at url: URL, recursive: Bool = true, rawOnly: Bool = false) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        let options: FileManager.DirectoryEnumerationOptions = recursive
            ? [.skipsHiddenFiles]
            : [.skipsHiddenFiles, .skipsSubdirectoryDescendants]

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: options
        ) else { return [] }

        for case let fileURL as URL in enumerator where Self.accepts(fileURL, rawOnly: rawOnly) {
            results.append(fileURL)
        }
        return results
    }

    /// The per-file filter `scanFolder` applies — public so individually dropped files go through
    /// the same rule as a scanned folder.
    public static func accepts(_ url: URL, rawOnly: Bool) -> Bool {
        rawOnly ? RawFileType.isRaw(url) : RawFileType.isSupportedImage(url)
    }

    /// Skips files already present *in this session* (matched by absolute path) and returns the
    /// newly registered assets (callers that only need the count can read `.count`). Dedup is
    /// session-scoped, not global: the same absolute path imported into a different session is
    /// treated as a new, separate `PhotoAsset`.
    @discardableResult
    public func importFiles(_ urls: [URL], into context: ModelContext, session: Session) throws -> [PhotoAsset] {
        let existingPaths = Set((session.photos ?? []).map(\.filePath))

        var imported: [PhotoAsset] = []
        for url in urls {
            let path = url.path
            guard !existingPaths.contains(path) else { continue }

            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let fileSize = (attrs?[.size] as? Int64) ?? 0
            let captureDate = ThumbnailProvider.captureDate(for: url)
            let dimensions = ThumbnailProvider.pixelDimensions(for: url)
            let metadata = ThumbnailProvider.captureMetadata(for: url)
            let bookmark = try? url.bookmarkData(options: [.minimalBookmark])

            let asset = PhotoAsset(
                filePath: path,
                bookmarkData: bookmark,
                fileName: url.lastPathComponent,
                fileExtension: url.pathExtension.lowercased(),
                session: session,
                captureDate: captureDate,
                fileSize: fileSize,
                pixelWidth: dimensions.width,
                pixelHeight: dimensions.height,
                cameraModel: metadata.cameraModel,
                lensModel: metadata.lensModel,
                iso: metadata.iso,
                shutterSpeed: metadata.shutterSpeed,
                aperture: metadata.aperture,
                focalLength: metadata.focalLength
            )
            context.insert(asset)
            imported.append(asset)
        }

        if !imported.isEmpty {
            try context.save()
        }
        return imported
    }
}
