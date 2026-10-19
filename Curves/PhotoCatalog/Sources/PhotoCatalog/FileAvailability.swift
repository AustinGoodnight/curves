import Foundation

/// Why an asset's original couldn't be opened — checked only *after* a load has already failed,
/// so the UI can say something more useful than an endless spinner. The common case is a library
/// living on an external drive that isn't plugged in: every path under `/Volumes/<name>/` fails
/// at once, and the fix (reconnect the drive) is nothing like the fix for a moved/deleted file.
public enum FileAvailability: Equatable, Sendable {
    /// The file is there but couldn't be decoded (corrupt, or a format the system can't read).
    case unreadable
    /// The file sits on `/Volumes/<name>` and that volume isn't mounted.
    case volumeDisconnected(name: String)
    /// The file (or its folder) no longer exists at its recorded path.
    case missing

    /// Classifies a URL that just failed to load. Touches the file system, so call it off the
    /// main thread alongside the load attempt itself, never from a `body`.
    public static func diagnose(_ url: URL) -> FileAvailability {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) {
            return .unreadable
        }
        let components = url.standardizedFileURL.pathComponents
        if components.count > 2, components[1] == "Volumes" {
            let volumeName = components[2]
            if !fileManager.fileExists(atPath: "/Volumes/\(volumeName)") {
                return .volumeDisconnected(name: volumeName)
            }
        }
        return .missing
    }

    /// Short label for a thumbnail-sized placeholder.
    public var shortDescription: String {
        switch self {
        case .unreadable: "Can't decode"
        case .volumeDisconnected: "Drive disconnected"
        case .missing: "File missing"
        }
    }

    /// SF Symbol name for the placeholder icon.
    public var symbolName: String {
        switch self {
        case .unreadable: "exclamationmark.triangle"
        case .volumeDisconnected: "externaldrive.badge.xmark"
        case .missing: "questionmark.folder"
        }
    }
}
