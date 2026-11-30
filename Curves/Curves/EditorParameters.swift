import CoreGraphics
import Foundation
import ImageIO
import PhotoCatalog
import RawEngine

/// Builds render parameters from an asset's base fields and a stage's stored module fields, plus
/// the smaller per-module pieces and reset/has-edits helpers they're assembled from. Free
/// functions rather than computed properties on `EditorView` so every control cluster
/// (`EditorSidebarView`, `ColorBalanceBarView`) can build what it needs to hand to
/// `EditorRenderCoordinator` without funneling through a shared parent.

// MARK: - Base params (PhotoAsset — native `CIRAWFilter` inputs, not stackable per-stage)

func rawBaseParameters(for asset: PhotoAsset) -> RawBaseParameters {
    RawBaseParameters(
        exposure: asset.editExposure,
        neutralTemperature: asset.editWhiteBalanceEnabled ? asset.editNeutralTemperature : nil,
        neutralTint: asset.editWhiteBalanceEnabled ? asset.editNeutralTint : nil,
        sharpnessAmount: asset.editDetailEnabled ? asset.editSharpnessAmount : nil,
        denoise: (asset.editDetailEnabled ? asset.editDenoiseAmount : nil).map(DenoiseParameters.init(amount:)),
        lensCorrection: lensCorrectionParameters(for: asset),
        spotRemoval: spotRemovalParameters(for: asset),
        objectRemovals: objectRemovalParameters(for: asset),
        crop: cropParameters(for: asset),
        quarterTurns: asset.editOrientationQuarterTurns ?? 0,
        autoExposureEnabled: asset.editAutoExposureEnabled
    )
}

/// Looks up `asset`'s matched lens profile (see `LensCorrectionDatabase.profile`) and applies the
/// user's own enable switch/Amount dial on top. `nil` whenever the switch is off *or* no lens in
/// the database matched this shot's EXIF closely enough — both cases render exactly as if this
/// module didn't exist, matching every other module's "nil = no contribution" convention.
func lensCorrectionParameters(for asset: PhotoAsset) -> LensCorrectionParameters? {
    guard asset.editLensCorrectionEnabled else { return nil }
    guard var profile = LensCorrectionDatabase.shared.profile(
        cameraModel: asset.cameraModel, lensModel: asset.lensModel,
        focalLength: asset.focalLength, aperture: asset.aperture
    ) else { return nil }
    profile.intensity = asset.editLensCorrectionIntensity ?? 1
    return profile
}

/// Decodes `asset.spotRemovalData` (see its doc comment on `PhotoAsset`) back into the
/// `SpotRemovalParameters` `RawImageRenderer` reads — `nil` whenever there's no data, it fails to
/// decode, or it decodes to an empty list, same "nil = no contribution" convention as every other
/// base param.
func spotRemovalParameters(for asset: PhotoAsset) -> SpotRemovalParameters? {
    guard let data = asset.spotRemovalData,
          let spots = try? JSONDecoder().decode([SpotRemoval].self, from: data), !spots.isEmpty else { return nil }
    return SpotRemovalParameters(spots: spots)
}

/// Decodes `asset.objectRemovalData` (see its doc comment on `PhotoAsset`) back into the
/// `ObjectRemovalParameters` `RawImageRenderer` reads — same "nil = no contribution" convention as
/// `spotRemovalParameters(for:)`.
func objectRemovalParameters(for asset: PhotoAsset) -> ObjectRemovalParameters? {
    guard let data = asset.objectRemovalData,
          let removals = try? JSONDecoder().decode([ObjectRemoval].self, from: data), !removals.isEmpty else { return nil }
    return ObjectRemovalParameters(removals: removals)
}

/// `nil` whenever `asset` has no straighten/crop set at all — same "nil = no contribution"
/// convention as every other base param, checked via the crop rect fields (all four are always set
/// together by `CropEditorOverlay`, see their doc comment on `PhotoAsset`) rather than the angle
/// alone, since a rect-only crop with zero rotation is still a real crop to apply.
func cropParameters(for asset: PhotoAsset) -> CropParameters? {
    guard asset.editCropAngleDegrees != nil || asset.editCropRectWidth != nil else { return nil }
    return CropParameters(
        angleDegrees: asset.editCropAngleDegrees ?? 0,
        rect: CGRect(
            x: asset.editCropRectX ?? 0, y: asset.editCropRectY ?? 0,
            width: asset.editCropRectWidth ?? 1, height: asset.editCropRectHeight ?? 1
        )
    )
}

// MARK: - Stage params (the four stackable `CIColorKernel` modules)

/// Every module has a bypass switch — `nil` here means "skip this `CIColorKernel` pass
/// entirely", not just "run it at its numerically-no-op defaults". That's a real cost difference,
/// not just semantics: these are `CIColorKernel(source:)`-based (the deprecated Core Image Kernel
/// Language path, not native Metal), so running one at its defaults still pays for a full
/// pixel-buffer pass through it.
/// `nil` whenever the fader is untouched, dragged back to exactly 0, or its group's own switch
/// (`detailEnabled`, `PhotoAsset.editDetailEnabled` — see its doc comment) is off — there's no
/// separate per-field bypass switch for Dehaze itself (see `Stage.editDehazeAmount`'s doc comment).
func dehazeParameters(for stage: Stage, detailEnabled: Bool) -> DehazeParameters? {
    guard detailEnabled, let amount = stage.editDehazeAmount, amount != 0 else { return nil }
    return DehazeParameters(amount: amount)
}

func filmicParameters(for stage: Stage) -> FilmicRGBParameters? {
    guard stage.editFilmicEnabled else { return nil }
    let d = FilmicRGBParameters.darktableDefault
    return FilmicRGBParameters(
        blackPointSource: stage.editFilmicBlackPointSource ?? d.blackPointSource,
        whitePointSource: stage.editFilmicWhitePointSource ?? d.whitePointSource,
        latitude: stage.editFilmicLatitude ?? d.latitude,
        contrast: stage.editFilmicContrast ?? d.contrast,
        saturation: stage.editBalanceEnabled ? (stage.editFilmicSaturation ?? d.saturation) : d.saturation,
        balance: stage.editFilmicBalance ?? d.balance
    )
}

/// Mirrors `filmicParameters(for:)` — Filmic and AgX are alternative tone mappers for the same
/// pipeline slot (see `RawImageRenderer.applyStage(_:to:)`), each gated by its own `Stage` switch.
func agxParameters(for stage: Stage) -> AgXParameters? {
    guard stage.editAgXEnabled else { return nil }
    let d = AgXParameters.darktableDefault
    return AgXParameters(
        lookLift: stage.editAgXLift ?? d.lookLift,
        lookSlope: stage.editAgXSlope ?? d.lookSlope,
        lookBrightness: stage.editAgXBrightness ?? d.lookBrightness,
        lookSaturation: stage.editAgXSaturation ?? d.lookSaturation,
        lookHueMixRatio: stage.editAgXHueMix ?? d.lookHueMixRatio,
        blackRelativeEV: stage.editAgXBlackPointSource ?? d.blackRelativeEV,
        whiteRelativeEV: stage.editAgXWhitePointSource ?? d.whiteRelativeEV,
        contrast: stage.editAgXContrast ?? d.contrast
    )
}

/// Builds every `ColorBalanceRGBParameters` field from `stage`'s stored edits, except that the
/// "Color Wheels" group (12 Y/C/H fields) and the "Balance" group (Chroma/Vibrance) each fall back
/// to `ColorBalanceRGBParameters.darktableDefault`'s neutral value — not just the stored edit's own
/// `?? default` fallback, but unconditionally — whenever that group's own switch
/// (`editColorWheelsEnabled`/`editBalanceEnabled`) is off, same as `editColorBalanceEnabled`
/// already does for the whole struct but scoped to just that group's fields. Contrast has no group
/// switch of its own (it's a sidebar control, not part of either bar group) and always uses its
/// stored edit regardless.
func colorBalanceParameters(for stage: Stage) -> ColorBalanceRGBParameters? {
    guard stage.editColorBalanceEnabled else { return nil }
    let d = ColorBalanceRGBParameters.darktableDefault
    let wheels = stage.editColorWheelsEnabled
    // Each wheel's own bypass (`editColorBalanceShadowsOff` etc.) on top of the group's.
    let global = wheels && stage.editColorBalanceGlobalOff != true
    let shadows = wheels && stage.editColorBalanceShadowsOff != true
    let midtones = wheels && stage.editColorBalanceMidtonesOff != true
    let highlights = wheels && stage.editColorBalanceHighlightsOff != true
    let balance = stage.editBalanceEnabled
    return ColorBalanceRGBParameters(
        shadowsY: shadows ? (stage.editColorBalanceShadowsY ?? d.shadowsY) : d.shadowsY,
        shadowsC: shadows ? (stage.editColorBalanceShadowsC ?? d.shadowsC) : d.shadowsC,
        shadowsH: shadows ? (stage.editColorBalanceShadowsH ?? d.shadowsH) : d.shadowsH,
        midtonesY: midtones ? (stage.editColorBalanceMidtonesY ?? d.midtonesY) : d.midtonesY,
        midtonesC: midtones ? (stage.editColorBalanceMidtonesC ?? d.midtonesC) : d.midtonesC,
        midtonesH: midtones ? (stage.editColorBalanceMidtonesH ?? d.midtonesH) : d.midtonesH,
        highlightsY: highlights ? (stage.editColorBalanceHighlightsY ?? d.highlightsY) : d.highlightsY,
        highlightsC: highlights ? (stage.editColorBalanceHighlightsC ?? d.highlightsC) : d.highlightsC,
        highlightsH: highlights ? (stage.editColorBalanceHighlightsH ?? d.highlightsH) : d.highlightsH,
        globalY: global ? (stage.editColorBalanceGlobalY ?? d.globalY) : d.globalY,
        globalC: global ? (stage.editColorBalanceGlobalC ?? d.globalC) : d.globalC,
        globalH: global ? (stage.editColorBalanceGlobalH ?? d.globalH) : d.globalH,
        chromaGlobal: balance ? (stage.editColorBalanceChromaGlobal ?? d.chromaGlobal) : d.chromaGlobal,
        vibrance: balance ? (stage.editColorBalanceVibrance ?? d.vibrance) : d.vibrance,
        contrast: stage.editColorBalanceContrast ?? d.contrast
    )
}

/// `Stage` stores curve points flat-interleaved (`[x0, y0, x1, y1, ...]`) for SwiftData
/// persistence (see `Stage.editRGBCurvePoints`); `CurveEditorControl` works in `[SIMD2<Double>]`
/// for its own geometry math. This is the conversion boundary.
func rgbCurvePoints(for stage: Stage) -> [SIMD2<Double>] {
    guard let flat = stage.editRGBCurvePoints, flat.count >= 4, flat.count.isMultiple(of: 2) else {
        return RGBCurveParameters.identityPoints
    }
    return stride(from: 0, to: flat.count, by: 2).map { SIMD2(flat[$0], flat[$0 + 1]) }
}

/// `nil` — so no kernel pass runs at all — when the module is off, or when curve 1 is a straight
/// line with no black lift (nothing to do, so don't pay for a render pass doing it).
func rgbCurveParameters(for stage: Stage) -> RGBCurveParameters? {
    guard stage.editRGBCurveEnabled else { return nil }
    let points = rgbCurvePoints(for: stage)
    let blackLift = stage.editRGBCurveBlackLift ?? 0
    guard !isIdentityCurve(points) || blackLift != 0 else { return nil }
    return RGBCurveParameters(
        points: points, preserveColors: stage.editRGBCurvePreserveColors ?? true, blackLift: blackLift
    )
}

/// The stacked second curve (Curve "2" tab) — same enable switch and Preserve Color as curve 1,
/// no black lift of its own; `nil` (skipped entirely) while it's a straight line.
func rgbCurve2Parameters(for stage: Stage) -> RGBCurveParameters? {
    guard stage.editRGBCurveEnabled else { return nil }
    let points = rgbCurve2Points(for: stage)
    guard !isIdentityCurve(points) else { return nil }
    return RGBCurveParameters(points: points, preserveColors: stage.editRGBCurvePreserveColors ?? true)
}

func rgbCurve2Points(for stage: Stage) -> [SIMD2<Double>] {
    guard let flat = stage.editRGBCurve2Points, flat.count >= 4, flat.count.isMultiple(of: 2) else {
        return RGBCurveParameters.identityPoints
    }
    return stride(from: 0, to: flat.count, by: 2).map { SIMD2(flat[$0], flat[$0 + 1]) }
}

/// True when every point sits on the diagonal and the ends are at (0,0) and (1,1) — the curve
/// maps every tone to itself, whatever points it happens to contain.
func isIdentityCurve(_ points: [SIMD2<Double>]) -> Bool {
    let sorted = points.sorted { $0.x < $1.x }
    guard let first = sorted.first, let last = sorted.last else { return true }
    let tolerance = 1e-4
    return abs(first.x) < tolerance && abs(first.y) < tolerance
        && abs(last.x - 1) < tolerance && abs(last.y - 1) < tolerance
        && sorted.allSatisfy { abs($0.y - $0.x) < tolerance }
}

/// Same flat-interleaved <-> `[SIMD2<Double>]` conversion as `rgbCurvePoints`, but generalized
/// over the 3 color-zones curve keypaths.
func colorZonesPoints(for stage: Stage, _ keyPath: ReferenceWritableKeyPath<Stage, [Double]?>) -> [SIMD2<Double>] {
    guard let flat = stage[keyPath: keyPath], flat.count >= 4, flat.count.isMultiple(of: 2) else {
        return ColorZonesParameters.identityPoints
    }
    return stride(from: 0, to: flat.count, by: 2).map { SIMD2(flat[$0], flat[$0 + 1]) }
}

func colorZonesParameters(for stage: Stage) -> ColorZonesParameters? {
    guard stage.editColorZonesEnabled else { return nil }
    return ColorZonesParameters(
        lightnessPoints: colorZonesPoints(for: stage, \.editColorZonesLightnessPoints),
        chromaPoints: colorZonesPoints(for: stage, \.editColorZonesChromaPoints),
        huePoints: colorZonesPoints(for: stage, \.editColorZonesHuePoints)
    )
}

/// `nil` whenever no LUT is loaded (`lut3DData`/`lut3DSize` unset), regardless of
/// `editLUT3DEnabled` — a bypass switch has nothing to bypass until a LUT exists.
func lut3DParameters(for stage: Stage) -> LUT3DParameters? {
    guard stage.editLUT3DEnabled, let data = stage.lut3DData, let size = stage.lut3DSize, size >= 2 else { return nil }
    let lut = LUT3D(size: size, data: data, title: stage.lut3DTitle)
    return LUT3DParameters(lut: lut, intensity: stage.lut3DIntensity ?? 1)
}

func stageParameters(for stage: Stage, detailEnabled: Bool) -> StageParameters {
    StageParameters(
        exposure: stage.editExposure,
        dehaze: dehazeParameters(for: stage, detailEnabled: detailEnabled),
        filmicRGB: filmicParameters(for: stage),
        agx: agxParameters(for: stage),
        colorBalanceRGB: colorBalanceParameters(for: stage),
        colorZones: colorZonesParameters(for: stage),
        rgbCurve: rgbCurveParameters(for: stage),
        rgbCurve2: rgbCurve2Parameters(for: stage),
        lut3D: lut3DParameters(for: stage),
        maskData: stage.maskData
    )
}

// MARK: - Compositing

/// The full set of stages that contribute to this asset's rendered image, in the fixed
/// Scene → Single → Custom order, filtered to enabled stages. Selecting a different stage for
/// *editing* (`EditorView.selectedStage`) never changes this — the render always composites every
/// active stage regardless of which one's controls are currently shown. No separate step for
/// stacking: `asset.singleStage`/`.customStages` already resolve to the stack's shared stages when
/// `asset.stack` is set (see `PhotoAsset.singleStage`'s doc comment), so this reads the same either
/// way.
func activeStageStack(for asset: PhotoAsset) -> [Stage] {
    var stack: [Stage] = []
    if let sceneStage = asset.scene?.stage {
        stack.append(sceneStage)
    }
    stack.append(asset.singleStage)
    stack.append(contentsOf: asset.customStages)
    return stack.filter(\.isEnabled)
}

/// Every render needs the full composited stack, not just the stage being edited — same "every
/// render needs all modules" reasoning the single-stage version of this file used to document,
/// just widened from one stage's modules to every active stage's. Takes `activeStages` as an
/// already-computed array (see `EditorView.activeStages`) rather than recomputing it via
/// `activeStageStack(for:)` here — that walks relationships and is too expensive to redo on every
/// single slider-drag tick.
/// `history` is `nil` at the few call sites that make a *structural* change (add/delete/rename a
/// stage, flip a stage's own `isEnabled`) — see `EditHistory`'s doc comment for why those aren't
/// undoable. Every value-level call site passes its `EditHistory` so the edit is undoable.
@MainActor
func scheduleRender(for asset: PhotoAsset, activeStages: [Stage], coordinator: EditorRenderCoordinator, history: EditHistory? = nil) {
    history?.registerChange(asset: asset, activeStages: activeStages)
    coordinator.scheduleRender(
        baseParams: rawBaseParameters(for: asset),
        stageStack: activeStages.map { stageParameters(for: $0, detailEnabled: asset.editDetailEnabled) }
    )
}

// MARK: - Module auto-toggle

/// A module's own bypass switch, described generically enough to cover a `Stage`-level switch, a
/// `PhotoAsset`-level switch, or (Detail's) one whose fields span both — the closures just close
/// over whichever object(s) actually hold the relevant fields, so this one type serves every call
/// site in `EditorSidebarView`/`ColorBalanceBarView` instead of a bespoke variant per owner type.
struct ModuleGate {
    let hasAdjustments: () -> Bool
    let setEnabled: (Bool) -> Void
}

/// Keeps a module's bypass switch in sync with whether it actually holds any adjustments. Call
/// with the module's `hasAdjustments` result from *before* the edit that just happened (`stageBind`/
/// `bind`'s setters, and the few bespoke value-change closures, all do this around their own
/// mutation). Forced off the instant a module empties out — there's no reason to keep paying a
/// module's render cost (Filmic/Color Balance/RGB Curve/Color Zones are `CIColorKernel` passes,
/// real cost even at neutral defaults, see `filmicParameters`'s doc comment) once nothing in it
/// differs from the identity case. Forced *on* only on the transition from empty to non-empty —
/// otherwise the very edit that just gave the module its first adjustment would silently not
/// render. Never forces a module back on while it already had adjustments: that's what lets a user
/// manually bypass a populated module (keeping its values, suppressing its effect) without a later
/// edit to one of its *other* fields fighting the toggle back on.
func syncModuleEnabled(_ gate: ModuleGate, hadAdjustments: Bool) {
    let hasAdjustmentsNow = gate.hasAdjustments()
    if !hasAdjustmentsNow {
        gate.setEnabled(false)
    } else if !hadAdjustments {
        gate.setEnabled(true)
    }
}

// MARK: - Has-adjustments

func filmicHasAdjustments(_ stage: Stage) -> Bool {
    stage.editFilmicWhitePointSource != nil || stage.editFilmicBlackPointSource != nil
        || stage.editFilmicContrast != nil || stage.editFilmicLatitude != nil
        || stage.editFilmicSaturation != nil || stage.editFilmicBalance != nil
}

func agxHasAdjustments(_ stage: Stage) -> Bool {
    stage.editAgXWhitePointSource != nil || stage.editAgXBlackPointSource != nil
        || stage.editAgXContrast != nil || stage.editAgXSlope != nil || stage.editAgXLift != nil
        || stage.editAgXBrightness != nil || stage.editAgXSaturation != nil || stage.editAgXHueMix != nil
}

// MARK: - Tone mapper selection

/// Filmic and AgX are alternative tone mappers for the same pipeline slot (see
/// `RawImageRenderer.applyStage(_:to:)`) — this is a UI-only selection, not a persisted field;
/// it's derived from/written back to `Stage.editFilmicEnabled`/`editAgXEnabled` directly.
enum ToneMapper: Hashable {
    case off, filmic, agx
}

func toneMapper(for stage: Stage) -> ToneMapper {
    if stage.editFilmicEnabled { return .filmic }
    if stage.editAgXEnabled { return .agx }
    return .off
}

/// The single place mutual exclusivity between Filmic and AgX is enforced: sets exactly one of
/// `editFilmicEnabled`/`editAgXEnabled` `true` (or neither, for `.off`) and the other `false`.
func setToneMapper(_ stage: Stage, to mapper: ToneMapper) {
    stage.editFilmicEnabled = mapper == .filmic
    stage.editAgXEnabled = mapper == .agx
}

func colorWheelsHasAdjustments(_ stage: Stage) -> Bool {
    stage.editColorBalanceGlobalY != nil || stage.editColorBalanceGlobalC != nil || stage.editColorBalanceGlobalH != nil
        || stage.editColorBalanceShadowsY != nil || stage.editColorBalanceShadowsC != nil || stage.editColorBalanceShadowsH != nil
        || stage.editColorBalanceMidtonesY != nil || stage.editColorBalanceMidtonesC != nil || stage.editColorBalanceMidtonesH != nil
        || stage.editColorBalanceHighlightsY != nil || stage.editColorBalanceHighlightsC != nil || stage.editColorBalanceHighlightsH != nil
}

func balanceGroupHasAdjustments(_ stage: Stage) -> Bool {
    stage.editColorBalanceChromaGlobal != nil || stage.editColorBalanceVibrance != nil || stage.editFilmicSaturation != nil
}

/// The whole Color Balance RGB module's own adjustments, spanning both sub-groups (Wheels/
/// Balance) plus Contrast, which has no sub-group switch of its own — see
/// `Stage.editColorBalanceContrast`'s doc comment.
func colorBalanceHasAdjustments(_ stage: Stage) -> Bool {
    colorWheelsHasAdjustments(stage) || balanceGroupHasAdjustments(stage) || stage.editColorBalanceContrast != nil
}

func rgbCurveHasAdjustments(_ stage: Stage) -> Bool {
    stage.editRGBCurvePoints != nil || stage.editRGBCurvePreserveColors != nil || stage.editRGBCurveBlackLift != nil
        || stage.editRGBCurve2Points != nil
}

func colorZonesHasAdjustments(_ stage: Stage) -> Bool {
    stage.editColorZonesLightnessPoints != nil || stage.editColorZonesChromaPoints != nil
        || stage.editColorZonesHuePoints != nil
}

func lut3DHasAdjustments(_ stage: Stage) -> Bool {
    stage.lut3DData != nil
}

func whiteBalanceHasAdjustments(_ asset: PhotoAsset) -> Bool {
    asset.editNeutralTemperature != nil || asset.editNeutralTint != nil
}

/// Spans both `asset` (Sharpness, Denoise) and `stage` (Dehaze) — "Detail" is the one bypass
/// switch that gates fields living on two different owners, see
/// `PhotoAsset.editDetailEnabled`'s doc comment.
func detailHasAdjustments(asset: PhotoAsset, stage: Stage) -> Bool {
    asset.editSharpnessAmount != nil || asset.editDenoiseAmount != nil || stage.editDehazeAmount != nil
}

/// Whether `asset` has a straighten angle or crop rect set — see the crop fields' doc comment on
/// `PhotoAsset` for why checking the rect's width alone is enough (all four rect fields are always
/// set together).
func cropHasAdjustments(_ asset: PhotoAsset) -> Bool {
    asset.editCropAngleDegrees != nil || asset.editCropRectWidth != nil
}

/// True whenever `asset` has at least one spot committed — checked via the decoded params rather
/// than just `asset.spotRemovalData != nil`, so a "Done" that leaves the spot list empty (every
/// spot deleted) still reports no adjustments instead of leaving a stale non-nil-but-empty blob
/// looking like a real edit.
func spotRemovalHasAdjustments(_ asset: PhotoAsset) -> Bool {
    spotRemovalParameters(for: asset) != nil
}

/// Same "check the decoded params, not just non-nil Data" reasoning as `spotRemovalHasAdjustments`.
func objectRemovalHasAdjustments(_ asset: PhotoAsset) -> Bool {
    objectRemovalParameters(for: asset) != nil
}

// MARK: - Reset

func resetRGBCurve(_ stage: Stage) {
    stage.editRGBCurveEnabled = false
    stage.editRGBCurvePoints = nil
    stage.editRGBCurve2Points = nil
    stage.editRGBCurvePreserveColors = nil
    stage.editRGBCurveBlackLift = nil
}

func resetColorZones(_ stage: Stage) {
    stage.editColorZonesEnabled = false
    stage.editColorZonesLightnessPoints = nil
    stage.editColorZonesChromaPoints = nil
    stage.editColorZonesHuePoints = nil
}

func resetLUT3D(_ stage: Stage) {
    stage.editLUT3DEnabled = false
    stage.lut3DData = nil
    stage.lut3DSize = nil
    stage.lut3DTitle = nil
    stage.lut3DIntensity = nil
}

func resetCrop(_ asset: PhotoAsset) {
    asset.editCropAngleDegrees = nil
    asset.editCropRectX = nil
    asset.editCropRectY = nil
    asset.editCropRectWidth = nil
    asset.editCropRectHeight = nil
}

// MARK: - Rotate

/// Turns `asset` a quarter turn and turns every geometric edit already on it to match — crop,
/// spot removals, AI object removals, and the masks/gradients of stages this photo owns — since
/// they're all defined in the upright frame `RawBaseParameters.quarterTurns` produces. Shared
/// scene/stack stages are left alone: other photos use them too.
@MainActor
func rotatePhoto(_ asset: PhotoAsset, clockwise: Bool) {
    let step = clockwise ? 1 : 3
    let turns = ((asset.editOrientationQuarterTurns ?? 0) + step) % 4
    // Radii are fractions of the frame's width, which becomes its height.
    let widthRatio = frameAspect(of: asset) ?? 1

    asset.editOrientationQuarterTurns = turns == 0 ? nil : turns

    if let x = asset.editCropRectX, let y = asset.editCropRectY,
       let w = asset.editCropRectWidth, let h = asset.editCropRectHeight {
        let rect = turnedRect(CGRect(x: x, y: y, width: w, height: h), clockwise: clockwise)
        asset.editCropRectX = rect.minX
        asset.editCropRectY = rect.minY
        asset.editCropRectWidth = rect.width
        asset.editCropRectHeight = rect.height
    }

    if let data = asset.spotRemovalData, var spots = try? JSONDecoder().decode([SpotRemoval].self, from: data) {
        for index in spots.indices {
            let target = turnedPoint(CGPoint(x: spots[index].targetX, y: spots[index].targetY), clockwise: clockwise)
            let source = turnedPoint(CGPoint(x: spots[index].sourceX, y: spots[index].sourceY), clockwise: clockwise)
            spots[index].targetX = target.x
            spots[index].targetY = target.y
            spots[index].sourceX = source.x
            spots[index].sourceY = source.y
            spots[index].radius *= widthRatio
        }
        asset.spotRemovalData = try? JSONEncoder().encode(spots)
    }

    if let data = asset.objectRemovalData, var removals = try? JSONDecoder().decode([ObjectRemoval].self, from: data) {
        for index in removals.indices {
            let r = removals[index]
            let rect = turnedRect(CGRect(x: r.cropX, y: r.cropY, width: r.cropWidth, height: r.cropHeight), clockwise: clockwise)
            removals[index].cropX = rect.minX
            removals[index].cropY = rect.minY
            removals[index].cropWidth = rect.width
            removals[index].cropHeight = rect.height
            if let mask = turnedPNG(r.maskData, step: step) { removals[index].maskData = mask }
            if let patch = turnedPNG(r.previewPatchData, step: step) { removals[index].previewPatchData = patch }
        }
        asset.objectRemovalData = try? JSONEncoder().encode(removals)
    }

    for stage in asset.stages ?? [] {
        if let mask = stage.maskData { stage.maskData = turnedPNG(mask, step: step) ?? mask }
        if let x = stage.gradientStartX, let y = stage.gradientStartY {
            let p = turnedPoint(CGPoint(x: x, y: y), clockwise: clockwise)
            stage.gradientStartX = p.x
            stage.gradientStartY = p.y
        }
        if let x = stage.gradientEndX, let y = stage.gradientEndY {
            let p = turnedPoint(CGPoint(x: x, y: y), clockwise: clockwise)
            stage.gradientEndX = p.x
            stage.gradientEndY = p.y
        }
        stage.gradientRadius = stage.gradientRadius.map { $0 * widthRatio }
        stage.gradientFeather = stage.gradientFeather.map { $0 * widthRatio }
    }
}

/// Normalized, top-left-origin point after a quarter turn of the frame.
private func turnedPoint(_ p: CGPoint, clockwise: Bool) -> CGPoint {
    clockwise ? CGPoint(x: 1 - p.y, y: p.x) : CGPoint(x: p.y, y: 1 - p.x)
}

private func turnedRect(_ r: CGRect, clockwise: Bool) -> CGRect {
    clockwise
        ? CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        : CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
}

private func turnedPNG(_ data: Data, step: Int) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let turned = ThumbnailProvider.rotated(image, quarterTurns: step) else { return nil }
    return ObjectRemovalBaking.pngData(from: turned)
}

/// Width ÷ height of `asset`'s current upright frame (before the turn being applied), read from the
/// file's header — EXIF orientation applied the way the decoders apply it, then this photo's own
/// turns. `nil` if the header can't be read.
private func frameAspect(of asset: PhotoAsset) -> Double? {
    guard let source = CGImageSourceCreateWithURL(asset.resolvedURL() as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Double,
          let height = props[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 else { return nil }
    let exifSwaps = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
    let turnSwaps = (asset.editOrientationQuarterTurns ?? 0) % 2 == 1
    return exifSwaps != turnSwaps ? height / width : width / height
}
