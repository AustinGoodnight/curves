import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Wraps a single `CIRAWFilter` instance for one image. Core Image caches the expensive
/// decode/demosaic step in its compute graph and only recomputes what's downstream of a
/// changed input — so the fast incremental re-renders this exists for only happen when the
/// *same* filter instance is reused across parameter changes. Create a new renderer per image,
/// not per render.
public final class RawImageRenderer {
    private var filter: CIRAWFilter?
    /// Decoded source for a non-RAW asset (JPEG/PNG/HEIC/TIFF) — set instead of `filter` whenever
    /// `CIRAWFilter` can't open the file. There's no as-shot exposure/white-balance/sharpness
    /// metadata to read back for these formats, so `apply(_:)` (which only ever touches `filter`)
    /// is a no-op on this path and those base params stay at their neutral defaults below.
    private var standardImage: CIImage?
    private var loadedURL: URL?
    private let context: CIContext

    public private(set) var nativeSize: CGSize = .zero
    public private(set) var defaultExposure: Double = 0
    public private(set) var defaultBoostAmount: Double = 1
    public private(set) var defaultNeutralTemperature: Double = 6500
    public private(set) var defaultNeutralTint: Double = 0
    public private(set) var defaultSharpnessAmount: Double = 0
    public private(set) var isSharpnessSupported: Bool = false
    /// As-shot `CIRAWFilter` noise reduction — Denoise ramps each from here (amount 0) to 1.
    private var defaultLuminanceNoiseReductionAmount: Double = 0
    private var defaultColorNoiseReductionAmount: Double = 0
    /// The "Auto EXP" correction for the loaded image, measured lazily by `autoExposureEV()` and
    /// cleared on every `load`.
    private var cachedAutoExposureEV: Double?

    public init() {
        context = CIContext()
    }

    /// For one-shot batch renders (export): pass one context shared across every photo, so Core
    /// Image's compiled kernels and Metal state carry over instead of being rebuilt per photo.
    public init(context: CIContext) {
        self.context = context
    }

    /// A context for a batch of single full-resolution renders. Nothing is re-rendered from the
    /// same graph, so caching intermediates would only hold full-size buffers for nothing.
    public static func makeBatchContext() -> CIContext {
        CIContext(options: [.cacheIntermediates: false])
    }

    /// Loads the image and captures its as-shot defaults. Tries `CIRAWFilter` first (the RAW
    /// decode path); if the file isn't a RAW format `CIRAWFilter` recognizes, falls back to a
    /// plain `CIImage(contentsOf:)` decode so standard formats (JPEG/PNG/HEIC/TIFF) still load.
    /// Returns false if neither decode succeeds. Safe to call from a background thread — the
    /// initial full RAW decode is the ~1.5s operation validated for this pipeline, so callers
    /// should not do this on the main thread.
    @discardableResult
    public func load(url: URL) -> Bool {
        if loadedURL == url, filter != nil || standardImage != nil { return true }
        cachedAutoExposureEV = nil
        isRAW = UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) ?? false
        if let newFilter = CIRAWFilter(imageURL: url) {
            filter = newFilter
            standardImage = nil
            loadedURL = url
            nativeSize = newFilter.nativeSize
            defaultExposure = Double(newFilter.exposure)
            defaultBoostAmount = Double(newFilter.boostAmount)
            defaultNeutralTemperature = Double(newFilter.neutralTemperature)
            defaultNeutralTint = Double(newFilter.neutralTint)
            isSharpnessSupported = newFilter.isSharpnessSupported
            defaultSharpnessAmount = Double(newFilter.sharpnessAmount)
            defaultLuminanceNoiseReductionAmount = Double(newFilter.luminanceNoiseReductionAmount)
            defaultColorNoiseReductionAmount = Double(newFilter.colorNoiseReductionAmount)
            return true
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return false }
        filter = nil
        standardImage = image
        loadedURL = url
        nativeSize = image.extent.size
        defaultExposure = 0
        defaultBoostAmount = 1
        defaultNeutralTemperature = 6500
        defaultNeutralTint = 0
        isSharpnessSupported = false
        defaultSharpnessAmount = 0
        defaultLuminanceNoiseReductionAmount = 0
        defaultColorNoiseReductionAmount = 0
        return true
    }

    private func apply(_ params: RawBaseParameters) {
        guard let filter else { return }
        filter.exposure = Float(params.exposure ?? defaultExposure)
        filter.boostAmount = Float(params.boostAmount ?? defaultBoostAmount)
        filter.neutralTemperature = Float(params.neutralTemperature ?? defaultNeutralTemperature)
        filter.neutralTint = Float(params.neutralTint ?? defaultNeutralTint)
        if isSharpnessSupported {
            filter.sharpnessAmount = Float(params.sharpnessAmount ?? defaultSharpnessAmount)
        }
        // Denoise drives the RAW decoder's own noise reduction rather than a post-decode pass —
        // it sees the sensor noise before demosaicing smears it into texture-like grain, and
        // changing it doesn't invalidate the cached demosaic (~13ms per change at preview size).
        let denoiseAmount = min(max(params.denoise?.amount ?? 0, 0), 1)
        if filter.isLuminanceNoiseReductionSupported {
            let base = defaultLuminanceNoiseReductionAmount
            filter.luminanceNoiseReductionAmount = Float(base + (1 - base) * denoiseAmount)
        }
        if filter.isColorNoiseReductionSupported {
            let base = defaultColorNoiseReductionAmount
            filter.colorNoiseReductionAmount = Float(base + (1 - base) * denoiseAmount)
        }
    }

    /// Denoise for images `apply(_:)` couldn't handle during decode: non-RAW formats, and RAWs
    /// whose `CIRAWFilter` doesn't support luminance noise reduction. `CINoiseReduction` is much
    /// weaker than the RAW decoder's own NR, but it's a real effect rather than none.
    private func postDecodeDenoised(_ image: CIImage, params: RawBaseParameters) -> CIImage {
        guard let amount = params.denoise?.amount, amount > 0,
              filter?.isLuminanceNoiseReductionSupported != true else { return image }
        let noiseReduction = CIFilter.noiseReduction()
        noiseReduction.inputImage = image
        noiseReduction.noiseLevel = Float(0.06 * amount)
        noiseReduction.sharpness = 0.4
        return noiseReduction.outputImage?.cropped(to: image.extent) ?? image
    }

    /// Runs one stage's kernel passes (Exposure → Dehaze → Filmic-or-AgX → ColorBalance → ColorZones →
    /// RGBCurve → LUT3D, each skipped when `nil`) on top of `image`. Called once per active
    /// stage, in stack order, with each call's result feeding the next — a real sequential
    /// composite, not a merged parameter set (see `StageParameters`'s doc comment for why).
    /// Filmic and AgX are alternative tone mappers for the same slot — `else if` is a defensive
    /// backstop so the two can never both run on one stage even if `filmicRGB`/`agx` ever
    /// disagree; the app target's UI is what actually keeps them mutually exclusive.
    private func applyStage(_ params: StageParameters, to image: CIImage) -> CIImage {
        var output = image
        if let exposure = params.exposure, exposure != 0 {
            let adjust = CIFilter.exposureAdjust()
            adjust.inputImage = output
            adjust.ev = Float(exposure)
            output = adjust.outputImage ?? output
        }
        if let dehaze = params.dehaze {
            output = DehazeKernel.apply(to: output, params: dehaze)
        }
        if let filmicRGB = params.filmicRGB {
            output = FilmicRGBKernel.apply(to: output, params: filmicRGB)
        } else if let agx = params.agx {
            output = AgXKernel.apply(to: output, params: agx)
        }
        if let colorBalanceRGB = params.colorBalanceRGB {
            output = ColorBalanceRGBKernel.apply(to: output, params: colorBalanceRGB)
        }
        if let colorZones = params.colorZones {
            output = ColorZonesKernel.apply(to: output, params: colorZones)
        }
        if let rgbCurve = params.rgbCurve {
            output = RGBCurveKernel.apply(to: output, params: rgbCurve)
        }
        if let rgbCurve2 = params.rgbCurve2 {
            output = RGBCurveKernel.apply(to: output, params: rgbCurve2)
        }
        if let lut3D = params.lut3D {
            output = LUT3DFilter.apply(to: output, params: lut3D)
        }
        if let maskData = params.maskData, let masked = applyMask(maskData, blending: output, over: image) {
            output = masked
        }
        return output
    }

    /// Decodes a stage's grayscale mask PNG, rescales it to `image`'s extent, and blends `output`
    /// over `image` through it. `CIBlendWithMask` reads a mask image's *grayscale value* directly
    /// (unlike `CIBlendWithAlphaMask`, which reads alpha instead) — the plain decoded grayscale
    /// mask is exactly what it wants, no alpha conversion needed.
    private func applyMask(_ maskData: Data, blending output: CIImage, over image: CIImage) -> CIImage? {
        guard let maskImage = CIImage(data: maskData) else { return nil }
        let maskExtent = maskImage.extent
        guard maskExtent.width > 0, maskExtent.height > 0 else { return nil }
        let scale = CGAffineTransform(
            scaleX: image.extent.width / maskExtent.width,
            y: image.extent.height / maskExtent.height
        )
        let scaledMask = maskImage.transformed(by: scale)
            .transformed(by: CGAffineTransform(translationX: image.extent.origin.x, y: image.extent.origin.y))

        let blend = CIFilter.blendWithMask()
        blend.inputImage = output
        blend.backgroundImage = image
        blend.maskImage = scaledMask
        return blend.outputImage?.cropped(to: image.extent)
    }

    /// Runs the format-specific decode step shared by `renderPreview`/`renderFullResolution`:
    /// applies `baseParams` to `filter` (a no-op on the `standardImage` path — see its doc
    /// comment) and returns the resulting `CIImage`, downscaling `CIRAWFilter`'s demosaic itself
    /// via `scaleFactor` when `maxPixelSize` is given (see `renderPreview`'s doc comment for why
    /// that only makes sense on the RAW path — a decoded JPEG/PNG is already close to display
    /// size, so it's scaled at the tail end like every other format instead).
    private func decodedImage(baseParams: RawBaseParameters, maxPixelSize: CGFloat?) -> CIImage? {
        guard filter != nil || standardImage != nil else { return nil }
        apply(baseParams)
        if let filter {
            if let maxPixelSize {
                let longestNative = max(nativeSize.width, nativeSize.height)
                filter.scaleFactor = longestNative > 0 ? Float(min(1, maxPixelSize / longestNative)) : 1
            } else {
                filter.scaleFactor = 1
            }
            // `isDraftModeEnabled` is deliberately left alone (always off), never set per render:
            // flipping it invalidates `CIRAWFilter`'s cached demosaic, so every switch between a
            // mid-drag draft render and the settled one after it forced a full RAW re-decode —
            // measured at 3.6–4.6s for the first draft render of each drag, long enough that edits
            // only appeared after the mouse was released. At preview `scaleFactor` the non-draft
            // render already runs in ~75ms, so draft demosaicing bought nothing.
            return filter.outputImage
        }
        return standardImage
    }

    /// The preview size the "Auto EXP" measurement decodes at. Matches the editor's base preview
    /// size so, on the RAW path, measuring leaves `CIRAWFilter`'s demosaic cached at the scale the
    /// first preview render then asks for, instead of costing a second decode.
    public static let autoExposureMeasureSize: CGFloat = 1600

    /// Whether the loaded file is a camera RAW — the only kind "Auto EXP" ever applies to.
    /// JPEG/PNG/HEIC/TIFF were already exposed and tone-mapped in camera. Decided by the file's
    /// type, not by whether `CIRAWFilter` opened it: `CIRAWFilter` will happily open a JPEG too.
    public private(set) var isRAW = false

    /// How far the as-shot exposure is from a standard one, in EV (see `AutoExposure`) — measured
    /// once per loaded image from a decode with no user edits applied, then cached. 0 when nothing
    /// is loaded, and always 0 for a non-RAW image (see `isRAW`). Not thread-safe on its own; call
    /// it from wherever this renderer's other renders already run, one at a time.
    public func autoExposureEV() -> Double {
        guard isRAW else { return 0 }
        if let cachedAutoExposureEV { return cachedAutoExposureEV }
        guard let image = decodedImage(baseParams: .none, maxPixelSize: Self.autoExposureMeasureSize) else { return 0 }
        let ev = AutoExposure.estimate(from: image, context: context)
        cachedAutoExposureEV = ev
        return ev
    }

    /// The "Auto EXP" correction applied to a freshly decoded image, or `image` unchanged when
    /// it's off or measured as zero.
    private func autoExposed(_ image: CIImage, params: RawBaseParameters) -> CIImage {
        guard params.autoExposureEnabled, isRAW else { return image }
        let ev = autoExposureEV()
        guard ev != 0 else { return image }
        let adjust = CIFilter.exposureAdjust()
        adjust.inputImage = image
        adjust.ev = Float(ev)
        return adjust.outputImage ?? image
    }

    /// Renders a preview downscaled to fit within `maxPixelSize` on its longest side.
    ///
    /// Sets `CIRAWFilter.scaleFactor` so the demosaic itself runs at roughly preview resolution
    /// instead of the RAW's full native size — on a 40-60MP sensor that's the difference between
    /// decoding ~1600px and ~8000px on the long side, and every downstream kernel inherits the
    /// same reduction since they all run after this. `draft` is currently unused (it no longer
    /// touches demosaicing — see `decodedImage`); callers still pass `true` while the user is
    /// actively dragging a control, `false` once input has settled.
    public func renderPreview(baseParams: RawBaseParameters, stageStack: [StageParameters], maxPixelSize: CGFloat, draft: Bool = false) -> CGImage? {
        if baseParams.autoExposureEnabled, isRAW { _ = autoExposureEV() }
        guard var output = decodedImage(baseParams: baseParams, maxPixelSize: maxPixelSize) else { return nil }
        output = autoExposed(output, params: baseParams)
        output = postDecodeDenoised(output, params: baseParams)
        if let lensCorrection = baseParams.lensCorrection {
            output = LensCorrectionKernel.apply(to: output, params: lensCorrection)
        }
        output = Self.rotated(output, quarterTurns: baseParams.quarterTurns)
        for stage in stageStack where !stage.isEmpty {
            output = applyStage(stage, to: output)
        }
        if let spotRemoval = baseParams.spotRemoval {
            output = SpotRemovalKernel.apply(to: output, params: spotRemoval)
        }
        if let objectRemovals = baseParams.objectRemovals {
            output = ObjectRemovalKernel.apply(to: output, params: objectRemovals)
        }
        if let crop = baseParams.crop {
            output = CropTransform.apply(to: output, params: crop)
        }
        let extent = output.extent
        let longestSide = max(extent.width, extent.height)
        let scale = longestSide > maxPixelSize ? maxPixelSize / longestSide : 1
        let scaled = scale < 1 ? output.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : output
        return context.createCGImage(scaled, from: scaled.extent)
    }

    /// `image` turned clockwise (as seen on screen) by `quarterTurns` × 90°, moved back to a
    /// zero origin — downstream kernels and masks assume the extent starts at (0, 0).
    public static func rotated(_ image: CIImage, quarterTurns: Int) -> CIImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        // Core Image is y-up, so a clockwise turn on screen is a negative angle here.
        let turned = image.transformed(by: CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2))
        return turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
    }

    /// Renders at full native resolution, for export. `maxLongEdge`, when given, downscales the
    /// final composited image to fit that many pixels on its longer side — same tail-end scaling
    /// `renderPreview` does, just applied after the full-resolution demosaic/stage stack rather
    /// than before it, so a resized export still benefits from filtering/grading computed at full
    /// detail instead of at the smaller output size.
    public func renderFullResolution(baseParams: RawBaseParameters, stageStack: [StageParameters], maxLongEdge: CGFloat? = nil) -> CGImage? {
        if baseParams.autoExposureEnabled, isRAW { _ = autoExposureEV() }
        guard var output = decodedImage(baseParams: baseParams, maxPixelSize: nil) else { return nil }
        output = autoExposed(output, params: baseParams)
        output = postDecodeDenoised(output, params: baseParams)
        if let lensCorrection = baseParams.lensCorrection {
            output = LensCorrectionKernel.apply(to: output, params: lensCorrection)
        }
        output = Self.rotated(output, quarterTurns: baseParams.quarterTurns)
        for stage in stageStack where !stage.isEmpty {
            output = applyStage(stage, to: output)
        }
        if let spotRemoval = baseParams.spotRemoval {
            output = SpotRemovalKernel.apply(to: output, params: spotRemoval)
        }
        if let objectRemovals = baseParams.objectRemovals {
            output = ObjectRemovalKernel.apply(to: output, params: objectRemovals)
        }
        if let crop = baseParams.crop {
            output = CropTransform.apply(to: output, params: crop)
        }
        if let maxLongEdge {
            let extent = output.extent
            let longestSide = max(extent.width, extent.height)
            if longestSide > maxLongEdge {
                let scale = maxLongEdge / longestSide
                output = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }
        return context.createCGImage(output, from: output.extent)
    }
}
