import AppKit
import SwiftUI
import PhotoCatalog
import RawEngine

/// Replaces the plain preview `Image` in `EditorView`'s image pane while `EditorView.cropEditing`
/// is set — straighten (rotate) plus a draggable crop rectangle on the left, and a live preview of
/// the cropped result on the right. Asset-level, not per-`Stage` (see `CropParameters`'s doc
/// comment), so this reads/writes `asset` directly rather than a `Stage`.
///
/// The crop rectangle lives in the coordinate frame of the *rotated* image (`CropParameters.rect`'s
/// own convention) — visually, the photo rotates live under `.rotationEffect` while the crop
/// rectangle's handles stay axis-aligned on screen, like Lightroom's straighten-while-cropping.
///
/// All geometry is done in *pixel* space (the preview image's pixels, origin at the image center,
/// y down) rather than in normalized units: an aspect lock is a pixel ratio, and the normalized
/// frame itself changes size with every straighten tick, so normalized math silently distorts
/// both. `cropRect` (normalized) is only derived from the pixel rect for drawing and saving.
///
/// Two rects are kept: `intent`, the crop the user actually asked for (set by handle drags and
/// aspect changes, never by straightening), and the displayed crop, which is `intent` shrunk just
/// enough to stay inside the rotated photo at the current angle (`fitted(_:)`). Straightening
/// re-derives the displayed crop from `intent` every tick, so rotating back undoes the shrink.
///
/// A drag that would leave the photo is clamped to the furthest safe position along the drag
/// (then slid along the boundary on each axis), not rejected outright — rejecting made a handle
/// sitting at the boundary feel ungrabbable.
struct CropEditorOverlay: View {
    let asset: PhotoAsset
    /// Threaded through only to build an *uncropped* preview render for this overlay — see
    /// `loadUncroppedPreview`'s doc comment for why this can't just reuse `coordinator.previewImage`.
    let activeStages: [Stage]
    let coordinator: EditorRenderCoordinator
    var onFinished: () -> Void

    @Environment(ColorSchemeStore.self) private var uiColors
    @AppStorage(AppSettingsKey.cropAspect) private var lastAspect: AspectOption = .freeform

    /// This overlay's own preview render, deliberately independent of `coordinator.previewImage` —
    /// see `loadUncroppedPreview`.
    @State private var previewImage: CGImage?

    @State private var angleDegrees: Double = 0
    /// Normalized (0...1) crop rect in the *rotated* image's frame — see `CropParameters.rect`.
    @State private var cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The user's requested crop in pixel space, independent of the straighten angle — see the
    /// type's doc comment.
    @State private var intent = CGRect.zero
    @State private var aspect: AspectOption = .freeform
    @State private var portrait = false
    @State private var gridStyle: GridStyle = .thirds
    @State private var activeHandle: Handle?
    /// Pixel-space crop captured once at the start of a drag, so every `onChanged` computes from
    /// the same starting point rather than compounding per-frame deltas.
    @State private var dragStartRect: CGRect?
    @State private var isReady = false

    /// Ratios are stored orientation-free (long side : short side); `portrait` picks the direction,
    /// so 4:5 and 5:4 are one option with an orientation toggle rather than two options.
    enum AspectOption: String, CaseIterable, Identifiable {
        case freeform, original, square, r4x5, r2x3, r5x7, r16x9
        var id: String { rawValue }

        /// Long side / short side; `nil` for freeform, and for original (which depends on the photo).
        var longRatio: Double? {
            switch self {
            case .freeform, .original: return nil
            case .square: return 1
            case .r4x5: return 5.0 / 4
            case .r2x3: return 3.0 / 2
            case .r5x7: return 7.0 / 5
            case .r16x9: return 16.0 / 9
            }
        }

        func label(portrait: Bool) -> String {
            switch self {
            case .freeform: return "Freeform"
            case .original: return "Original"
            case .square: return "1:1"
            case .r4x5: return portrait ? "4:5" : "5:4"
            case .r2x3: return portrait ? "2:3" : "3:2"
            case .r5x7: return portrait ? "5:7" : "7:5"
            case .r16x9: return portrait ? "9:16" : "16:9"
            }
        }
    }

    enum GridStyle: String, CaseIterable, Identifiable {
        case none = "None"
        case thirds = "Thirds"
        case grid = "Grid"
        case diagonals = "Diagonals"
        case goldenRatio = "Golden Ratio"
        var id: String { rawValue }
    }

    private enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move

        var isLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
        var isRight: Bool { self == .topRight || self == .right || self == .bottomRight }
        var isTop: Bool { self == .topLeft || self == .top || self == .topRight }
        var isBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
        var isCorner: Bool { (isLeft || isRight) && (isTop || isBottom) }
    }

    private static let handleHitRadius: CGFloat = 28
    /// Space kept around the photo inside the canvas so a handle sitting on the photo's edge can
    /// still be grabbed from outside it — the drag gesture only covers the canvas.
    private static let canvasMargin: CGFloat = 24

    private var imageSize: CGSize {
        guard let previewImage else { return .zero }
        return CGSize(width: previewImage.width, height: previewImage.height)
    }

    private var rotatedSize: CGSize {
        Self.rotatedSize(originalSize: imageSize, angleDegrees: angleDegrees)
    }

    /// The locked width / height in pixels, `nil` for freeform.
    private var lockedRatio: Double? {
        let long: Double
        switch aspect {
        case .freeform: return nil
        case .original:
            guard imageSize.width > 0, imageSize.height > 0 else { return nil }
            long = max(imageSize.width, imageSize.height) / min(imageSize.width, imageSize.height)
        default: long = aspect.longRatio ?? 1
        }
        return portrait ? 1 / long : long
    }

    var body: some View {
        VStack(spacing: 0) {
            if let previewImage, isReady {
                HStack(spacing: 16) {
                    cropCanvas(previewImage)
                    resultPreview(previewImage)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            } else {
                ProgressView("Loading…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            toolbar
        }
        .task(id: asset.id) {
            isReady = false
            await loadUncroppedPreview()
            loadGeometry()
            isReady = true
        }
    }

    /// Renders this overlay's own preview with `crop: nil` forced, independent of whatever
    /// `coordinator.previewImage` currently shows. Necessary because `coordinator`'s own render
    /// pipeline applies the asset's *stored* crop (`EditorParameters.cropParameters(for:)`) — if
    /// this overlay displayed that directly, reopening "Crop & Straighten…" on a photo that already
    /// has a crop would show the already-cropped result with no way to see (or recover) the parts
    /// trimmed away, rather than the full frame to re-crop from.
    private func loadUncroppedPreview() async {
        var baseParams = rawBaseParameters(for: asset)
        baseParams.crop = nil
        let stageStack = activeStages.map { stageParameters(for: $0, detailEnabled: asset.editDetailEnabled) }
        let renderer = coordinator.renderer
        let image = await Task.detached(priority: .userInitiated) {
            renderer.renderPreview(baseParams: baseParams, stageStack: stageStack, maxPixelSize: 1600)
        }.value
        previewImage = image
    }

    // MARK: - Panes

    private func cropCanvas(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let fitRect = Self.aspectFitRect(
                imageSize: rotatedSize,
                in: CGRect(origin: .zero, size: geometry.size).insetBy(dx: Self.canvasMargin, dy: Self.canvasMargin)
            )
            let scale = rotatedSize.width > 0 ? fitRect.width / rotatedSize.width : 1
            let viewCropRect = Self.viewRect(for: cropRect, fitRect: fitRect)
            ZStack {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: imageSize.width * scale, height: imageSize.height * scale)
                    .rotationEffect(.degrees(angleDegrees))
                    .position(x: fitRect.midX, y: fitRect.midY)
                scrim(containerSize: geometry.size, cropRect: viewCropRect)
                gridOverlay(in: viewCropRect)
                Rectangle()
                    .stroke(Color.white, lineWidth: 1)
                    .frame(width: viewCropRect.width, height: viewCropRect.height)
                    .position(x: viewCropRect.midX, y: viewCropRect.midY)
                    .allowsHitTesting(false)
                handleMarks(in: viewCropRect)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let handle = activeHandle ?? Self.nearestHandle(to: location, cropRect: viewCropRect)
                    Self.cursor(for: handle).set()
                case .ended:
                    NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragStartRect == nil {
                            activeHandle = Self.nearestHandle(to: value.startLocation, cropRect: viewCropRect)
                            dragStartRect = pixelRect(for: cropRect)
                        }
                        guard let handle = activeHandle, let start = dragStartRect, scale > 0 else { return }
                        let result = clampedDrag(
                            start, handle: handle,
                            dx: value.translation.width / scale, dy: value.translation.height / scale
                        )
                        intent = result
                        cropRect = normalizedRect(for: result)
                    }
                    .onEnded { _ in
                        activeHandle = nil
                        dragStartRect = nil
                    }
            )
        }
    }

    /// The cropped, straightened result, drawn straight from the uncropped preview so it follows
    /// every drag and slider tick without a render.
    private func resultPreview(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let rotated = rotatedSize
            let cropSize = CGSize(width: cropRect.width * rotated.width, height: cropRect.height * rotated.height)
            let available = CGRect(origin: .zero, size: geometry.size).insetBy(dx: Self.canvasMargin, dy: Self.canvasMargin)
            let scale = cropSize.width > 0 && cropSize.height > 0
                ? min(available.width / cropSize.width, available.height / cropSize.height) : 1
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: imageSize.width * scale, height: imageSize.height * scale)
                .rotationEffect(.degrees(angleDegrees))
                .position(
                    x: (rotated.width / 2 - cropRect.minX * rotated.width) * scale,
                    y: (rotated.height / 2 - cropRect.minY * rotated.height) * scale
                )
                .frame(width: cropSize.width * scale, height: cropSize.height * scale)
                .clipped()
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Overlay drawing

    private func scrim(containerSize: CGSize, cropRect: CGRect) -> some View {
        Color.black.opacity(0.55)
            .frame(width: containerSize.width, height: containerSize.height)
            .mask(
                Rectangle()
                    .fill(style: FillStyle(eoFill: true))
                    .overlay(
                        Rectangle()
                            .frame(width: cropRect.width, height: cropRect.height)
                            .position(x: cropRect.midX, y: cropRect.midY)
                            .blendMode(.destinationOut)
                    )
                    .compositingGroup()
            )
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func gridOverlay(in rect: CGRect) -> some View {
        Path { path in
            for fraction in Self.gridLineFractions(gridStyle) {
                let x = rect.minX + fraction * rect.width
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
                let y = rect.minY + fraction * rect.height
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            if gridStyle == .diagonals {
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            }
        }
        .stroke(Color.white.opacity(0.6), lineWidth: 1)
        .allowsHitTesting(false)
    }

    /// L-shaped corner brackets and short edge bars, drawn just inside the crop frame.
    private func handleMarks(in rect: CGRect) -> some View {
        let arm = min(18, rect.width / 3, rect.height / 3)
        let bar = min(24, rect.width / 3, rect.height / 3)
        return Path { path in
            for (corner, dx, dy) in [
                (CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0), (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0), (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0),
            ] {
                path.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
                path.addLine(to: corner)
                path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
            }
            path.move(to: CGPoint(x: rect.midX - bar / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX + bar / 2, y: rect.minY))
            path.move(to: CGPoint(x: rect.midX - bar / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX + bar / 2, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: rect.midY - bar / 2))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY + bar / 2))
            path.move(to: CGPoint(x: rect.maxX, y: rect.midY - bar / 2))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY + bar / 2))
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .square))
        .shadow(color: .black.opacity(0.4), radius: 1)
        .allowsHitTesting(false)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Text("Straighten")
                .font(.caption)
                .foregroundStyle(.secondary)
            MinimalSlider(value: angleBinding, range: -45...45, resetValue: 0)
                .frame(width: 160)
            Text(String(format: "%.1f°", angleDegrees))
                .font(.caption.monospacedDigit())
                .frame(width: 44, alignment: .leading)

            Divider().frame(height: 20)

            Text("Aspect")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Aspect", selection: aspectBinding) {
                ForEach(AspectOption.allCases) { option in
                    Text(option.label(portrait: portrait)).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 110)
            Button { toggleOrientation() } label: {
                Image(systemName: portrait ? "rectangle.portrait" : "rectangle")
                    .frame(width: 22, height: 18)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .disabled(aspect == .square)
            .help(portrait ? "Portrait — click for landscape" : "Landscape — click for portrait")

            Divider().frame(height: 20)

            Text("Grid")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Grid", selection: $gridStyle) {
                ForEach(GridStyle.allCases) { style in
                    Text(style.rawValue).tag(style)
                }
            }
            .labelsHidden()
            .frame(width: 120)

            Spacer(minLength: 12)

            Button("Reset") { resetAll() }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
            Button("Cancel") { onFinished() }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .keyboardShortcut(.cancelAction)
            Button("Done") { finish() }
                .buttonStyle(.plain)
                .foregroundStyle(uiColors.accentColor)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(12)
        .disabled(!isReady)
    }

    // MARK: - Actions

    private var angleBinding: Binding<Double> {
        Binding(
            get: { angleDegrees },
            set: { newValue in
                angleDegrees = newValue
                cropRect = normalizedRect(for: fitted(intent))
            }
        )
    }

    /// A binding rather than `.onChange(of: aspect)`, so `loadGeometry` can set `aspect` without
    /// re-cropping the stored rect.
    private var aspectBinding: Binding<AspectOption> {
        Binding(
            get: { aspect },
            set: { newValue in
                aspect = newValue
                lastAspect = newValue
                if newValue == .original { portrait = imageSize.height > imageSize.width }
                applyAspect()
            }
        )
    }

    private func toggleOrientation() {
        portrait.toggle()
        if aspect == .freeform {
            let current = pixelRect(for: cropRect)
            intent = CGRect(
                x: current.midX - current.height / 2, y: current.midY - current.width / 2,
                width: current.height, height: current.width
            )
            cropRect = normalizedRect(for: fitted(intent))
        } else {
            applyAspect()
        }
    }

    /// Re-frames to the largest centered rect of the locked ratio that fits the photo, then fits
    /// that to the current angle — the angle-0 rect is kept as `intent` so straightening back to 0
    /// restores it in full.
    private func applyAspect() {
        guard let ratio = lockedRatio else { return }
        var width = imageSize.width
        var height = width / ratio
        if height > imageSize.height {
            height = imageSize.height
            width = height * ratio
        }
        intent = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        cropRect = normalizedRect(for: fitted(intent))
    }

    private func resetAll() {
        angleDegrees = 0
        if aspect == .freeform || aspect == .original {
            if aspect == .original { portrait = imageSize.height > imageSize.width }
            intent = CGRect(x: -imageSize.width / 2, y: -imageSize.height / 2, width: imageSize.width, height: imageSize.height)
            cropRect = normalizedRect(for: fitted(intent))
        } else {
            applyAspect()
        }
    }

    // MARK: - Pixel-space geometry

    /// Normalized rotated-frame rect → pixel rect centered on the image center.
    private func pixelRect(for normalized: CGRect) -> CGRect {
        let size = rotatedSize
        return CGRect(
            x: (normalized.minX - 0.5) * size.width, y: (normalized.minY - 0.5) * size.height,
            width: normalized.width * size.width, height: normalized.height * size.height
        )
    }

    private func normalizedRect(for pixel: CGRect) -> CGRect {
        let size = rotatedSize
        guard size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(
            x: pixel.minX / size.width + 0.5, y: pixel.minY / size.height + 0.5,
            width: pixel.width / size.width, height: pixel.height / size.height
        )
    }

    private var minimumSide: CGFloat { max(8, min(imageSize.width, imageSize.height) * 0.02) }

    private func isSafe(_ rect: CGRect, minimumSide: CGFloat? = nil) -> Bool {
        let minSide = minimumSide ?? self.minimumSide
        guard rect.width >= minSide - 0.001, rect.height >= minSide - 0.001 else { return false }
        return Self.cornersInsidePhoto(rect, angleDegrees: angleDegrees, originalSize: imageSize)
    }

    /// `rect` shrunk about its own center (or the photo's center, if its own center has rotated
    /// out of the photo) just enough to fit inside the photo at the current angle. Keeps `rect`'s
    /// aspect, so a locked ratio survives straightening.
    private func fitted(_ rect: CGRect) -> CGRect {
        guard imageSize.width > 0, !isSafe(rect, minimumSide: 0) else { return rect }
        let ownCenter = CGPoint(x: rect.midX, y: rect.midY)
        let pivot = Self.cornersInsidePhoto(
            CGRect(origin: ownCenter, size: .zero), angleDegrees: angleDegrees, originalSize: imageSize
        ) ? ownCenter : .zero
        func scaled(_ s: CGFloat) -> CGRect {
            CGRect(
                x: pivot.x + (rect.minX - pivot.x) * s, y: pivot.y + (rect.minY - pivot.y) * s,
                width: rect.width * s, height: rect.height * s
            )
        }
        let s = Self.bisect { isSafe(scaled($0), minimumSide: 0) }
        return scaled(s)
    }

    /// The furthest safe rect along the drag: first along the drag's own direction, then — so a
    /// handle slides along the boundary instead of stopping dead — each axis on its own.
    private func clampedDrag(_ start: CGRect, handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        let ratio = lockedRatio
        let minSide = minimumSide
        func candidate(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            Self.resized(start, handle: handle, dx: x, dy: y, ratio: ratio, minimumSide: minSide)
        }
        let full = candidate(dx, dy)
        if isSafe(full) { return full }
        let t = Self.bisect { isSafe(candidate(dx * $0, dy * $0)) }
        var x = dx * t, y = dy * t
        let ty = Self.bisect { isSafe(candidate(x, y + (dy - y) * $0)) }
        y += (dy - y) * ty
        let tx = Self.bisect { isSafe(candidate(x + (dx - x) * $0, y)) }
        x += (dx - x) * tx
        let result = candidate(x, y)
        return isSafe(result) ? result : start
    }

    // MARK: - Geometry loading / saving

    private func loadGeometry() {
        angleDegrees = asset.editCropAngleDegrees ?? 0
        let isPortraitPhoto = imageSize.height > imageSize.width
        if let x = asset.editCropRectX, let y = asset.editCropRectY,
           let w = asset.editCropRectWidth, let h = asset.editCropRectHeight {
            cropRect = CGRect(x: x, y: y, width: w, height: h)
            intent = pixelRect(for: cropRect)
            // The lock isn't stored, so recover it from the saved crop's own shape.
            let ratio = intent.height > 0 ? intent.width / intent.height : 1
            portrait = ratio < 1
            aspect = Self.matchingAspect(ratio: ratio, imageSize: imageSize) ?? .freeform
        } else {
            portrait = isPortraitPhoto
            aspect = lastAspect
            intent = CGRect(x: -imageSize.width / 2, y: -imageSize.height / 2, width: imageSize.width, height: imageSize.height)
            cropRect = normalizedRect(for: fitted(intent))
            applyAspect()
        }
    }

    private func finish() {
        defer { onFinished() }
        let isIdentity = angleDegrees == 0
            && abs(cropRect.minX) < 0.0005 && abs(cropRect.minY) < 0.0005
            && abs(cropRect.width - 1) < 0.0005 && abs(cropRect.height - 1) < 0.0005
        if isIdentity {
            resetCrop(asset)
            return
        }
        asset.editCropAngleDegrees = angleDegrees
        asset.editCropRectX = cropRect.minX
        asset.editCropRectY = cropRect.minY
        asset.editCropRectWidth = cropRect.width
        asset.editCropRectHeight = cropRect.height
    }

    // MARK: - Static geometry helpers

    private static func matchingAspect(ratio: Double, imageSize: CGSize) -> AspectOption? {
        let long = max(ratio, 1 / ratio)
        let photoLong = imageSize.width > 0 && imageSize.height > 0
            ? max(imageSize.width, imageSize.height) / min(imageSize.width, imageSize.height) : 0
        if abs(long - photoLong) / long < 0.005 { return .original }
        return AspectOption.allCases.first { option in
            guard let optionLong = option.longRatio else { return false }
            return abs(long - optionLong) / long < 0.005
        }
    }

    /// Largest `t` in 0...1 for which `isValid(t)` holds, assuming it holds at 0.
    private static func bisect(_ isValid: (CGFloat) -> Bool) -> CGFloat {
        if isValid(1) { return 1 }
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<20 {
            let mid = (lo + hi) / 2
            if isValid(mid) { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Resizes/moves pixel-space `start` by a pixel drag delta. Corners keep the opposite corner
    /// fixed; edges keep the opposite edge fixed (and, when locked, stay centered on the other
    /// axis); `.move` translates. A locked corner drag is projected onto the ratio's diagonal.
    private static func resized(
        _ start: CGRect, handle: Handle, dx: CGFloat, dy: CGFloat, ratio: Double?, minimumSide: CGFloat
    ) -> CGRect {
        if handle == .move { return start.offsetBy(dx: dx, dy: dy) }

        // Proposed size from the dragged edges, never flipping past the opposite side.
        var width = start.width
        var height = start.height
        if handle.isLeft { width = start.width - dx }
        if handle.isRight { width = start.width + dx }
        if handle.isTop { height = start.height - dy }
        if handle.isBottom { height = start.height + dy }

        if let ratio, ratio > 0 {
            let r = CGFloat(ratio)
            if handle.isCorner {
                // Project (width, height) onto the (r, 1) diagonal.
                let t = (width * r + height) / (r * r + 1)
                width = t * r
                height = t
            } else if handle.isLeft || handle.isRight {
                height = width / r
            } else {
                width = height * r
            }
            let minScale = max(minimumSide / width, minimumSide / height, 1)
            if width <= 0 || height <= 0 {
                width = max(minimumSide, minimumSide * r)
                height = width / r
            } else if minScale > 1 {
                width *= minScale
                height *= minScale
            }
        } else {
            width = max(width, minimumSide)
            height = max(height, minimumSide)
        }

        let x: CGFloat
        if handle.isLeft { x = start.maxX - width }
        else if handle.isRight { x = start.minX }
        else { x = start.midX - width / 2 }
        let y: CGFloat
        if handle.isTop { y = start.maxY - height }
        else if handle.isBottom { y = start.minY }
        else { y = start.midY - height / 2 }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Every corner of pixel-space `rect` (centered on the image center, in the rotated frame)
    /// must map, under the inverse rotation, back within the original unrotated photo.
    private static func cornersInsidePhoto(_ rect: CGRect, angleDegrees: Double, originalSize: CGSize) -> Bool {
        let radians = angleDegrees * .pi / 180
        let cosA = cos(-radians), sinA = sin(-radians)
        let halfW = originalSize.width / 2 + 0.5, halfH = originalSize.height / 2 + 0.5
        for corner in [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ] {
            let rx = corner.x * cosA - corner.y * sinA
            let ry = corner.x * sinA + corner.y * cosA
            if abs(rx) > halfW || abs(ry) > halfH { return false }
        }
        return true
    }

    private static func rotatedSize(originalSize: CGSize, angleDegrees: Double) -> CGSize {
        let radians = angleDegrees * .pi / 180
        return CGSize(
            width: originalSize.width * abs(cos(radians)) + originalSize.height * abs(sin(radians)),
            height: originalSize.width * abs(sin(radians)) + originalSize.height * abs(cos(radians))
        )
    }

    private static func aspectFitRect(imageSize: CGSize, in container: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let fittedSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: container.midX - fittedSize.width / 2, y: container.midY - fittedSize.height / 2,
            width: fittedSize.width, height: fittedSize.height
        )
    }

    private static func viewRect(for normalized: CGRect, fitRect: CGRect) -> CGRect {
        CGRect(
            x: fitRect.minX + normalized.minX * fitRect.width, y: fitRect.minY + normalized.minY * fitRect.height,
            width: normalized.width * fitRect.width, height: normalized.height * fitRect.height
        )
    }

    private static func nearestHandle(to location: CGPoint, cropRect: CGRect) -> Handle? {
        let candidates: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: cropRect.minX, y: cropRect.minY)),
            (.topRight, CGPoint(x: cropRect.maxX, y: cropRect.minY)),
            (.bottomRight, CGPoint(x: cropRect.maxX, y: cropRect.maxY)),
            (.bottomLeft, CGPoint(x: cropRect.minX, y: cropRect.maxY)),
            (.top, CGPoint(x: cropRect.midX, y: cropRect.minY)),
            (.right, CGPoint(x: cropRect.maxX, y: cropRect.midY)),
            (.bottom, CGPoint(x: cropRect.midX, y: cropRect.maxY)),
            (.left, CGPoint(x: cropRect.minX, y: cropRect.midY)),
        ]
        // Corners win any tie with an edge midpoint (on a small crop the two sit close together).
        if let corner = candidates.prefix(4).first(where: { hypot(location.x - $0.1.x, location.y - $0.1.y) <= handleHitRadius }) {
            return corner.0
        }
        if let edge = candidates.dropFirst(4).min(by: { hypot(location.x - $0.1.x, location.y - $0.1.y) < hypot(location.x - $1.1.x, location.y - $1.1.y) }),
           hypot(location.x - edge.1.x, location.y - edge.1.y) <= handleHitRadius {
            return edge.0
        }
        // Anywhere along an edge (not just its midpoint) grabs that edge.
        let band: CGFloat = 8
        let withinX = location.x > cropRect.minX && location.x < cropRect.maxX
        let withinY = location.y > cropRect.minY && location.y < cropRect.maxY
        if withinX && abs(location.y - cropRect.minY) <= band { return .top }
        if withinX && abs(location.y - cropRect.maxY) <= band { return .bottom }
        if withinY && abs(location.x - cropRect.minX) <= band { return .left }
        if withinY && abs(location.x - cropRect.maxX) <= band { return .right }
        return cropRect.contains(location) ? .move : nil
    }

    private static func cursor(for handle: Handle?) -> NSCursor {
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return .crosshair
        case .move: return .openHand
        case nil: return .arrow
        }
    }

    private static func gridLineFractions(_ style: GridStyle) -> [CGFloat] {
        switch style {
        case .none, .diagonals: return []
        case .thirds: return [1.0 / 3, 2.0 / 3]
        case .grid: return [0.25, 0.5, 0.75]
        case .goldenRatio: return [1 - 0.618, 0.618]
        }
    }
}
