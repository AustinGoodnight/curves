import Foundation

/// Which layout the White Balance control in `ColorBalanceBarView` renders as — a user preference
/// read via `@AppStorage`, not a per-photo edit (nothing here is stored on `PhotoAsset`/`Stage`).
/// `.classic` is the Temp/Tint stripe faders (`WhiteBalanceFaderPair`); `.xy` is the single 2D
/// `WhiteBalancePad`. Chosen in `SettingsView`.
enum WhiteBalanceControlStyle: String, CaseIterable, Identifiable {
    case classic
    case xy

    var id: Self { self }

    var label: String {
        switch self {
        case .classic: return "Faders"
        case .xy: return "Pad"
        }
    }
}

/// `UserDefaults` keys backing `@AppStorage` reads scattered across the app — kept in one place so
/// a key string typo doesn't silently split what's meant to be one setting into two.
enum AppSettingsKey {
    static let whiteBalanceControlStyle = "whiteBalanceControlStyle"
    /// Settings > Developer — shows in-progress design comparison panels in the editor (e.g. the
    /// "Tone Mapper Styles" panel) and unlocks the Component Gallery window.
    static let developerMode = "developerMode"
    /// `ColorWheelStyle` for the bottom bar's color wheels — picked from Developer Mode's "Wheel
    /// Style" menu while the candidates are being compared.
    static let colorWheelStyle = "colorWheelStyle"
    /// `HueGraphStyle` for Color Zones' graph — same Developer Mode comparison as above.
    static let hueGraphStyle = "hueGraphStyle"
    /// `HueGraphBackground` for Color Zones' graph — same comparison, picked from the same menu.
    static let hueGraphBackground = "hueGraphBackground"
    /// `SidebarStyle` for the library sidebar — picked from Developer Mode while the candidate
    /// layouts are being compared on a real library.
    static let sidebarStyle = "sidebarStyle"
    /// Import skips everything that isn't in `RawFileType.extensions` (JPEG, HEIC, TIFF, PNG…).
    /// Remembered across imports, and honored by drag-and-drop imports too (which show no panel).
    static let importRawOnly = "importRawOnly"
    /// Import recurses into subfolders. Defaults to on (read with `?? true`, since an unset
    /// `bool(forKey:)` is `false`).
    static let importIncludeSubfolders = "importIncludeSubfolders"
    /// `GridCellStyle` for the session grid's thumbnails — picked from Developer Mode while the
    /// candidates are compared.
    static let gridCellStyle = "gridCellStyle"
    /// The crop tool's last-picked aspect ratio (`CropEditorOverlay.AspectOption`), preselected
    /// when cropping a photo that has no crop yet.
    static let cropAspect = "cropAspect"
}

/// How a session-grid thumbnail sits in its 4:3 cell (`PhotoThumbnailCell`) — candidates for
/// replacing the grey letterbox box behind every photo, switchable from Developer Mode.
enum GridCellStyle: String, CaseIterable, Identifiable {
    case letterbox
    case floating
    case squareCrop
    case print
    case hoverBox
    case ambient

    var id: Self { self }

    var label: String {
        switch self {
        case .letterbox: return "Letterbox"
        case .floating: return "Floating"
        case .squareCrop: return "Fill"
        case .print: return "Print"
        case .hoverBox: return "Hover Box"
        case .ambient: return "Ambient"
        }
    }

    var summary: String {
        switch self {
        case .letterbox: return "Current: grey box behind every photo"
        case .floating: return "No box; the photo floats, outline hugs it"
        case .squareCrop: return "Photo fills the cell, cropped to fit"
        case .print: return "Thin mat that hugs the photo, like a print"
        case .hoverBox: return "No box until hovered or selected"
        case .ambient: return "Box tinted with the photo's own colors"
        }
    }

    /// Whether the selection outline and badges attach to the photo's own frame rather than the
    /// fixed 4:3 cell.
    var hugsPhoto: Bool {
        self == .floating || self == .print
    }
}

/// Candidate layouts for the library sidebar (`SidebarView`), switchable at runtime from Developer
/// Mode — see `SidebarVariants.swift` for each one.
enum SidebarStyle: String, CaseIterable, Identifiable {
    case hybrid
    case photos
    case tree
    case tiles
    case timeline
    case compact

    var id: Self { self }

    var label: String {
        switch self {
        case .hybrid: return "Tiles + List"
        case .photos: return "Photos"
        case .tree: return "Tree"
        case .tiles: return "Tiles"
        case .timeline: return "Timeline"
        case .compact: return "Compact"
        }
    }

    var summary: String {
        switch self {
        case .hybrid: return "Library tiles above a searchable, dated session list"
        case .photos: return "Native macOS sidebar, closest to Apple Photos"
        case .tree: return "Custom-drawn rows with tree lines for scenes"
        case .tiles: return "Library as tiles, sessions with dates"
        case .timeline: return "Sessions grouped by year and month"
        case .compact: return "Dense rows with a search field"
        }
    }
}
