import SwiftUI
import PhotoCatalog

// The candidate sidebar layouts, switchable from Developer Mode (`SidebarStyle`). All take
// the same `SidebarContext` and share its selection/import/drop behavior; they differ only in
// how the library collections, sessions and scenes are laid out. Delete the losers once one is
// picked.

// MARK: - 1. Photos

/// The native macOS `.sidebar` List, as close to Apple Photos as SwiftUI gets: accent-tinted
/// symbols, collapsible "Library"/"Sessions" section headers (top-level `Section(isExpanded:)`,
/// the one level where the sidebar style gives a real, clickable disclosure), sessions as
/// `DisclosureGroup`s with their scenes nested, and the system selection highlight.
struct PhotosStyleSidebar: View {
    let context: SidebarContext
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var isLibraryExpanded = true
    @State private var isSessionsExpanded = true
    @State private var expandedSessionIDs: Set<UUID> = []

    var body: some View {
        List(selection: selectionBinding) {
            Section("Library", isExpanded: $isLibraryExpanded) {
                ForEach(LibraryCollection.allCases) { collection in
                    Label {
                        Text(collection.title)
                    } icon: {
                        Image(systemName: collection.systemImage)
                            .foregroundStyle(uiColors.accentColor)
                    }
                    .tag(SidebarSelection.collection(collection))
                }
            }
            Section("Sessions", isExpanded: $isSessionsExpanded) {
                ForEach(context.sessions) { session in
                    sessionRow(session)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    private var selectionBinding: Binding<SidebarSelection?> {
        Binding(
            get: { context.selection },
            set: { if let item = $0 { context.select(item) } }
        )
    }

    @ViewBuilder
    private func sessionRow(_ session: Session) -> some View {
        let scenes = context.scenes(in: session)
        if scenes.isEmpty {
            sessionLabel(session)
        } else {
            DisclosureGroup(isExpanded: expansionBinding(session)) {
                ForEach(scenes) { scene in
                    Label {
                        Text(scene.name)
                    } icon: {
                        Image(systemName: "square.on.square")
                            .foregroundStyle(uiColors.accentColor)
                    }
                    .tag(SidebarSelection.scene(scene.id))
                    .contextMenu {
                        Button("Delete Scene", role: .destructive) { context.onDeleteScene(scene) }
                    }
                }
            } label: {
                sessionLabel(session)
            }
        }
    }

    private func sessionLabel(_ session: Session) -> some View {
        Label {
            Text(session.name)
        } icon: {
            Image(systemName: "camera")
                .foregroundStyle(uiColors.accentColor)
        }
        .tag(SidebarSelection.session(session.id))
        .contextMenu { SessionContextMenu(session: session, context: context) }
        .sessionDropTarget(session, context: context)
    }

    private func expansionBinding(_ session: Session) -> Binding<Bool> {
        Binding(
            get: { expandedSessionIDs.contains(session.id) },
            set: { isExpanded in
                if isExpanded { expandedSessionIDs.insert(session.id) } else { expandedSessionIDs.remove(session.id) }
            }
        )
    }
}

// MARK: - 2. Tree

/// The app's previous sidebar, grown up: custom-drawn rows with the neutral white selection pill,
/// hover-revealed collapse chevrons on the group headers, a leading disclosure triangle per
/// session, and scenes hanging off their session with tree lines. Sessions start expanded.
struct TreeStyleSidebar: View {
    let context: SidebarContext
    @State private var isLibraryExpanded = true
    @State private var isSessionsExpanded = true
    @State private var collapsedSessionIDs: Set<UUID> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                SidebarGroupHeader(title: "Library", isExpanded: $isLibraryExpanded)
                if isLibraryExpanded {
                    ForEach(LibraryCollection.allCases) { collection in
                        collectionRow(collection)
                    }
                }
                SidebarGroupHeader(title: "Sessions", isExpanded: $isSessionsExpanded, trailing: AnyView(importButton))
                if isSessionsExpanded {
                    ForEach(context.sessions) { session in
                        sessionGroup(session)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }

    private var importButton: some View {
        Button {
            context.onImport(nil)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Import photos or folders")
    }

    private func collectionRow(_ collection: LibraryCollection) -> some View {
        let item = SidebarSelection.collection(collection)
        return Label(collection.title, systemImage: collection.systemImage)
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .padding(.leading, 20)
            .padding(.trailing, 6)
            .background(SidebarSelectionPill(isSelected: context.isSelected(item)))
            .contentShape(Rectangle())
            .onTapGesture { context.select(item) }
    }

    @ViewBuilder
    private func sessionGroup(_ session: Session) -> some View {
        let scenes = context.scenes(in: session)
        let isExpanded = !collapsedSessionIDs.contains(session.id)
        let item = SidebarSelection.session(session.id)
        HStack(spacing: 2) {
            DisclosureChevron(isExpanded: isExpanded, isVisible: true) { toggle(session) }
            Label(session.name, systemImage: "camera")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu { SessionContextMenu(session: session, context: context) }
        .sessionDropTarget(session, context: context)

        if isExpanded {
            ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                sceneRow(scene, isLast: index == scenes.count - 1)
            }
            Button {
                context.onNewScene(session)
            } label: {
                Label("New Scene…", systemImage: "plus.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .padding(.leading, 26)
            .padding(.vertical, 3)
        }
    }

    private func sceneRow(_ scene: PhotoScene, isLast: Bool) -> some View {
        let item = SidebarSelection.scene(scene.id)
        return HStack(spacing: 6) {
            TreeConnector(isLast: isLast)
                .stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1))
                .frame(width: 12)
            Text(scene.name)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 11)
        .padding(.vertical, 4)
        .padding(.trailing, 6)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)).padding(.leading, 26))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu {
            Button("Delete Scene", role: .destructive) { context.onDeleteScene(scene) }
        }
    }

    private func toggle(_ session: Session) {
        if collapsedSessionIDs.contains(session.id) {
            collapsedSessionIDs.remove(session.id)
        } else {
            collapsedSessionIDs.insert(session.id)
        }
    }
}

// MARK: - 3. Tiles

/// Library collections as a 2×2 block of tiles up top (like the iOS Photos utility tiles), then
/// sessions as two-line rows — name over date and folder — with scenes as indented rows under an
/// expanded session, and a large drop zone at the end of the list for importing.
struct TilesStyleSidebar: View {
    let context: SidebarContext
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var expandedSessionIDs: Set<UUID> = []
    @State private var isSessionsExpanded = true

    private static let dateFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day().year()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                tiles
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                SidebarGroupHeader(title: "Sessions", isExpanded: $isSessionsExpanded)
                if isSessionsExpanded {
                    ForEach(context.sessions) { session in
                        sessionBlock(session)
                    }
                }
                dropZone
                    .padding(.top, 12)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(LibraryCollection.allCases) { collection in
                tile(collection)
            }
        }
    }

    private func tile(_ collection: LibraryCollection) -> some View {
        let item = SidebarSelection.collection(collection)
        let isSelected = context.isSelected(item)
        return VStack(alignment: .leading, spacing: 6) {
            Image(systemName: collection.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isSelected ? Color.primary : uiColors.accentColor)
            Text(collection.title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? uiColors.accentColor.opacity(0.35) : Color.white.opacity(0.06))
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { context.select(item) }
    }

    @ViewBuilder
    private func sessionBlock(_ session: Session) -> some View {
        let scenes = context.scenes(in: session)
        let isExpanded = expandedSessionIDs.contains(session.id)
        let item = SidebarSelection.session(session.id)
        HStack(alignment: .center, spacing: 4) {
            DisclosureChevron(isExpanded: isExpanded, isVisible: !scenes.isEmpty) { toggle(session) }
            VStack(alignment: .leading, spacing: 1) {
                Text(session.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle(session, sceneCount: scenes.count))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu { SessionContextMenu(session: session, context: context) }
        .sessionDropTarget(session, context: context)

        if isExpanded {
            ForEach(scenes) { scene in
                sceneRow(scene)
            }
        }
    }

    private func subtitle(_ session: Session, sceneCount: Int) -> String {
        var parts = [session.createdDate.formatted(Self.dateFormat)]
        if sceneCount > 0 { parts.append("\(sceneCount) scene\(sceneCount == 1 ? "" : "s")") }
        if !session.tags.isEmpty { parts.append(session.tags.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func sceneRow(_ scene: PhotoScene) -> some View {
        let item = SidebarSelection.scene(scene.id)
        return HStack(spacing: 6) {
            Circle()
                .fill(uiColors.accentColor)
                .frame(width: 5, height: 5)
            Text(scene.name)
                .font(.system(size: 12))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.leading, 24)
        .padding(.trailing, 6)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)).padding(.leading, 18))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu {
            Button("Delete Scene", role: .destructive) { context.onDeleteScene(scene) }
        }
    }

    private var dropZone: some View {
        Button {
            context.onImport(nil)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 16))
                Text("Drop a card or folder here\nor click to import")
                    .font(.system(size: 10))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color.white.opacity(0.2))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ session: Session) {
        if expandedSessionIDs.contains(session.id) {
            expandedSessionIDs.remove(session.id)
        } else {
            expandedSessionIDs.insert(session.id)
        }
    }
}

// MARK: - 4. Timeline

/// Sessions grouped under collapsible year headers, each session marked with a small calendar
/// badge (month + day of its creation date) in place of an icon — like Photos' Days view folded
/// into the sidebar. Library collections sit above as accent-tinted icon rows. Only the newest
/// year starts expanded, so a long history stays short.
struct TimelineStyleSidebar: View {
    let context: SidebarContext
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var isLibraryExpanded = true
    /// Years the user has toggled away from their default (newest open, the rest closed).
    @State private var toggledYears: Set<Int> = []
    @State private var expandedSessionIDs: Set<UUID> = []

    var body: some View {
        let groups = yearGroups()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                SidebarGroupHeader(title: "Library", isExpanded: $isLibraryExpanded)
                if isLibraryExpanded {
                    ForEach(LibraryCollection.allCases) { collection in
                        collectionRow(collection)
                    }
                }
                ForEach(Array(groups.enumerated()), id: \.element.year) { index, group in
                    let isExpanded = (index == 0) != toggledYears.contains(group.year)
                    SidebarGroupHeader(title: String(group.year), isExpanded: yearBinding(group.year, defaultExpanded: index == 0))
                    if isExpanded {
                        ForEach(group.sessions) { session in
                            sessionGroup(session)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }

    private struct YearGroup {
        let year: Int
        let sessions: [Session]
    }

    /// `context.sessions` is already newest-first, so grouping in order keeps both years and the
    /// sessions within each newest-first.
    private func yearGroups() -> [YearGroup] {
        var result: [YearGroup] = []
        let calendar = Calendar.current
        for session in context.sessions {
            let year = calendar.component(.year, from: session.createdDate)
            if let last = result.last, last.year == year {
                result[result.count - 1] = YearGroup(year: year, sessions: last.sessions + [session])
            } else {
                result.append(YearGroup(year: year, sessions: [session]))
            }
        }
        return result
    }

    private func yearBinding(_ year: Int, defaultExpanded: Bool) -> Binding<Bool> {
        Binding(
            get: { defaultExpanded != toggledYears.contains(year) },
            set: { isExpanded in
                if isExpanded == defaultExpanded { toggledYears.remove(year) } else { toggledYears.insert(year) }
            }
        )
    }

    private func collectionRow(_ collection: LibraryCollection) -> some View {
        let item = SidebarSelection.collection(collection)
        return HStack(spacing: 8) {
            Image(systemName: collection.systemImage)
                .foregroundStyle(uiColors.accentColor)
                .frame(width: 18)
            Text(collection.title)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
    }

    @ViewBuilder
    private func sessionGroup(_ session: Session) -> some View {
        let scenes = context.scenes(in: session)
        let isExpanded = expandedSessionIDs.contains(session.id)
        let item = SidebarSelection.session(session.id)
        HStack(spacing: 8) {
            dateBadge(session.createdDate)
            Text(session.name)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer(minLength: 0)
            DisclosureChevron(isExpanded: isExpanded, isVisible: !scenes.isEmpty) { toggle(session) }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu { SessionContextMenu(session: session, context: context) }
        .sessionDropTarget(session, context: context)

        if isExpanded {
            ForEach(scenes) { scene in
                sceneRow(scene)
            }
        }
    }

    private func dateBadge(_ date: Date) -> some View {
        VStack(spacing: 0) {
            Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(uiColors.accentColor)
            Text(date.formatted(.dateTime.day()))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
        }
        .frame(width: 26, height: 24)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
    }

    private func sceneRow(_ scene: PhotoScene) -> some View {
        let item = SidebarSelection.scene(scene.id)
        return Label(scene.name, systemImage: "square.on.square")
            .font(.system(size: 12))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .padding(.leading, 40)
            .padding(.trailing, 6)
            .background(SidebarSelectionPill(isSelected: context.isSelected(item)).padding(.leading, 34))
            .contentShape(Rectangle())
            .onTapGesture { context.select(item) }
            .contextMenu {
                Button("Delete Scene", role: .destructive) { context.onDeleteScene(scene) }
            }
    }

    private func toggle(_ session: Session) {
        if expandedSessionIDs.contains(session.id) {
            expandedSessionIDs.remove(session.id)
        } else {
            expandedSessionIDs.insert(session.id)
        }
    }
}

// MARK: - 5. Compact

/// Built for a long list of sessions: the four library collections collapse into one row of icon
/// buttons, a search field filters sessions and scenes by name (a scene match shows its session
/// expanded), rows are short, and each session shows its scene count instead of always listing
/// them.
struct CompactStyleSidebar: View {
    let context: SidebarContext
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var query = ""
    @State private var expandedSessionIDs: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visibleSessions(), id: \.session.id) { entry in
                        sessionGroup(entry.session, scenes: entry.scenes, forceExpanded: entry.forceExpanded)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(LibraryCollection.allCases) { collection in
                    collectionButton(collection)
                }
            }
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("Sessions & scenes", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
                Button {
                    context.onImport(nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("Import photos or folders")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func collectionButton(_ collection: LibraryCollection) -> some View {
        let item = SidebarSelection.collection(collection)
        let isSelected = context.isSelected(item)
        return Image(systemName: collection.systemImage)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? uiColors.accentColor.opacity(0.4) : Color.white.opacity(0.05)))
            .contentShape(Rectangle())
            .onTapGesture { context.select(item) }
            .help(collection.title)
    }

    private struct Entry {
        let session: Session
        let scenes: [PhotoScene]
        let forceExpanded: Bool
    }

    private func visibleSessions() -> [Entry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            return context.sessions.map { Entry(session: $0, scenes: context.scenes(in: $0), forceExpanded: false) }
        }
        return context.sessions.compactMap { session in
            let scenes = context.scenes(in: session)
            if session.name.localizedCaseInsensitiveContains(needle) {
                return Entry(session: session, scenes: scenes, forceExpanded: false)
            }
            let matches = scenes.filter { $0.name.localizedCaseInsensitiveContains(needle) }
            return matches.isEmpty ? nil : Entry(session: session, scenes: matches, forceExpanded: true)
        }
    }

    @ViewBuilder
    private func sessionGroup(_ session: Session, scenes: [PhotoScene], forceExpanded: Bool) -> some View {
        let isExpanded = forceExpanded || expandedSessionIDs.contains(session.id)
        let item = SidebarSelection.session(session.id)
        HStack(spacing: 2) {
            DisclosureChevron(isExpanded: isExpanded, isVisible: !scenes.isEmpty) { toggle(session) }
            Text(session.name)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            if !scenes.isEmpty {
                Text("\(scenes.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(SidebarSelectionPill(isSelected: context.isSelected(item)))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu { SessionContextMenu(session: session, context: context) }
        .sessionDropTarget(session, context: context)

        if isExpanded {
            ForEach(scenes) { scene in
                let sceneItem = SidebarSelection.scene(scene.id)
                Text(scene.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 3)
                    .padding(.leading, 22)
                    .padding(.trailing, 4)
                    .background(SidebarSelectionPill(isSelected: context.isSelected(sceneItem)).padding(.leading, 16))
                    .contentShape(Rectangle())
                    .onTapGesture { context.select(sceneItem) }
                    .contextMenu {
                        Button("Delete Scene", role: .destructive) { context.onDeleteScene(scene) }
                    }
            }
        }
    }

    private func toggle(_ session: Session) {
        if expandedSessionIDs.contains(session.id) {
            expandedSessionIDs.remove(session.id)
        } else {
            expandedSessionIDs.insert(session.id)
        }
    }
}

// MARK: - 6. Tiles + List

/// Tiles' library block on top of Compact's session list: All Photos and Favorites as outlined
/// tiles (accent outline when selected),
/// then a search field and import button, then sessions as two-line rows — name over date and
/// scene count — with scenes listed under an expanded session. A scene match in the search shows
/// its session expanded.
struct HybridStyleSidebar: View {
    let context: SidebarContext
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var query = ""
    @State private var expandedSessionIDs: Set<UUID> = []

    private static let dateFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day().year()
    private static let spacing: CGFloat = 12
    private static let tileCollections: [LibraryCollection] = [.allPhotos, .favorites]

    var body: some View {
        ScrollView {
            // One 12pt rhythm throughout — the session grid's own inset/gutter
            // (`CullingGridView.spacing`). No top inset: the tiles sit flush with the top of the
            // grid pane beside them.
            VStack(alignment: .leading, spacing: Self.spacing) {
                tiles
                searchRow
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleSessions(), id: \.session.id) { entry in
                        sessionGroup(entry.session, scenes: entry.scenes, forceExpanded: entry.forceExpanded)
                    }
                }
            }
            .padding([.horizontal, .bottom], Self.spacing)
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(Self.tileCollections) { collection in
                tile(collection)
            }
        }
    }

    private func tile(_ collection: LibraryCollection) -> some View {
        let item = SidebarSelection.collection(collection)
        let isSelected = context.isSelected(item)
        return VStack(alignment: .leading, spacing: 6) {
            Image(systemName: collection.systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(uiColors.accentColor)
                .frame(height: 16)
            Text(collection.title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? uiColors.accentColor : Color.white.opacity(0.12), lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { context.select(item) }
    }

    private var searchRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                TextField("Sessions & scenes", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
            Button {
                context.onImport(nil)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help("Import photos or folders")
        }
    }

    private struct Entry {
        let session: Session
        let scenes: [PhotoScene]
        let forceExpanded: Bool
    }

    private func visibleSessions() -> [Entry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            return context.sessions.map { Entry(session: $0, scenes: context.scenes(in: $0), forceExpanded: false) }
        }
        return context.sessions.compactMap { session in
            let scenes = context.scenes(in: session)
            if session.name.localizedCaseInsensitiveContains(needle) {
                return Entry(session: session, scenes: scenes, forceExpanded: false)
            }
            let matches = scenes.filter { $0.name.localizedCaseInsensitiveContains(needle) }
            return matches.isEmpty ? nil : Entry(session: session, scenes: matches, forceExpanded: true)
        }
    }

    @ViewBuilder
    private func sessionGroup(_ session: Session, scenes: [PhotoScene], forceExpanded: Bool) -> some View {
        let isExpanded = forceExpanded || expandedSessionIDs.contains(session.id)
        let item = SidebarSelection.session(session.id)
        HStack(spacing: 4) {
            DisclosureChevron(isExpanded: isExpanded, isVisible: !scenes.isEmpty) { toggle(session) }
            VStack(alignment: .leading, spacing: 1) {
                Text(session.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle(session, sceneCount: scenes.count))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .overlay(SidebarOutlinePill(isSelected: context.isSelected(item)))
        .contentShape(Rectangle())
        .onTapGesture { context.select(item) }
        .contextMenu { SessionContextMenu(session: session, context: context) }
        .sessionDropTarget(session, context: context)

        if isExpanded {
            ForEach(scenes) { scene in
                let sceneItem = SidebarSelection.scene(scene.id)
                Text(scene.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .padding(.leading, 26)
                    .padding(.trailing, 6)
                    .overlay(SidebarOutlinePill(isSelected: context.isSelected(sceneItem)).padding(.leading, 18))
                    .contentShape(Rectangle())
                    .onTapGesture { context.select(sceneItem) }
                    .contextMenu {
                        Button("Delete Scene", role: .destructive) { context.onDeleteScene(scene) }
                    }
            }
            Button {
                context.onNewScene(session)
            } label: {
                Label("New Scene…", systemImage: "plus.circle")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .padding(.leading, 26)
            .padding(.vertical, 3)
        }
    }

    private func subtitle(_ session: Session, sceneCount: Int) -> String {
        var parts = [session.createdDate.formatted(Self.dateFormat)]
        if sceneCount > 0 { parts.append("\(sceneCount) scene\(sceneCount == 1 ? "" : "s")") }
        if !session.tags.isEmpty { parts.append(session.tags.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func toggle(_ session: Session) {
        if expandedSessionIDs.contains(session.id) {
            expandedSessionIDs.remove(session.id)
        } else {
            expandedSessionIDs.insert(session.id)
        }
    }
}

/// Selection for the Tiles + List rows: the same accent outline the library tiles use, instead of
/// a filled pill, so every selected thing in that sidebar reads the same way.
private struct SidebarOutlinePill: View {
    let isSelected: Bool
    @Environment(ColorSchemeStore.self) private var uiColors

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(isSelected ? uiColors.accentColor : Color.clear, lineWidth: 1.5)
            .allowsHitTesting(false)
    }
}
