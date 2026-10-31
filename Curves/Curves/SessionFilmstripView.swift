import SwiftUI
import PhotoCatalog

/// Shared by `CompactPhotoThumbnail` and `FilmstripThumbnail` — same cache/decode path
/// `PhotoThumbnailCell.loadThumbnail` uses, factored out since both need it with different chrome
/// wrapped around it.
private func loadCachedThumbnail(for asset: PhotoAsset) async -> (CGImage?, FileAvailability?) {
    let key = asset.cacheKey
    if let cached = ThumbnailCache.shared.image(for: key) {
        return (cached, nil)
    }
    let url = asset.resolvedURL()
    let quarterTurns = asset.editOrientationQuarterTurns ?? 0
    let (image, failure) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, FileAvailability?) in
        if let image = ThumbnailProvider.thumbnail(for: url, quarterTurns: quarterTurns) { return (image, nil) }
        return (nil, FileAvailability.diagnose(url))
    }.value
    if let image {
        ThumbnailCache.shared.setImage(image, for: key)
    }
    return (image, failure)
}

/// A small, fixed-size square thumbnail — used by `StagesSidebarView`'s "Stack" section, next to a
/// filename in a row. See `FilmstripThumbnail` for the full-width, no-card style
/// `SessionFilmstripView` uses instead.
struct CompactPhotoThumbnail: View {
    let asset: PhotoAsset
    let isCurrent: Bool
    var size: CGFloat = 96

    @State private var thumbnail: CGImage?
    @State private var unavailability: FileAvailability?
    @Environment(ColorSchemeStore.self) private var uiColors

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.15))
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let unavailability {
                Image(systemName: unavailability.symbolName)
                    .foregroundStyle(.secondary)
                    .help(unavailability.shortDescription)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isCurrent ? uiColors.accentColor : .clear, lineWidth: 3)
        )
        .task(id: "\(asset.cacheKey)#\(ThumbnailInvalidationBus.shared.box(for: asset.cacheKey).value)#\(VolumeMountMonitor.shared.generation)") {
            (thumbnail, unavailability) = await loadCachedThumbnail(for: asset)
        }
    }
}

/// One full-width row in `SessionFilmstripView` — no card background, no fixed size, no padding
/// "wrapper" around it: the photo renders edge-to-edge at its own aspect ratio, the way a real
/// contact-sheet filmstrip looks. `Image.aspectRatio(_:contentMode:)` given an explicit ratio (not
/// just a `ContentMode`) is what makes `.frame(maxWidth: .infinity)` alone enough to get the right
/// height — no `GeometryReader` needed to read back an available width.
///
/// Also where photos get culled without leaving the editor: hovering shows a star/pick/reject bar
/// along the bottom (`cullingBar`), the grid's culling keys (0–5, P, R/X, U) act on the hovered
/// photo (`FilmstripHover`), the same actions sit in the right-click menu, and a rejected photo
/// dims the way it does in the grid. Each change writes straight to the asset and its
/// sidecar, same as the grid's keyboard shortcuts (`CullingGridView.handleKeyPress`). The filmstrip
/// list itself isn't rebuilt on a change, so a photo stays put even when it no longer matches an
/// active rating/flag filter — it drops out the next time the list rebuilds, rather than vanishing
/// out from under the cursor mid-cull.
private struct FilmstripThumbnail: View {
    let asset: PhotoAsset
    let isCurrent: Bool
    let stackCount: Int

    @State private var thumbnail: CGImage?
    @State private var unavailability: FileAvailability?
    @State private var isHovering = false
    @Environment(ColorSchemeStore.self) private var uiColors

    /// From the *loaded thumbnail's* own pixel dimensions, not `asset.pixelWidth`/`pixelHeight` —
    /// those are the raw sensor buffer's dimensions and ignore the shot's EXIF orientation, so a
    /// portrait photo from a rotated sensor reports landscape width/height and rendered cropped to
    /// horizontal here. `ThumbnailProvider.thumbnail(for:)` decodes with
    /// `kCGImageSourceCreateThumbnailWithTransform: true`, which *does* apply that rotation, so the
    /// decoded `CGImage`'s own `width`/`height` are already correctly oriented. Square (1:1) until
    /// the thumbnail loads — better an honest, brief placeholder shape than a confidently wrong one.
    private var aspectRatio: CGFloat {
        guard let thumbnail, thumbnail.width > 0, thumbnail.height > 0 else { return 1 }
        return CGFloat(thumbnail.width) / CGFloat(thumbnail.height)
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(aspectRatio, contentMode: .fit)
            } else {
                Color.gray.opacity(0.15)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                if let unavailability {
                    Image(systemName: unavailability.symbolName)
                        .foregroundStyle(.secondary)
                        .help(unavailability.shortDescription)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if asset.flag == .reject {
                Color.black.opacity(0.45)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: 5).stroke(uiColors.accentColor, lineWidth: 3)
            }
        }
        .overlay(alignment: .bottomLeading) { if !isHovering { stackBadge } }
        .overlay(alignment: .topTrailing) { flagBadge }
        .overlay(alignment: .bottom) { cullingBar }
        .onHover { hovering in
            isHovering = hovering
            FilmstripHover.shared.setHovering(asset, hovering)
        }
        .onDisappear { FilmstripHover.shared.setHovering(asset, false) }
        .contextMenu { cullingMenu }
        .task(id: "\(asset.cacheKey)#\(ThumbnailInvalidationBus.shared.box(for: asset.cacheKey).value)#\(VolumeMountMonitor.shared.generation)") {
            (thumbnail, unavailability) = await loadCachedThumbnail(for: asset)
        }
    }

    /// Stars plus pick/reject, along the bottom edge. Always shown while hovering; otherwise only
    /// when there's a rating to show, so an unrated, unflagged strip stays clean. Clicking the star
    /// that's already the rating clears it, matching the grid's toggle-off behavior for flags.
    @ViewBuilder private var cullingBar: some View {
        if isHovering || asset.rating > 0 {
            HStack(spacing: 1) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        setRating(asset.rating == star ? 0 : star)
                    } label: {
                        Image(systemName: star <= asset.rating ? "star.fill" : "star")
                            .font(.system(size: 9))
                            .foregroundStyle(star <= asset.rating ? Color.yellow : Color.white.opacity(0.75))
                            .frame(width: 13, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(asset.rating == star ? "Clear rating" : "Rate \(star) star\(star == 1 ? "" : "s")")
                }
                if isHovering {
                    Spacer(minLength: 2)
                    flagButton(.pick, systemImage: "flag.fill", color: .green, help: "Pick")
                    flagButton(.reject, systemImage: "xmark.circle.fill", color: .red, help: "Reject")
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(maxWidth: isHovering ? .infinity : nil)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            .padding(4)
        }
    }

    private func flagButton(_ flag: FlagState, systemImage: String, color: Color, help: String) -> some View {
        let isOn = asset.flag == flag
        return Button {
            setFlag(isOn ? .none : flag)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 10))
                .foregroundStyle(isOn ? color : Color.white.opacity(0.75))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOn ? "Clear \(help)" : help)
    }

    /// Same badges as the grid's `PhotoThumbnailCell.flagBadge`, hidden while hovering since the
    /// culling bar shows the flag state then.
    @ViewBuilder private var flagBadge: some View {
        if !isHovering {
            switch asset.flag {
            case .pick:
                Image(systemName: "flag.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.green)
                    .padding(3)
                    .background(.thinMaterial, in: Circle())
                    .padding(4)
            case .reject:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.red)
                    .padding(3)
                    .background(.thinMaterial, in: Circle())
                    .padding(4)
            case .none:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var cullingMenu: some View {
        Picker("Rating", selection: Binding(get: { asset.rating }, set: { setRating($0) })) {
            Text("No Rating").tag(0)
            ForEach(1...5, id: \.self) { star in
                Text(String(repeating: "★", count: star)).tag(star)
            }
        }
        Divider()
        Button(asset.flag == .pick ? "Unpick" : "Pick") { setFlag(asset.flag == .pick ? .none : .pick) }
        Button(asset.flag == .reject ? "Unreject" : "Reject") { setFlag(asset.flag == .reject ? .none : .reject) }
        Button(asset.isFavorite ? "Remove from Favorites" : "Favorite") {
            asset.isFavorite.toggle()
            persistSidecars(for: asset)
        }
    }

    private func setRating(_ rating: Int) {
        asset.rating = rating
        persistSidecars(for: asset)
    }

    private func setFlag(_ flag: FlagState) {
        asset.flag = flag
        persistSidecars(for: asset)
    }

    /// Draws only for a collapsed-stack entry (`stackCount > 1`) — same "square.stack + count"
    /// treatment `PhotoThumbnailCell.stackBadgeView` uses for a stack cover in the main grid.
    @ViewBuilder private var stackBadge: some View {
        if stackCount > 1 {
            HStack(spacing: 2) {
                Image(systemName: "square.stack.fill")
                Text("\(stackCount)")
            }
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.thinMaterial, in: Capsule())
            .padding(4)
        }
    }
}

/// Vertical filmstrip of the same photos the grid was showing (scene/session scope, filters, and
/// sort all carried over) — lets you jump between photos without leaving the editor. A distinct
/// panel from `StagesSidebarView`'s "Stack" section: this one is about *which* photo is open; that
/// one is about a single photo's own edit stack.
///
/// `ContentView` constructs this as a sibling of `EditorView`, not as a child of it, specifically so
/// this view's own identity — and its `ScrollView`'s scroll position — survives switching photos.
/// `EditorView` carries `.id(editingAsset.id)` to force a fresh copy of *itself* (and its per-photo
/// `@State`: render coordinator, undo history, selected stage) on every switch; this view has no
/// such per-photo state to reset, so keeping it outside that `.id()` boundary means clicking a
/// thumbnail here only updates its `asset`/`onSelectAsset` values in place instead of tearing down
/// and rebuilding the whole panel — which is also what previously reset its scroll position to the
/// top on every single click.
struct SessionFilmstripView: View, Equatable {
    let asset: PhotoAsset
    /// Read only for `filmstripItems` — the grid's own scope/filters/sort, precomputed in
    /// `DetailStore.rebuildFilmstripItems`, so the filmstrip always matches what the grid showed.
    /// A plain `let` (not `@Bindable`) since nothing here writes to it; as its own `View` type,
    /// reading `store`'s properties still scopes Observation invalidation to just this view, not
    /// `ContentView`'s.
    let store: DetailStore
    var onSelectAsset: (PhotoAsset) -> Void
    @Environment(ColorSchemeStore.self) private var uiColors

    /// Same reasoning as `EditorView.==` — `onSelectAsset` is always `ContentView.openEditor`.
    /// `store`'s list changes still re-render this view through Observation, independently of this.
    nonisolated static func == (lhs: SessionFilmstripView, rhs: SessionFilmstripView) -> Bool {
        lhs.asset.persistentModelID == rhs.asset.persistentModelID && lhs.store === rhs.store
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Session")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.filmstripItems) { item in
                        FilmstripThumbnail(asset: item.photo, isCurrent: item.photo.id == asset.id, stackCount: item.stackCount)
                            .id(item.photo.id)
                            .onTapGesture { onSelectAsset(item.photo) }
                    }
                }
                .padding(12)
            }
        }
        .frame(minWidth: 130, idealWidth: 150, maxWidth: 200)
        .background(uiColors.sidebarBackground)
    }
}
