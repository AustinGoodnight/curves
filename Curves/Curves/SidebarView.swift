import SwiftUI
import AppKit
import PhotoCatalog

/// The library-wide views at the top of the sidebar (Apple Photos' "Library / Recently Saved"
/// equivalents). Selecting one clears the session/scene selection — the grid shows the whole
/// library through this filter instead (see `DetailStore.refreshFilteredAssets`).
enum LibraryCollection: String, CaseIterable, Identifiable {
    // Declared in tile reading order (two columns).
    case allPhotos
    case favorites
    case picks
    case recentlyImported
    case recentlyEdited
    case rejected

    var id: Self { self }

    var title: String {
        switch self {
        case .allPhotos: return "All Photos"
        case .favorites: return "Favorites"
        case .recentlyImported: return "Recently Imported"
        case .recentlyEdited: return "Recently Edited"
        case .picks: return "Picks"
        case .rejected: return "Rejected"
        }
    }

    var systemImage: String {
        switch self {
        case .allPhotos: return "photo.on.rectangle"
        case .favorites: return "heart"
        case .recentlyImported: return "square.and.arrow.down.on.square"
        case .recentlyEdited: return "slider.horizontal.3"
        case .picks: return "flag"
        case .rejected: return "xmark.bin"
        }
    }

    /// How far back from the newest `importDate` "Recently Imported" reaches — wide enough to
    /// cover one long import (each asset stamps its own `importDate` as it's registered), narrow
    /// enough that it means "the last card", not "the last month".
    static let recentImportWindow: TimeInterval = 24 * 60 * 60

    /// How many of the most recently opened-for-editing photos "Recently Edited" shows
    /// (`lastEditedDate` moves when the editor opens a photo — see its doc comment).
    static let recentlyEditedLimit = 200
}

/// What the sidebar has selected. Kept as plain IDs so the variants can use it as a `List`
/// selection tag; `SidebarView` maps it back onto `ContentView`'s three bindings.
enum SidebarSelection: Hashable {
    case collection(LibraryCollection)
    case session(UUID)
    case scene(UUID)
}

/// Everything a sidebar variant needs, built once per `SidebarView.body` pass. Scenes are
/// pre-grouped here so no variant re-filters the full scene list per session row.
struct SidebarContext {
    let sessions: [Session]
    let scenesBySession: [UUID: [PhotoScene]]
    let selection: SidebarSelection?
    let select: (SidebarSelection) -> Void
    let onNewScene: (Session) -> Void
    let onDeleteScene: (PhotoScene) -> Void
    /// Opens the import panel; a session argument starts it in that session's folder.
    let onImport: (Session?) -> Void
    /// Dropped files/folders, with the session row they landed on (if any).
    let onDropURLs: ([URL], Session?) -> Void
    let onRescanSession: (Session) -> Void
    /// Every tag used on any session, sorted — the vocabulary the Tags submenu offers.
    let allTags: [String]
    let onToggleTag: (Session, String) -> Void
    /// Asks for a new tag's name, then adds it to this session.
    let onNewTag: (Session) -> Void

    func scenes(in session: Session) -> [PhotoScene] {
        scenesBySession[session.id] ?? []
    }

    func isSelected(_ item: SidebarSelection) -> Bool {
        selection == item
    }
}

/// The library sidebar. The actual layout is one of the `SidebarStyle` variants in
/// `SidebarVariants.swift`, picked in Developer Mode; this wrapper owns what they all share — the
/// selection mapping, the import footer, and dropping files anywhere on the sidebar to import them.
///
/// Stays `Equatable` (with `.equatable()` at the call site): `ContentView.body` reruns on every
/// editor slider tick, and its inputs here (`sessions`/`scenes` compare by persistent identity)
/// are what let SwiftUI skip this body then — see docs/PERFORMANCE.md.
struct SidebarView: View, Equatable {
    let sessions: [Session]
    let scenes: [PhotoScene]
    @Binding var selectedCollection: LibraryCollection?
    @Binding var selectedSession: Session?
    @Binding var selectedScene: PhotoScene?
    /// Transient "Imported 40 new photos…" line shown in the footer after an import.
    let importStatus: String?
    var onNewScene: (Session) -> Void
    var onDeleteScene: (PhotoScene) -> Void
    var onImport: (Session?) -> Void
    var onDropURLs: ([URL], Session?) -> Void
    var onRescanSession: (Session) -> Void
    @Environment(ColorSchemeStore.self) private var uiColors
    @AppStorage(AppSettingsKey.sidebarStyle) private var style: SidebarStyle = .hybrid
    @AppStorage(AppSettingsKey.developerMode) private var developerMode = false
    @AppStorage(AppSettingsKey.importRawOnly) private var rawOnly = false
    @State private var isDropTargeted = false
    @Environment(\.modelContext) private var modelContext
    /// Tags the session list is filtered to (a session shows if it has any of them). Empty = all.
    @State private var tagFilter: Set<String> = []
    @State private var newTagSession: Session?
    @State private var newTagName = ""
    @State private var renamingTag: String?
    @State private var renamedTagName = ""

    static func == (lhs: SidebarView, rhs: SidebarView) -> Bool {
        lhs.sessions == rhs.sessions && lhs.scenes == rhs.scenes
            && lhs.selectedCollection == rhs.selectedCollection
            && lhs.selectedSession == rhs.selectedSession && lhs.selectedScene == rhs.selectedScene
            && lhs.importStatus == rhs.importStatus
    }

    var body: some View {
        // Sessions number in the dozens, so walking their tags per pass is cheap — and reading
        // `tags` here is what makes a tag edit (a field mutation `==` can't see) rerun this body.
        let allTags = Array(Set(sessions.flatMap(\.tags))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        variant(allTags: allTags)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !allTags.isEmpty { tagFilterBar(allTags) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .alert("New Tag", isPresented: Binding(get: { newTagSession != nil }, set: { if !$0 { newTagSession = nil } })) {
                TextField("Tag name", text: $newTagName)
                Button("Add") {
                    if let session = newTagSession { addTag(newTagName, to: session) }
                    newTagSession = nil
                }
                Button("Cancel", role: .cancel) { newTagSession = nil }
            } message: {
                Text("e.g. music, travel, portraits")
            }
            .alert("Rename Tag", isPresented: Binding(get: { renamingTag != nil }, set: { if !$0 { renamingTag = nil } })) {
                TextField("Tag name", text: $renamedTagName)
                Button("Rename") {
                    if let old = renamingTag { renameTag(old, to: renamedTagName) }
                    renamingTag = nil
                }
                Button("Cancel", role: .cancel) { renamingTag = nil }
            }
            .background(uiColors.sidebarBackground)
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                onDropURLs(urls, nil)
                return true
            } isTargeted: { isDropTargeted = $0 }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(uiColors.accentColor, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
    }

    @ViewBuilder
    private func variant(allTags: [String]) -> some View {
        let context = makeContext(allTags: allTags)
        switch style {
        case .photos: PhotosStyleSidebar(context: context)
        case .tree: TreeStyleSidebar(context: context)
        case .tiles: TilesStyleSidebar(context: context)
        case .timeline: TimelineStyleSidebar(context: context)
        case .compact: CompactStyleSidebar(context: context)
        case .hybrid: HybridStyleSidebar(context: context)
        }
    }

    private func makeContext(allTags: [String]) -> SidebarContext {
        var grouped: [UUID: [PhotoScene]] = [:]
        for scene in scenes {
            guard let id = scene.session?.id else { continue }
            grouped[id, default: []].append(scene)
        }
        // Drop filter tags that no longer exist (renamed/deleted) so a stale filter can't hide
        // every session with no visible chip to clear it.
        let activeFilter = tagFilter.intersection(allTags)
        let visibleSessions = activeFilter.isEmpty
            ? sessions
            : sessions.filter { !activeFilter.isDisjoint(with: $0.tags) }
        return SidebarContext(
            sessions: visibleSessions,
            scenesBySession: grouped,
            selection: currentSelection,
            select: select,
            onNewScene: onNewScene,
            onDeleteScene: onDeleteScene,
            onImport: onImport,
            onDropURLs: onDropURLs,
            onRescanSession: onRescanSession,
            allTags: allTags,
            onToggleTag: toggleTag,
            onNewTag: { session in
                newTagName = ""
                newTagSession = session
            }
        )
    }

    private var currentSelection: SidebarSelection? {
        if let selectedCollection { return .collection(selectedCollection) }
        if let selectedScene { return .scene(selectedScene.id) }
        if let selectedSession { return .session(selectedSession.id) }
        return nil
    }

    /// All three bindings change in this one action, so `ContentView`'s single combined
    /// `onChange` (see `SidebarScope`) refilters the library once, not once per binding.
    private func select(_ item: SidebarSelection) {
        switch item {
        case .collection(let collection):
            selectedScene = nil
            selectedSession = nil
            selectedCollection = collection
        case .session(let id):
            guard let session = sessions.first(where: { $0.id == id }) else { return }
            selectedCollection = nil
            selectedScene = nil
            selectedSession = session
        case .scene(let id):
            guard let scene = scenes.first(where: { $0.id == id }) else { return }
            selectedCollection = nil
            selectedSession = scene.session
            selectedScene = scene
        }
    }

    // MARK: - Tags

    private func tagFilterBar(_ allTags: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Image(systemName: "tag")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(allTags, id: \.self) { tag in
                    let isOn = tagFilter.contains(tag)
                    Text(tag)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(isOn ? uiColors.accentColor.opacity(0.3) : Color.white.opacity(0.07)))
                        .overlay(Capsule().strokeBorder(isOn ? uiColors.accentColor : Color.clear, lineWidth: 1))
                        .foregroundStyle(isOn ? Color.primary : Color.secondary)
                        .contentShape(Capsule())
                        .onTapGesture {
                            if isOn { tagFilter.remove(tag) } else { tagFilter.insert(tag) }
                        }
                        .contextMenu {
                            Button("Rename Tag…") {
                                renamedTagName = tag
                                renamingTag = tag
                            }
                            Button("Delete Tag", role: .destructive) { deleteTag(tag) }
                        }
                        .help(isOn ? "Showing sessions tagged “\(tag)” — click to remove" : "Show only sessions tagged “\(tag)”")
                }
                if !tagFilter.intersection(allTags).isEmpty {
                    Button("Clear") { tagFilter = [] }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(uiColors.sidebarBackground)
    }

    private static func normalized(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func toggleTag(_ session: Session, _ tag: String) {
        if let index = session.tags.firstIndex(of: tag) {
            session.tags.remove(at: index)
        } else {
            session.tags.append(tag)
        }
        persistTags(of: [session])
    }

    private func addTag(_ name: String, to session: Session) {
        let tag = Self.normalized(name)
        guard !tag.isEmpty, !session.tags.contains(tag) else { return }
        session.tags.append(tag)
        persistTags(of: [session])
    }

    private func renameTag(_ old: String, to name: String) {
        let tag = Self.normalized(name)
        guard !tag.isEmpty, tag != old else { return }
        let affected = sessions.filter { $0.tags.contains(old) }
        for session in affected {
            session.tags = session.tags.map { $0 == old ? tag : $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        if tagFilter.remove(old) != nil { tagFilter.insert(tag) }
        persistTags(of: affected)
    }

    private func deleteTag(_ tag: String) {
        let affected = sessions.filter { $0.tags.contains(tag) }
        for session in affected { session.tags.removeAll { $0 == tag } }
        tagFilter.remove(tag)
        persistTags(of: affected)
    }

    /// SwiftData is a cache here — `KnownSessionFolders` is what a library rebuild reads tags back from.
    private func persistTags(of sessions: [Session]) {
        try? modelContext.save()
        for session in sessions { KnownSessionFolders.record(session) }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let importStatus {
                Label(importStatus, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .transition(.opacity)
            }
            if developerMode {
                SidebarStylePicker()
                GridCellStylePicker()
            }
            HStack(spacing: 6) {
                Button {
                    onImport(nil)
                } label: {
                    Label("Import…", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Import photos or folders (⇧⌘I) — or drop them on the sidebar")
                Spacer(minLength: 4)
                Toggle(isOn: $rawOnly) {
                    Text("RAW only")
                        .font(.caption2.weight(.semibold))
                }
                .toggleStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(rawOnly ? uiColors.accentColor : Color.secondary)
                .help(rawOnly ? "Imports skip JPEG, HEIC and other non-RAW files" : "Imports include JPEG, HEIC and other non-RAW files")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(uiColors.sidebarBackground)
        .animation(.easeInOut(duration: 0.2), value: importStatus)
    }
}

/// Developer Mode's switcher between sidebar layouts — dashed outline like the editor's
/// `devComparisonPanel`, so it reads as "not part of the real UI".
private struct SidebarStylePicker: View {
    @AppStorage(AppSettingsKey.sidebarStyle) private var style: SidebarStyle = .hybrid

    var body: some View {
        Menu {
            ForEach(SidebarStyle.allCases) { option in
                Button {
                    style = option
                } label: {
                    if option == style {
                        Label("\(option.label) — \(option.summary)", systemImage: "checkmark")
                    } else {
                        Text("\(option.label) — \(option.summary)")
                    }
                }
            }
        } label: {
            Text("Sidebar: \(style.label)")
                .font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .tint(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Color.white.opacity(0.2))
        )
        .help("Developer Mode: compare sidebar layouts")
    }
}

/// Developer Mode's switcher between session-grid thumbnail styles (`GridCellStyle`) — lives here
/// beside the sidebar picker so both comparisons are one click away from the grid.
private struct GridCellStylePicker: View {
    @AppStorage(AppSettingsKey.gridCellStyle) private var style: GridCellStyle = .floating

    var body: some View {
        Menu {
            ForEach(GridCellStyle.allCases) { option in
                Button {
                    style = option
                } label: {
                    if option == style {
                        Label("\(option.label) — \(option.summary)", systemImage: "checkmark")
                    } else {
                        Text("\(option.label) — \(option.summary)")
                    }
                }
            }
        } label: {
            Text("Grid: \(style.label)")
                .font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .tint(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Color.white.opacity(0.2))
        )
        .help("Developer Mode: compare grid thumbnail styles")
    }
}

// MARK: - Shared row pieces

/// Context menu for a session row, identical across variants.
struct SessionContextMenu: View {
    let session: Session
    let context: SidebarContext

    var body: some View {
        Button("New Scene…") { context.onNewScene(session) }
        Menu("Tags") {
            ForEach(context.allTags, id: \.self) { tag in
                Toggle(tag, isOn: Binding(
                    get: { session.tags.contains(tag) },
                    set: { _ in context.onToggleTag(session, tag) }
                ))
            }
            if !context.allTags.isEmpty { Divider() }
            Button("New Tag…") { context.onNewTag(session) }
        }
        Divider()
        Button("Import Into “\(session.name)”…") { context.onImport(session) }
        Button("Check Folder for New Photos") { context.onRescanSession(session) }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([session.resolvedFolderURL()])
        }
    }
}

/// Makes a session row a drop target — files dropped on it import into that session when they
/// live inside its folder (see `ContentView.importURLs(_:into:)`). Highlights while hovered.
struct SessionDropTarget: ViewModifier {
    let session: Session
    let context: SidebarContext
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                context.onDropURLs(urls, session)
                return true
            } isTargeted: { isTargeted = $0 }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(uiColors.accentColor, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func sessionDropTarget(_ session: Session, context: SidebarContext) -> some View {
        modifier(SessionDropTarget(session: session, context: context))
    }
}

/// The neutral white rounded pill the custom-drawn variants use for selection — reads as
/// "selected" whatever the user's `accentColor` is (see `SettingsView.paneRow`).
struct SidebarSelectionPill: View {
    let isSelected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(isSelected ? Color.white.opacity(0.16) : Color.clear)
    }
}

/// A small-caps group label with a collapse chevron, like Photos' "Collections"/"Albums" headers.
/// Photos only reveals the chevron on hover; this does the same.
struct SidebarGroupHeader: View {
    let title: String
    @Binding var isExpanded: Bool
    var trailing: AnyView? = nil
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let trailing { trailing }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .opacity(isHovered || !isExpanded ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
        }
    }
}

/// A rotating disclosure triangle with its own tap target — used by the custom-drawn variants
/// so expanding a session never also selects it.
struct DisclosureChevron: View {
    let isExpanded: Bool
    let isVisible: Bool
    let toggle: () -> Void

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 14, height: 14)
            .opacity(isVisible ? 1 : 0)
            .contentShape(Rectangle())
            .onTapGesture {
                guard isVisible else { return }
                withAnimation(.easeInOut(duration: 0.15)) { toggle() }
            }
    }
}

/// The vertical trunk + horizontal branch stub drawn in place of a scene icon in the Tree
/// variant — sized to whatever row height it's given. `isLast` stops the trunk at the row's
/// vertical center, since a final child has nothing below it to connect to.
struct TreeConnector: Shape {
    var isLast: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let trunkX = rect.minX
        let midY = rect.midY
        path.move(to: CGPoint(x: trunkX, y: rect.minY))
        path.addLine(to: CGPoint(x: trunkX, y: isLast ? midY : rect.maxY))
        path.move(to: CGPoint(x: trunkX, y: midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: midY))
        return path
    }
}
