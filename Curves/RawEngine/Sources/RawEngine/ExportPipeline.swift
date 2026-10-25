import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

public enum ExportFormat {
    case jpeg(quality: Double)
    case tiff
    case png

    var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        case .png: return .png
        }
    }
}

public enum ExportError: Error {
    case renderFailed
    case destinationCreationFailed
    case finalizeFailed
}

public enum ExportPipeline {
    /// `maxLongEdge` downscales the rendered image's longer side to fit, for presets like
    /// "Instagram" that shouldn't ship a full-resolution RAW render — `nil` (every built-in preset
    /// except that one) exports at native resolution. Forwarded straight to
    /// `RawImageRenderer.renderFullResolution`, which does the actual scaling on the `CIImage`
    /// before rasterizing, same as `renderPreview`'s downscale.
    public static func export(
        renderer: RawImageRenderer,
        baseParams: RawBaseParameters,
        stageStack: [StageParameters],
        format: ExportFormat,
        maxLongEdge: CGFloat? = nil,
        to url: URL
    ) throws {
        guard let cgImage = renderer.renderFullResolution(baseParams: baseParams, stageStack: stageStack, maxLongEdge: maxLongEdge) else {
            throw ExportError.renderFailed
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil) else {
            throw ExportError.destinationCreationFailed
        }
        var options: [CFString: Any] = [:]
        if case .jpeg(let quality) = format {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.finalizeFailed
        }
    }
}

/// Post-render finishing applied to an exported image — an aspect-ratio crop or pad, then a
/// solid border — plus the final resize. Works on the rendered `CGImage`, so the same code drives
/// the export and the Process panel's preview (run on a thumbnail there).
public struct ExportFinishing: Sendable, Equatable {
    public enum AspectMode: Sendable, Equatable {
        /// Cut the photo down to the aspect ratio (centered).
        case crop
        /// Keep the whole photo; grow the canvas to the aspect ratio with the border color.
        case pad
    }

    /// Width ÷ height, or `nil` to keep each photo's own shape.
    public var aspect: CGFloat?
    /// Flip `aspect` for photos whose orientation doesn't match it (so 4:5 becomes 5:4 for a
    /// landscape shot) instead of forcing every photo into the same orientation.
    public var matchOrientation: Bool
    public var aspectMode: AspectMode
    /// Border width as a fraction of the (cropped) photo's longer edge; 0 = none.
    public var borderFraction: CGFloat
    public var borderIsWhite: Bool

    public init(aspect: CGFloat?, matchOrientation: Bool, aspectMode: AspectMode, borderFraction: CGFloat, borderIsWhite: Bool) {
        self.aspect = aspect
        self.matchOrientation = matchOrientation
        self.aspectMode = aspectMode
        self.borderFraction = borderFraction
        self.borderIsWhite = borderIsWhite
    }

    public static let none = ExportFinishing(aspect: nil, matchOrientation: true, aspectMode: .crop, borderFraction: 0, borderIsWhite: true)

    public var isIdentity: Bool {
        aspect == nil && borderFraction <= 0
    }

    public func apply(to image: CGImage) -> CGImage? {
        guard !isIdentity else { return image }
        var source = image
        var width = CGFloat(image.width)
        var height = CGFloat(image.height)

        var target = aspect
        if var a = target, matchOrientation, a != 1, (width > height) != (a > 1) {
            a = 1 / a
            target = a
        }

        if let a = target, aspectMode == .crop {
            var cropW = width
            var cropH = height
            if width / height > a { cropW = (height * a).rounded() } else { cropH = (width / a).rounded() }
            let rect = CGRect(x: ((width - cropW) / 2).rounded(), y: ((height - cropH) / 2).rounded(), width: cropW, height: cropH)
            guard let cropped = image.cropping(to: rect) else { return nil }
            source = cropped
            width = cropW
            height = cropH
        }

        let border = (borderFraction * max(width, height)).rounded()
        var canvasW = width + border * 2
        var canvasH = height + border * 2
        if let a = target, aspectMode == .pad {
            if canvasW / canvasH > a { canvasH = (canvasW / a).rounded() } else { canvasW = (canvasH * a).rounded() }
        }
        if canvasW == width, canvasH == height { return source }

        guard let context = Self.makeContext(width: Int(canvasW), height: Int(canvasH), like: source) else { return nil }
        let fill: CGFloat = borderIsWhite ? 1 : 0
        context.setFillColor(CGColor(red: fill, green: fill, blue: fill, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        context.draw(source, in: CGRect(x: ((canvasW - width) / 2).rounded(), y: ((canvasH - height) / 2).rounded(), width: width, height: height))
        return context.makeImage()
    }

    /// Scales `image` so its longer side is at most `maxLongEdge` (never up).
    public static func downscale(_ image: CGImage, maxLongEdge: CGFloat) -> CGImage? {
        let longest = CGFloat(max(image.width, image.height))
        guard longest > maxLongEdge, longest > 0 else { return image }
        let scale = maxLongEdge / longest
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = makeContext(width: width, height: height, like: image) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Keeps 16-bit renders 16-bit (Lossless TIFF), in the source's own RGB color space.
    private static func makeContext(width: Int, height: Int, like image: CGImage) -> CGContext? {
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if image.bitsPerComponent == 16,
           let context = CGContext(
               data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: space,
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
           ) {
            return context
        }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}

extension ExportPipeline {
    /// Writes an already-rendered image — the Process panel renders each photo once and writes it
    /// to several outputs, each with its own finishing/size/format.
    public static func write(_ cgImage: CGImage, format: ExportFormat, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil) else {
            throw ExportError.destinationCreationFailed
        }
        var options: [CFString: Any] = [:]
        if case .jpeg(let quality) = format {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.finalizeFailed
        }
    }
}
