import Foundation
import AppKit
import PhotoCatalog
import RawEngine

/// A resolved export configuration — what the Process panel's outputs
/// (`ProcessPanelView`) resolve their preset names to. Built-in presets (`BuiltInExportPresets.all`) are plain values, never
/// persisted; user-created ones are stored as `ExportPreset` (SwiftData) and converted via
/// `ExportPreset.settings` below. Keeping both as this one flat struct means the export
/// code never needs to branch on "built-in vs. custom" past the menu that picks one.
struct ExportSettings: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var format: ExportImageFormat
    var quality: Double
    /// `nil` = full native resolution — see `ExportPreset.maxLongEdge`'s doc comment.
    var maxLongEdge: Double?
    /// Copies the camera's original JPG byte-for-byte instead of rendering — no edits, no
    /// re-encode. A RAW photo uses its sibling JPG of the same shot (`A7C0001.ARW` →
    /// `A7C0001.JPG`), and is skipped if it has none. `format`/`quality`/`maxLongEdge` are ignored.
    var copiesOriginal = false

    var exportFormat: ExportFormat {
        switch format {
        case .jpeg: return .jpeg(quality: quality)
        case .tiff: return .tiff
        case .png: return .png
        }
    }

    var fileExtension: String {
        if copiesOriginal { return "jpg" }
        switch format {
        case .jpeg: return "jpg"
        case .tiff: return "tiff"
        case .png: return "png"
        }
    }
}

extension ExportPreset {
    var settings: ExportSettings {
        ExportSettings(name: name, format: format, quality: quality, maxLongEdge: maxLongEdge)
    }
}

enum BuiltInExportPresets {
    static let all: [ExportSettings] = [
        ExportSettings(name: "Lossless", format: .tiff, quality: 1, maxLongEdge: nil),
        ExportSettings(name: "90% JPG", format: .jpeg, quality: 0.9, maxLongEdge: nil),
        ExportSettings(name: "80% JPG", format: .jpeg, quality: 0.8, maxLongEdge: nil),
        ExportSettings(name: "Instagram", format: .jpeg, quality: 0.9, maxLongEdge: 1080),
        ExportSettings(name: "Original JPG (Copy)", format: .jpeg, quality: 1, maxLongEdge: nil, copiesOriginal: true),
    ]
}

enum ExportScope: Identifiable, Hashable {
    case selection
    case all
    var id: Self { self }
}
