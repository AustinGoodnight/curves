import SwiftUI
import PhotoCatalog

enum StackBadge: Equatable {
    case collapsed(count: Int)
    case expandedMember(position: Int, total: Int)
}

/// A stable, distinguishable-at-a-glance color per scene without needing a stored/user-picked
/// color field — picked deterministically from `scene.id`'s raw bytes, not `UUID.hashValue`:
/// Swift's `Hashable` uses a per-process-random seed by design, so `hashValue` for the same
/// `UUID` differs across launches and would make a scene's color flicker between app restarts.
/// Summing the persisted UUID's own bytes instead gives the same index every time. A free
/// function rather than a `PhotoThumbnailCell` method since `CullingGridView` needs it too, to
/// build the `SceneBorderInfo` it passes down.
func sceneBorderColor(for scene: PhotoScene) -> Color {
    let palette: [Color] = [.red, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple, .pink, .brown]
    let bytes = scene.id.uuid
    let sum = withUnsafeBytes(of: bytes) { raw in raw.reduce(0) { $0 + Int($1) } }
    return palette[sum % palette.count]
}

/// A scene's photo gets a colored mat behind it (see `PhotoThumbnailCell.body`/`SceneMatShape`)
/// plus, on one cell per group, a name label on top. `CullingGridView` computes this per cell —
/// only it knows a cell's scene and its neighbors — `PhotoThumbnailCell` just draws whatever it's
/// told.
struct SceneBorderInfo: Equatable {
    /// How `SceneMatShape` should draw one corner of a cell's mat, decided from that corner's two
    /// adjacent edges and its diagonal neighbor (all same-scene checks, computed in
    /// `CullingGridView.sceneBorderInfo`):
    /// - `.convex`: neither adjacent edge continues into a same-scene neighbor — a true outer
    ///   corner of the group, rounded outward like an ordinary rounded rect corner.
    /// - `.concave`: *both* adjacent edges continue, but the diagonal neighbor is a *different*
    ///   scene (or none) — an inner corner where an irregular block bends, rounded *inward* instead
    ///   (a "liquid" notch) so the joint between the two arms reads as one smoothly-flowing shape
    ///   rather than a sharp reflex angle.
    /// - `.square`: everything else — either exactly one adjacent edge continues (a corner sitting
    ///   midway along an otherwise-straight run), or both do and the diagonal neighbor also matches
    ///   (a corner fully interior to a solid block, needing no visual treatment at all).
    enum CornerKind {
        case convex
        case concave
        case square
    }

    var color: Color
    /// Non-nil only on the group's top-right corner cell (see `CullingGridView.sceneBorderInfo`)
    /// — shown once per group, not once per photo.
    var name: String?
    var topLeading: CornerKind
    var topTrailing: CornerKind
    var bottomLeading: CornerKind
    var bottomTrailing: CornerKind
    /// Whether each edge borders a same-scene neighbor — `PhotoThumbnailCell` extends the mat by
    /// half `CullingGridView`'s inter-cell spacing into the gutter on any `true` edge (matching the
    /// old wrapping-outline's own gutter-extension trick) so two adjacent cells' mats meet exactly
    /// in the middle with no visible gap.
    var topMerged: Bool
    var bottomMerged: Bool
    var leadingMerged: Bool
    var trailingMerged: Bool
}

/// The filled shape `PhotoThumbnailCell`'s scene mat is drawn with — a `RoundedRectangle` with each
/// of its 4 corners independently convex, concave, or square (see `SceneBorderInfo.CornerKind`).
/// Traces the rect clockwise (top edge → top-trailing corner → trailing edge → …), building each
/// corner from its own two tangent points (`r` in from the true corner along each adjacent edge)
/// plus, for `.concave`, the true corner point itself: a convex corner arcs around a center inset
/// by `r` from both edges (the usual rounded-rect construction); a concave corner arcs around a
/// center placed *at the true corner* instead, tracing the same two tangent points but curving the
/// other way, which is what carves the inward notch.
private struct SceneMatShape: Shape {
    var topLeading: SceneBorderInfo.CornerKind
    var topTrailing: SceneBorderInfo.CornerKind
    var bottomLeading: SceneBorderInfo.CornerKind
    var bottomTrailing: SceneBorderInfo.CornerKind
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, min(rect.width, rect.height) / 2)
        let minX = rect.minX, minY = rect.minY, maxX = rect.maxX, maxY = rect.maxY

        let tlCorner = CGPoint(x: minX, y: minY)
        let tlOnTop = CGPoint(x: minX + r, y: minY)
        let tlOnLeading = CGPoint(x: minX, y: minY + r)

        let trCorner = CGPoint(x: maxX, y: minY)
        let trOnTop = CGPoint(x: maxX - r, y: minY)
        let trOnTrailing = CGPoint(x: maxX, y: minY + r)

        let brCorner = CGPoint(x: maxX, y: maxY)
        let brOnTrailing = CGPoint(x: maxX, y: maxY - r)
        let brOnBottom = CGPoint(x: maxX - r, y: maxY)

        let blCorner = CGPoint(x: minX, y: maxY)
        let blOnBottom = CGPoint(x: minX + r, y: maxY)
        let blOnLeading = CGPoint(x: minX, y: maxY - r)

        var path = Path()
        path.move(to: topLeading == .square ? tlCorner : tlOnTop)

        path.addLine(to: topTrailing == .square ? trCorner : trOnTop)
        addCorner(&path, topTrailing, corner: trCorner, from: trOnTop, to: trOnTrailing, insetCenter: CGPoint(x: maxX - r, y: minY + r))

        path.addLine(to: bottomTrailing == .square ? brCorner : brOnTrailing)
        addCorner(&path, bottomTrailing, corner: brCorner, from: brOnTrailing, to: brOnBottom, insetCenter: CGPoint(x: maxX - r, y: maxY - r))

        path.addLine(to: bottomLeading == .square ? blCorner : blOnBottom)
        addCorner(&path, bottomLeading, corner: blCorner, from: blOnBottom, to: blOnLeading, insetCenter: CGPoint(x: minX + r, y: maxY - r))

        path.addLine(to: topLeading == .square ? tlCorner : tlOnLeading)
        addCorner(&path, topLeading, corner: tlCorner, from: tlOnLeading, to: tlOnTop, insetCenter: CGPoint(x: minX + r, y: minY + r))

        path.closeSubpath()
        return path
    }

    private func addCorner(
        _ path: inout Path, _ kind: SceneBorderInfo.CornerKind, corner: CGPoint, from: CGPoint, to: CGPoint,
        insetCenter: CGPoint
    ) {
        switch kind {
        case .square:
            break
        case .convex:
            path.addArc(
                center: insetCenter, radius: radius,
                startAngle: angle(from: insetCenter, to: from), endAngle: angle(from: insetCenter, to: to),
                clockwise: false
            )
        case .concave:
            path.addArc(
                center: corner, radius: radius,
                startAngle: angle(from: corner, to: from), endAngle: angle(from: corner, to: to),
                clockwise: true
            )
        }
    }

    private func angle(from center: CGPoint, to point: CGPoint) -> Angle {
        .radians(Double(atan2(point.y - center.y, point.x - center.x)))
    }
}

struct PhotoThumbnailCell: View, Equatable {
    @Bindable var asset: PhotoAsset
    let isSelected: Bool
    var stackBadge: StackBadge? = nil
    var onToggleStack: (() -> Void)? = nil
    var sceneBorder: SceneBorderInfo? = nil
    var onOpenEditor: (() -> Void)? = nil
    /// Hover supplied by the container instead of tracked by this cell — `PhotoCollectionGrid`
    /// passes one, from a single tracking area over the whole grid, so the grid doesn't pay for a
    /// tracking area per visible cell (profiled at ~13% of scroll time). `nil` keeps the cell's own
    /// `.onHover`, for any other host.
    var externalHover: Bool? = nil
    /// How the photo sits in its cell — see `GridCellStyle`.
    var style: GridCellStyle = .floating

    @State private var thumbnail: CGImage?
    /// Which photo `thumbnail`/`unavailability` belong to. A grid item is reused for different
    /// photos (`PhotoCollectionGrid`), keeping this view's state, so anything loaded for the
    /// previous photo must never be shown for the new one — tracking it here, rather than resetting
    /// all state with `.id(asset.id)`, lets a reused cell keep its SwiftUI graph and just update
    /// values (rebuilding the graph on every reuse was a large share of scroll time).
    @State private var loadedPath: String?
    /// Set when the thumbnail load failed — replaces the spinner, which would otherwise spin
    /// forever for a file that's never coming (e.g. its external drive is unplugged).
    @State private var unavailability: FileAvailability?
    @State private var isHovering = false

    /// Compares everything that changes what this cell draws *from its parent* and ignores the two
    /// closures, which `CullingGridView` rebuilds on every pass. Without this (and `.equatable()`
    /// at the call sites), every click or arrow key re-ran the body of every live cell — ~290 of
    /// them, measured at 210–430ms per selection change — because a fresh closure always reads as
    /// changed. The asset's own rating/flag/etc. still update the cell through Observation, which
    /// doesn't go through this comparison at all.
    nonisolated static func == (lhs: PhotoThumbnailCell, rhs: PhotoThumbnailCell) -> Bool {
        lhs.asset.persistentModelID == rhs.asset.persistentModelID
            && lhs.isSelected == rhs.isSelected
            && lhs.stackBadge == rhs.stackBadge
            && lhs.sceneBorder == rhs.sceneBorder
            && (lhs.onToggleStack == nil) == (rhs.onToggleStack == nil)
            && (lhs.onOpenEditor == nil) == (rhs.onOpenEditor == nil)
            && lhs.externalHover == rhs.externalHover
            && lhs.style == rhs.style
    }

    private var showsHover: Bool { externalHover ?? isHovering }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                // The scene's color as a mat *behind* the photo — not a stroke on top of it or a
                // badge floating over a corner. The photo (below) insets a few pt from this shape's
                // own edges, so the color shows as a uniform margin all the way around it, like a
                // mat behind a framed print. Extended into the gutter on any merged edge (see
                // `SceneBorderInfo.topMerged`'s doc comment) so a same-scene neighbor's own mat
                // meets this one with no gap — `SceneMatShape`'s per-corner convex/concave/square
                // treatment is what then makes that joined shape read as one smooth, "liquid" region
                // instead of a grid of separate square swatches. Dimmed via opacity, not a manually-
                // desaturated color — the palette in `sceneBorderColor(for:)` is picked at full
                // saturation so it still reads clearly at the name label's small pill size (see
                // below), which stays at full opacity.
                if let sceneBorder {
                    SceneMatShape(
                        topLeading: sceneBorder.topLeading, topTrailing: sceneBorder.topTrailing,
                        bottomLeading: sceneBorder.bottomLeading, bottomTrailing: sceneBorder.bottomTrailing,
                        radius: 8
                    )
                    .fill(sceneBorder.color.opacity(0.45))
                    .padding(EdgeInsets(
                        top: sceneBorder.topMerged ? -6 : 0,
                        leading: sceneBorder.leadingMerged ? -6 : 0,
                        bottom: sceneBorder.bottomMerged ? -6 : 0,
                        trailing: sceneBorder.trailingMerged ? -6 : 0
                    ))
                }
                photoArea
                    .padding(sceneBorder == nil ? 0 : 5)
            }
            .frame(maxWidth: .infinity)
            // 4:3 rather than a bare `.frame(height:)` constant — a fixed height was completely
            // decoupled from the actual (flexible, grid-zoom-driven) column width, which at wide
            // zoom-out steps or wide windows made cells absurdly wide-and-short (measured ~2.1:1 at
            // the default zoom level) and pillarboxed every portrait photo almost down to a sliver.
            // `.aspectRatio` derives height from whatever width the `LazyVGrid` column actually
            // resolves to, so the ratio holds regardless of window size or `DetailStore.gridColumnCount`
            // — no need to duplicate the grid's own column math here the way the old per-columnCount
            // height formula did.
            .aspectRatio(4 / 3, contentMode: .fit)
            // Hugging styles put the outline and badges on the photo itself (`huggedPhoto`);
            // the rest put them on the fixed 4:3 cell.
            .modifier(CellDecorations(isEnabled: !style.hugsPhoto, cornerRadius: 6, decorate: decorate))
            .overlay(alignment: .topLeading) { sceneNameLabel }
            .modifier(OwnHoverTracking(isEnabled: externalHover == nil) { isHovering = $0 })

            // One `Text` of five glyphs rather than five `Image` views in a `ForEach` — cheaper
            // for every cell to lay out, which adds up across a screen of them while scrolling.
            (Text(asset.isFavorite ? "\u{2665} " : "").foregroundStyle(.pink)
                + Text(String(repeating: "\u{2605}", count: asset.rating)).foregroundStyle(.yellow)
                + Text(String(repeating: "\u{2606}", count: 5 - asset.rating)).foregroundStyle(.secondary))
                .font(.caption2)

            Text(asset.copyLabel.map { "\(asset.fileName) · \($0)" } ?? asset.fileName)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
        }
        .task(id: "\(asset.cacheKey)#\(ThumbnailInvalidationBus.shared.box(for: asset.cacheKey).value)#\(VolumeMountMonitor.shared.generation)") {
            await loadThumbnail()
        }
    }


    // MARK: - Cell styles

    @ViewBuilder private var photoArea: some View {
        if style.hugsPhoto, let thumbnail = displayedThumbnail {
            // `Color.clear` takes the cell's full 4:3 box; the photo inside sizes itself to fit it
            // at its own aspect ratio, so the outline/mat hug the photo with no GeometryReader.
            Color.clear.overlay { huggedPhoto(thumbnail) }
        } else {
            boxedPhoto
        }
    }

    /// Floating/Print: the photo at its own aspect ratio, decorated on its own frame.
    @ViewBuilder private func huggedPhoto(_ thumbnail: CGImage) -> some View {
        let photo = Image(decorative: thumbnail, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .overlay { if asset.flag == .reject { Color.black.opacity(0.35) } }
        if style == .print {
            photo
                .clipShape(RoundedRectangle(cornerRadius: 1.5))
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.10)))
                .modifier(CellDecorations(isEnabled: true, cornerRadius: 4, decorate: decorate))
        } else {
            photo
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .modifier(CellDecorations(isEnabled: true, cornerRadius: 4, decorate: decorate))
        }
    }

    /// Every other style: the photo inside the fixed 4:3 box, over `boxBackground`.
    private var boxedPhoto: some View {
        ZStack {
            boxBackground
            if let thumbnail = displayedThumbnail {
                // In a `Color.clear` overlay so `.fill` crops to the box instead of growing it.
                Color.clear.overlay {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: style == .squareCrop ? .fill : .fit)
                }
                .clipped()
            } else if let unavailability, loadedPath == asset.cacheKey {
                VStack(spacing: 4) {
                    Image(systemName: unavailability.symbolName)
                        .font(.title3)
                    Text(unavailability.shortDescription)
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
                .help(unavailabilityHelp(unavailability))
            } else {
                // A plain placeholder, not a `ProgressView`: each spinner is a real
                // AppKit view (`NSProgressIndicator`), and every cell scrolling into view
                // before its thumbnail lands created one — profiled as a large share of
                // scroll time, scaling with how many cells fit on screen.
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
            if asset.flag == .reject {
                Color.black.opacity(0.35)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private var boxBackground: some View {
        switch style {
        case .hoverBox:
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.thumbnailMatBackground)
                .opacity(showsHover || isSelected ? 1 : 0)
        case .ambient:
            if let ambient = AmbientColorCache.image(for: asset.cacheKey, from: displayedThumbnail) {
                // A ~16px copy of the photo stretched over the box — upscaling smooths it into a
                // soft wash of the photo's own colors, for the price of one tiny bitmap per photo
                // (no per-cell blur pass).
                Color.clear.overlay {
                    Image(decorative: ambient, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }
                .clipped()
                .overlay(Color.black.opacity(0.45))
            } else {
                Color.thumbnailMatBackground
            }
        case .floating, .print:
            // Only reached while the thumbnail is still loading (or unavailable).
            RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04))
        case .letterbox, .squareCrop:
            RoundedRectangle(cornerRadius: 6).fill(Color.thumbnailMatBackground)
        }
    }

    /// Selection outline and badges, applied to whichever frame the style decorates.
    private func decorate(_ content: AnyView, cornerRadius: CGFloat) -> AnyView {
        AnyView(
            content
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(isSelected ? Color.white : .clear, lineWidth: 3)
                )
                .overlay(alignment: .topTrailing) { flagBadge }
                .overlay(alignment: .topLeading) { colorDot }
                .overlay(alignment: .bottomLeading) { stackBadgeView }
                .overlay(alignment: .topTrailing) { editButton }
        )
    }

    /// Flat translucent fill behind the flag/stack badges — deliberately not `.thinMaterial`: a
    /// material is backed by a real AppKit `NSVisualEffectView`, one per badge, created as each
    /// cell scrolls in. Profiling showed per-cell AppKit views like that as a big share of scroll
    /// cost in a grid with many cells on screen; a plain fill reads the same over a photo.
    private static let badgeFill = Color.black.opacity(0.55)

    @ViewBuilder private var flagBadge: some View {
        switch asset.flag {
        case .pick:
            Image(systemName: "flag.fill")
                .foregroundStyle(.green)
                .padding(4)
                .background(Self.badgeFill, in: Circle())
                .padding(4)
        case .reject:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
                .padding(4)
                .background(Self.badgeFill, in: Circle())
                .padding(4)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder private var colorDot: some View {
        if asset.colorLabel != .none {
            Circle()
                .fill(color(for: asset.colorLabel))
                .frame(width: 10, height: 10)
                .padding(6)
        }
    }

    @ViewBuilder private var stackBadgeView: some View {
        switch stackBadge {
        case .collapsed(let count):
            Button(action: { onToggleStack?() }) {
                HStack(spacing: 3) {
                    Image(systemName: "square.stack")
                    Text("\(count)")
                }
            }
            .buttonStyle(.plain)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Self.badgeFill, in: Capsule())
            .padding(4)
        case .expandedMember(let position, let total):
            HStack(spacing: 3) {
                if position == 1 {
                    Button(action: { onToggleStack?() }) {
                        Image(systemName: "chevron.down.square.fill")
                    }
                    .buttonStyle(.plain)
                }
                Text("\(position)/\(total)")
            }
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Self.badgeFill, in: Capsule())
            .padding(4)
        case nil:
            EmptyView()
        }
    }

    private func color(for label: ColorLabel) -> Color {
        switch label {
        case .none: return .clear
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }

    /// The scene's name, shown once per group (see `SceneBorderInfo.name`) — a filled pill in the
    /// scene's own color, sitting *on top* of the photo (unlike the dimmed mat behind it, so the
    /// pill itself stays at full opacity/legible regardless of what's under it). Top-leading, not
    /// top-trailing — that corner's shared with `editButton`/`flagBadge` instead. Offset below
    /// `colorDot`'s own top-leading spot (a filled circle roughly 22pt tall including its padding)
    /// rather than sharing the exact corner, so the rare case of a color-labeled photo also being a
    /// group's label-holder doesn't overlap the two.
    @ViewBuilder private var sceneNameLabel: some View {
        if let name = sceneBorder?.name {
            Text(name)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(sceneBorder?.color ?? .clear, in: Capsule())
                .padding(.top, 26)
                .padding(.leading, 6)
        }
    }

    /// Opening a photo is this hover-revealed button, never the cell's own click — see
    /// `CullingGridView.cell(for:at:)`'s doc comment for why a click only ever selects now.
    /// Pinned to the top-right corner alongside `flagBadge` (also top-trailing) — offset further
    /// right when a flag badge is actually showing so the two don't overlap.
    @ViewBuilder private var editButton: some View {
        if showsHover, let onOpenEditor {
            Button(action: onOpenEditor) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .padding(.trailing, asset.flag == .none ? 4 : 34)
        }
    }

    /// This photo's loaded thumbnail, or — before `loadThumbnail()` has run for it — whatever
    /// `ThumbnailCache` already holds, read synchronously, so a cached photo draws in the cell's
    /// first pass instead of a placeholder pass followed by a second one once the task lands.
    private var displayedThumbnail: CGImage? {
        if let thumbnail, loadedPath == asset.cacheKey { return thumbnail }
        return ThumbnailCache.shared.image(for: asset.cacheKey)
    }

    private func loadThumbnail() async {
        let key = asset.cacheKey
        if let cached = ThumbnailCache.shared.image(for: key) {
            thumbnail = cached
            unavailability = nil
            loadedPath = key
            return
        }
        let url = asset.resolvedURL()
        let (image, failure) = await Self.decodeThumbnail(url, quarterTurns: asset.editOrientationQuarterTurns ?? 0)
        if let image {
            ThumbnailCache.shared.setImage(image, for: key)
        }
        // Cancelled = this cell already scrolled away or was reused for another photo; the image is
        // still cached for next time, but this view no longer wants it.
        guard !Task.isCancelled, key == asset.cacheKey else { return }
        thumbnail = image
        unavailability = failure
        loadedPath = key
    }

    /// Runs off the main actor as part of the calling `.task` — not a detached task — so it inherits
    /// that task's cancellation: a fast scroll past hundreds of photos skips the decodes for every
    /// cell that's already gone by the time its turn comes, instead of decoding all of them anyway.
    private nonisolated static func decodeThumbnail(_ url: URL, quarterTurns: Int) async -> (CGImage?, FileAvailability?) {
        guard !Task.isCancelled else { return (nil, nil) }
        if let image = ThumbnailProvider.thumbnail(for: url, quarterTurns: quarterTurns) { return (image, nil) }
        return (nil, FileAvailability.diagnose(url))
    }

    private func unavailabilityHelp(_ availability: FileAvailability) -> String {
        switch availability {
        case .volumeDisconnected(let name): "“\(name)” isn’t connected. Plug it back in to load \(asset.fileName)."
        case .missing: "\(asset.fileName) isn’t at \(asset.filePath) anymore."
        case .unreadable: "\(asset.fileName) couldn’t be decoded."
        }
    }
}

/// `.onHover` only when the cell tracks hover itself — see `PhotoThumbnailCell.externalHover`.
/// Leaving the modifier off entirely (not just ignoring its callback) is what skips the per-cell
/// tracking area.
private struct OwnHoverTracking: ViewModifier {
    let isEnabled: Bool
    let onHover: (Bool) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.onHover(perform: onHover)
        } else {
            content
        }
    }
}

/// Applies `PhotoThumbnailCell`'s selection outline and badges when enabled — the cell's 4:3 box
/// gets them for boxed styles, the photo's own frame for hugging ones.
private struct CellDecorations: ViewModifier {
    let isEnabled: Bool
    let cornerRadius: CGFloat
    let decorate: (AnyView, CGFloat) -> AnyView

    func body(content: Content) -> some View {
        if isEnabled {
            decorate(AnyView(content), cornerRadius)
        } else {
            content
        }
    }
}

/// Tiny (16px-wide) copies of thumbnails for `GridCellStyle.ambient`, built once per photo on first
/// draw. Main-actor only, like every cell that reads it.
@MainActor
enum AmbientColorCache {
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 5000
        return cache
    }()

    static func image(for path: String, from thumbnail: CGImage?) -> CGImage? {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        guard let thumbnail, thumbnail.width > 0, thumbnail.height > 0 else { return nil }
        let width = 16
        let height = max(1, Int((Double(thumbnail.height) / Double(thumbnail.width) * 16).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let tiny = context.makeImage() else { return nil }
        cache.setObject(tiny, forKey: path as NSString)
        return tiny
    }
}
