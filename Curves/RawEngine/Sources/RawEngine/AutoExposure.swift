import CoreImage
import CoreGraphics
import Foundation

/// Estimates how far a photo's as-shot exposure is from a "standard" exposure, in EV stops — the
/// value behind the editor's read-only "Auto EXP" stage (see `RawBaseParameters.autoExposureEnabled`).
///
/// Measured on the as-shot decode (no user edits), in Core Image's linear working space, after the
/// RAW decoder's own baseline tone curve — the same space `RawImageRenderer` applies the correction
/// in, so the measurement and the multiply agree. The target is a center-weighted log-average
/// luminance of 0.18 (middle grey), with two guards so it behaves like a photographer, not a meter:
///
/// - **Highlight protection.** Brightening stops before the 98th-percentile luminance would pass
///   ~0.8 — a backlit or high-key shot isn't dragged up until its sky clips.
/// - **Damping.** Only part of the metered difference is applied, so a deliberately dark or bright
///   scene keeps its mood instead of being flattened to grey.
public enum AutoExposure {
    static let targetMidGrey: Double = 0.18
    static let highlightCeiling: Double = 0.8
    static let damping: Double = 0.75
    static let maxCorrection: Double = 2.5
    /// The long edge, in pixels, of the image measured — small enough to be cheap, large enough
    /// that the percentile isn't swung by a handful of pixels.
    static let sampleLongEdge: CGFloat = 256

    /// The correction in EV for `image` (an as-shot decode in linear working space). 0 for an
    /// empty or unreadable image.
    public static func estimate(from image: CIImage, context: CIContext) -> Double {
        let extent = image.extent
        let longest = max(extent.width, extent.height)
        guard longest.isFinite, longest > 0 else { return 0 }
        let scale = min(1, sampleLongEdge / longest)
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let width = max(1, Int(scaled.extent.width.rounded(.down)))
        let height = max(1, Int(scaled.extent.height.rounded(.down)))
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return 0 }

        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(
                scaled, toBitmap: buffer.baseAddress!, rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: linear
            )
        }
        return estimate(rgba: pixels, width: width, height: height)
    }

    /// The metering itself, on linear RGBA floats — split out from the Core Image read so it's
    /// testable on synthetic data.
    static func estimate(rgba: [Float], width: Int, height: Int) -> Double {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else { return 0 }
        let epsilon = 1e-4
        var weightedLogSum = 0.0
        var weightSum = 0.0
        var luminances: [Double] = []
        luminances.reserveCapacity(width * height)
        let cx = Double(width - 1) / 2, cy = Double(height - 1) / 2
        let radius = Double(max(width, height)) / 2
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Double(rgba[i]), g = Double(rgba[i + 1]), b = Double(rgba[i + 2])
                guard r.isFinite, g.isFinite, b.isFinite else { continue }
                let luminance = max(0, 0.2126 * r + 0.7152 * g + 0.0722 * b)
                luminances.append(luminance)
                // Center-weighted: the middle of the frame counts about twice as much as the corners.
                let dx = (Double(x) - cx) / radius, dy = (Double(y) - cy) / radius
                let weight = 1 + exp(-(dx * dx + dy * dy) * 2)
                weightedLogSum += weight * log(luminance + epsilon)
                weightSum += weight
            }
        }
        guard weightSum > 0, !luminances.isEmpty else { return 0 }
        let logAverage = exp(weightedLogSum / weightSum)

        var ev = log2(targetMidGrey / max(logAverage, epsilon)) * damping
        if ev > 0 {
            luminances.sort()
            let highlight = luminances[min(luminances.count - 1, Int(Double(luminances.count) * 0.98))]
            if highlight > epsilon {
                ev = min(ev, max(0, log2(highlightCeiling / highlight)))
            }
        }
        ev = min(max(ev, -maxCorrection), maxCorrection)
        // Round to hundredths so the readout is stable, and treat a negligible nudge as none.
        ev = (ev * 100).rounded() / 100
        return abs(ev) < 0.05 ? 0 : ev
    }
}
