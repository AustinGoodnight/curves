import SwiftUI
import SwiftData
import AppKit
import CoreText
import PhotoCatalog

/// Forces the whole app's AppKit-drawn chrome (title bar, toolbar, and — the one
/// `.preferredColorScheme(.dark)` on `ContentView` didn't reach — the menu-bar strip that
/// reveals itself over the window in fullscreen) to dark, regardless of the system appearance
/// setting. `.preferredColorScheme` only carries SwiftUI's own environment color scheme into the
/// content it's attached to; it doesn't reliably reach the *fullscreen* toolbar/menu-bar-reveal
/// surface, which macOS renders through a separate mechanism outside that view hierarchy.
/// `NSApp.appearance`, set once at launch, is the actual source AppKit chrome reads everywhere —
/// windowed or fullscreen — so it's the one override guaranteed to reach it. Appropriate here
/// specifically because this app's whole palette (`Color+Workspace.swift`) is a fixed dark theme,
/// not one that's meant to adapt to Light Mode.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Before any window exists, so even the first scroll views get the app's own scroll bars —
    /// see `ThemedScroller`.
    func applicationWillFinishLaunching(_ notification: Notification) {
        ThemedScrollers.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        registerBundledFonts()
        // `--export-marketing <dir>`: render the website stills/animation frames and quit.
        if MarketingExport.isRequested {
            MarketingExport.runAndExit()
        }
    }

    /// Registers `Fonts/ScoutieSans.ttf` — a variable font (weight 200...800 plus italics), used
    /// for every module/section header (`Font.scoutieSans(_:relativeTo:)` in `EditorControls
    /// .swift`) — for this process only (`.process`, not `.persistent`) — the font never needs to
    /// be visible to other apps or survive past this run, so there's no reason to install it
    /// system-wide or touch Font Book. Registering programmatically here, rather than via an
    /// `ATSApplicationFontsPath` Info.plist entry, sidesteps needing a custom `INFOPLIST_KEY_*`
    /// build setting in `project.yml` for a key `GENERATE_INFOPLIST_FILE`'s synthesis doesn't have
    /// a dedicated, well-documented mapping for. Unrelated to the toolbar wordmark, which is a
    /// static SVG (baked vector paths, from a different face) and needs no font registered at all.
    private func registerBundledFonts() {
        guard let url = Bundle.main.url(forResource: "ScoutieSans", withExtension: "ttf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
}

/// Where the SwiftData store lives, and the daily snapshots that keep it recoverable.
///
/// The store used to sit at SwiftData's default location, `~/Library/Application Support/
/// default.store` — a path shared by *every* unsandboxed app that uses a default
/// `ModelConfiguration`, and the one this app's library was found silently replaced at, with no
/// `.incompatible-*` backup (so `backUpIncompatibleStore` never ran). It now lives in the app's own
/// folder, `~/Library/Application Support/Curves/Library.store`, next to the other JSON backups.
enum LibraryStore {
    private static let fileSuffixes = ["", "-shm", "-wal"]
    /// Two weeks of daily snapshots (~15MB each on a 1,500-photo library).
    private static let snapshotsToKeep = 14

    private static var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    private static var directory: URL { appSupport.appendingPathComponent("Curves", isDirectory: true) }
    private static var snapshotsDirectory: URL { directory.appendingPathComponent("Backups", isDirectory: true) }
    private static var legacyURL: URL { appSupport.appendingPathComponent("default.store") }

    static var url: URL { directory.appendingPathComponent("Library.store") }

    /// First launch after the move: *copy* (never move) the old store and its `-shm`/`-wal`
    /// siblings to the new path, so the existing library carries over and the original stays put
    /// as one more fallback.
    static func adoptLegacyStoreIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path), fm.fileExists(atPath: legacyURL.path) else { return }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        copyStoreFiles(from: legacyURL, to: url)
    }

    /// At most one snapshot per day, taken before the container opens (so the files are a
    /// consistent, closed set) into `Backups/<yyyy-MM-dd>/`. Once-a-day rather than every launch
    /// so repeatedly relaunching a broken or emptied library can't rotate every good snapshot
    /// out within a single afternoon — today's snapshot is never overwritten.
    static func snapshotIfNeeded() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let today = snapshotsDirectory.appendingPathComponent(formatter.string(from: .now), isDirectory: true)
        guard !fm.fileExists(atPath: today.path) else { return }
        try? fm.createDirectory(at: today, withIntermediateDirectories: true)
        copyStoreFiles(from: url, to: today.appendingPathComponent(url.lastPathComponent))

        // Folder names are ISO dates, so lexicographic order is chronological.
        let snapshots = ((try? fm.contentsOfDirectory(atPath: snapshotsDirectory.path)) ?? []).sorted()
        for name in snapshots.dropLast(snapshotsToKeep) {
            try? fm.removeItem(at: snapshotsDirectory.appendingPathComponent(name, isDirectory: true))
        }
    }

    private static func copyStoreFiles(from source: URL, to destination: URL) {
        for suffix in fileSuffixes {
            let from = URL(fileURLWithPath: source.path + suffix)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try? FileManager.default.copyItem(at: from, to: URL(fileURLWithPath: destination.path + suffix))
        }
    }
}

@main
struct CurvesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Live, user-customizable UI chrome colors (Settings' "Appearance" section) — created once
    /// here and shared with the whole app via `.environment(_:)` below, rather than per-window,
    /// so every window/scene reads the same live values.
    @State private var colorSchemeStore = ColorSchemeStore()
    /// The LUT folder's contents (Settings > LUTs) — shared the same way, since both the editor's
    /// picker and the Settings window read it.
    @State private var lutLibrary = LUTLibrary()
    let sharedModelContainer: ModelContainer = {
        let schema = Schema([
            PhotoAsset.self, PhotoStack.self, PhotoScene.self, Session.self, Stage.self, LUT3DPreset.self, AssetVersion.self,
            Preset.self, PresetFolder.self, ExportPreset.self
        ])
        LibraryStore.adoptLegacyStoreIfNeeded()
        LibraryStore.snapshotIfNeeded()
        let config = ModelConfiguration(schema: schema, url: LibraryStore.url)
        let container: ModelContainer
        do {
            container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            // No SchemaMigrationPlan is wired up, so an in-development `@Model` change SwiftData
            // can't auto-migrate throws here. Crashing used to be the only way to see this, and
            // the only way *past* the crash was manually deleting the store — which is what was
            // actually destroying edits on every schema change. Move the incompatible store aside
            // (timestamped, never deleted) and start fresh instead, so a schema change costs a
            // rescan rather than a stuck app plus a forced wipe.
            Self.backUpIncompatibleStore(at: config.url)
            do {
                container = try ModelContainer(for: schema, configurations: [config])
            } catch {
                fatalError("Could not create ModelContainer even after backing up the incompatible store: \(error)")
            }
        }
        MainActor.assumeIsolated {
            // A store with zero sessions while `KnownSessionFolders` lists some means the library
            // was lost — a failed migration above, or the store file simply vanishing, which the
            // migration path alone never noticed (that's how a whole library was lost once
            // already). The app has no way to delete a session, so this can't misfire on a library
            // the user emptied on purpose. SwiftData was never the source of truth, sidecar files
            // on disk are (see `CacheRebuilder`'s doc comment), so rebuild from them —
            // synchronously, before this container is ever handed to a live view, so the first
            // frame already has the library back rather than a briefly-empty one that repopulates
            // out from under the user. A folder on an unmounted drive is skipped and simply
            // retried next launch, since the store stays empty until something rebuilds.
            let sessionCount = (try? container.mainContext.fetchCount(FetchDescriptor<Session>())) ?? 0
            if sessionCount == 0 && !KnownSessionFolders.load().isEmpty {
                CacheRebuilder.rebuild(context: ModelContext(container))
            }
            // Presets have no sidecar files to rebuild from, so a reset store gets them back from
            // their own JSON backup instead — see `PresetBackup`.
            PresetBackup.syncAtLaunch(context: container.mainContext)
        }
        return container
    }()

    /// Renames the SQLite store (plus its `-shm`/`-wal` siblings) to a timestamped backup next to
    /// itself rather than deleting it, so a failed migration is recoverable instead of silently
    /// gone. Best-effort: if a rename fails, ModelContainer's retry below will fail too and
    /// surface that loudly via `fatalError` rather than looping silently.
    private static func backUpIncompatibleStore(at storeURL: URL) {
        let fm = FileManager.default
        let timestamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        for suffix in ["", "-shm", "-wal"] {
            let source = URL(fileURLWithPath: storeURL.path + suffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            let backup = URL(fileURLWithPath: storeURL.path + ".incompatible-\(timestamp)" + suffix)
            try? fm.moveItem(at: source, to: backup)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // The whole UI (`ColorSchemeStore`'s workspace/sidebar backgrounds, etc.) is a
                // fixed dark palette, not adaptive to the system appearance. Without forcing the
                // window itself dark, AppKit-drawn chrome (the toolbar, and especially the
                // menu-bar strip that reveals itself over the window in fullscreen) falls back to
                // the system's light/dark setting instead, which is what let fullscreen's toolbar
                // mismatch the rest of the app on a light-mode Mac.
                .preferredColorScheme(.dark)
                .environment(colorSchemeStore)
                .environment(lutLibrary)
                .tint(colorSchemeStore.accentColor)
        }
        .modelContainer(sharedModelContainer)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsView()
                .environment(colorSchemeStore)
                .environment(lutLibrary)
        }
        // The Settings window's "Presets" pane (`PresetManagerView`) reads/writes `Preset`s, so it
        // needs the same container as the main window.
        .modelContainer(sharedModelContainer)

        // Developer Mode's component gallery — opened from Settings > Developer. A single `Window`
        // (not a `WindowGroup`) so reopening it just brings the one instance forward.
        Window("Component Gallery", id: ComponentGalleryView.windowID) {
            ComponentGalleryView()
                .environment(colorSchemeStore)
                .environment(lutLibrary)
        }
        .modelContainer(sharedModelContainer)
    }
}
