import AppKit
import Observation
import PhotoCatalog
import SwiftUI

/// The session grid's scrolling surface — AppKit's `NSCollectionView`, wrapped for SwiftUI, in
/// place of a `ScrollView { LazyVGrid }`. `CullingGridView` keeps owning everything about *what*
/// the grid shows and how it reacts (selection, keys, stacks, scene borders); this type only owns
/// laying cells out, recycling them, and hover.
///
/// Why AppKit: profiling the SwiftUI grid while scrolling showed under 1% of main-thread time in
/// the app's own code and the rest inside SwiftUI — laying out every visible cell on every scroll
/// frame (~30%), hit-testing the whole grid's view tree on each scroll step (~15%), per-cell hover
/// tracking areas (~13%), and creating per-cell AppKit backing views (~14%). All of it scaled with
/// how many cells fit on screen, which is why a 3-wide grid scrolled fine and a 10+-wide one
/// didn't. `NSCollectionView` keeps only on-screen items alive and reuses them, AppKit hit-tests
/// by frame before any SwiftUI tree is consulted, and hover comes from one tracking area for the
/// whole grid (`GridCollectionView`) passed down as `PhotoThumbnailCell.externalHover`.
///
/// Each item is an `NSHostingView` around a `GridCellHost`, which reads a per-item `GridCellModel`.
/// Reconfiguring an item (on reuse, selection change, hover) just assigns a new
/// `PhotoThumbnailCell` value to its model; the cell is `Equatable`, so an unchanged cell skips its
/// body entirely.
struct PhotoCollectionGrid: NSViewRepresentable {
    let items: [DisplayItem]
    let columnCount: Int
    let spacing: CGFloat
    let backgroundColor: Color
    /// Scrolls the item with this asset id into view whenever a *new* request arrives — see
    /// `ScrollRequest`.
    let scrollRequest: ScrollRequest?
    /// Builds the cell for `items[index]`; `isHovered` comes from this grid's own hover tracking.
    let makeCell: (_ item: DisplayItem, _ index: Int, _ isHovered: Bool) -> PhotoThumbnailCell
    let onTap: (DisplayItem) -> Void

    /// `token` makes every request distinct, so asking for the same photo twice (after the user
    /// scrolled it away) still scrolls.
    struct ScrollRequest: Equatable {
        let assetID: UUID
        let token = UUID()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = GridFlowLayout()
        layout.columnCount = columnCount
        layout.spacing = spacing

        let collectionView = GridCollectionView()
        collectionView.autoresizingMask = [.width]
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = false
        collectionView.dataSource = context.coordinator
        collectionView.register(PhotoGridItem.self, forItemWithIdentifier: PhotoGridItem.identifier)
        collectionView.backgroundColors = [NSColor(backgroundColor)]
        collectionView.onHoverChange = { [weak coordinator = context.coordinator] index in
            coordinator?.setHovered(index)
        }

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(backgroundColor)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipViewDidScroll(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )

        context.coordinator.collectionView = collectionView
        context.coordinator.apply(self, force: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(self, force: false)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource {
        var parent: PhotoCollectionGrid
        weak var collectionView: GridCollectionView?
        private var itemIDs: [String] = []
        private var hoveredIndex: Int?
        private var lastScrollToken: UUID?

        init(parent: PhotoCollectionGrid) {
            self.parent = parent
        }

        func apply(_ newParent: PhotoCollectionGrid, force: Bool) {
            parent = newParent
            guard let collectionView, let layout = collectionView.collectionViewLayout as? GridFlowLayout else { return }

            if layout.columnCount != newParent.columnCount || layout.spacing != newParent.spacing {
                layout.columnCount = newParent.columnCount
                layout.spacing = newParent.spacing
                layout.invalidateLayout()
            }
            let background = NSColor(newParent.backgroundColor)
            if collectionView.backgroundColors.first != background {
                collectionView.backgroundColors = [background]
                collectionView.enclosingScrollView?.backgroundColor = background
            }

            let newIDs = newParent.items.map(\.id)
            if force || newIDs != itemIDs {
                itemIDs = newIDs
                hoveredIndex = nil
                collectionView.reloadData()
            } else {
                // Same items — only what they show changed (selection, most often). Reconfigure
                // the visible ones in place; unchanged cells compare equal and skip their body.
                reconfigureVisibleItems()
            }

            if let request = newParent.scrollRequest, request.token != lastScrollToken {
                lastScrollToken = request.token
                scroll(toAssetID: request.assetID)
            }
        }

        private func reconfigureVisibleItems() {
            guard let collectionView else { return }
            for indexPath in collectionView.indexPathsForVisibleItems() {
                if let item = collectionView.item(at: indexPath) as? PhotoGridItem {
                    configure(item, at: indexPath.item)
                }
            }
        }

        private func configure(_ item: PhotoGridItem, at index: Int) {
            guard parent.items.indices.contains(index) else { return }
            let displayItem = parent.items[index]
            item.model.cell = parent.makeCell(displayItem, index, hoveredIndex == index)
            let onTap = parent.onTap
            item.model.onTap = { onTap(displayItem) }
        }

        func setHovered(_ index: Int?) {
            guard index != hoveredIndex else { return }
            let previous = hoveredIndex
            hoveredIndex = index
            for changed in [previous, index].compactMap({ $0 }) {
                if let item = collectionView?.item(at: IndexPath(item: changed, section: 0)) as? PhotoGridItem {
                    configure(item, at: changed)
                }
            }
        }

        /// Scrolling moves cells under a stationary pointer without any mouse-moved event, so
        /// re-resolve which cell is hovered from the pointer's current location.
        @objc func clipViewDidScroll(_ notification: Notification) {
            guard let collectionView, let window = collectionView.window else { return }
            let point = collectionView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let isInside = collectionView.enclosingScrollView.map {
                $0.contentView.convert($0.contentView.bounds, to: collectionView).contains(point)
            } ?? false
            setHovered(isInside ? collectionView.indexPathForItem(at: point)?.item : nil)
        }

        /// Scrolls just far enough to bring the item fully into view — arrow-key navigation
        /// stepping off the visible area, the only caller.
        private func scroll(toAssetID assetID: UUID) {
            guard let collectionView,
                  let index = parent.items.firstIndex(where: { $0.clickableAssetID == assetID }) else { return }
            let indexPath = IndexPath(item: index, section: 0)
            if let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame,
               collectionView.visibleRect.contains(frame) { return }
            // `.nearestHorizontalEdge` = whichever of the top/bottom edges is closer.
            collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
        }

        // MARK: NSCollectionViewDataSource

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.items.count
        }

        func collectionView(
            _ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: PhotoGridItem.identifier, for: indexPath)
            if let item = item as? PhotoGridItem {
                configure(item, at: indexPath.item)
            }
            return item
        }
    }
}

extension DisplayItem {
    /// The asset a click on this cell selects — the cover for a collapsed stack.
    var clickableAssetID: UUID {
        switch self {
        case .single(let asset): asset.id
        case .stackCover(_, let cover, _): cover.id
        case .stackMember(let asset, _, _): asset.id
        }
    }
}

// MARK: - Layout

/// Fixed column count (`DetailStore.gridColumnSteps`), item width derived from the available
/// width, height from the cell's 4:3 photo area plus its stars/filename caption.
final class GridFlowLayout: NSCollectionViewFlowLayout {
    var columnCount = 8
    var spacing: CGFloat = 12
    /// `PhotoThumbnailCell`'s rows below the 4:3 photo: 6pt + stars + 6pt + filename.
    static let captionHeight: CGFloat = 40

    override func prepare() {
        if let collectionView {
            let width = collectionView.enclosingScrollView?.contentView.bounds.width ?? collectionView.bounds.width
            let columns = CGFloat(max(columnCount, 1))
            let itemWidth = max(20, floor((width - spacing * (columns + 1)) / columns))
            itemSize = NSSize(width: itemWidth, height: (itemWidth * 3 / 4 + Self.captionHeight).rounded())
            minimumInteritemSpacing = spacing
            minimumLineSpacing = spacing
            sectionInset = NSEdgeInsets(top: spacing, left: spacing, bottom: spacing, right: spacing)
        }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        guard let collectionView else { return false }
        return newBounds.width != collectionView.bounds.width
    }
}

// MARK: - Collection view + items

/// Never takes first responder — keyboard handling stays on `CullingGridView`'s SwiftUI
/// `.onKeyPress`, and AppKit's own arrow-key item selection would fight it. Owns the grid's single
/// hover tracking area (see `PhotoCollectionGrid`'s doc comment).
final class GridCollectionView: NSCollectionView {
    var onHoverChange: ((Int?) -> Void)?
    private var hoverArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        onHoverChange?(indexPathForItem(at: point)?.item)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChange?(nil)
    }
}

/// The SwiftUI state behind one reusable grid item.
@MainActor
@Observable
final class GridCellModel {
    var cell: PhotoThumbnailCell?
    @ObservationIgnored var onTap: () -> Void = {}
}

/// Root view of each item's `NSHostingView`. Deliberately no `.id(asset.id)` on the cell: that
/// would rebuild its whole SwiftUI graph every time a recycled item shows a different photo. The
/// cell itself keeps a stale thumbnail from showing instead (`PhotoThumbnailCell.loadedPath`).
struct GridCellHost: View {
    let model: GridCellModel

    var body: some View {
        if let cell = model.cell {
            cell
                .equatable()
                .contentShape(Rectangle())
                .onTapGesture { model.onTap() }
        }
    }
}

final class PhotoGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("PhotoGridItem")
    let model = GridCellModel()

    override func loadView() {
        let host = NSHostingView(rootView: GridCellHost(model: model))
        // Sized by the collection view's layout, never by its SwiftUI content.
        host.sizingOptions = []
        view = host
    }
}
