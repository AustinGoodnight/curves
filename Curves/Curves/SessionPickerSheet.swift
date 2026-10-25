import SwiftUI
import PhotoCatalog

/// Shown during an import for each scanned folder that no existing `Session` owns —
/// `ContentView.importURLs(_:into:)` imports straight into an owning session instead of showing
/// this. Since a `Session` maps 1:1 to a folder (see its doc comment), naming a new one is the only
/// choice here. The name comes pre-filled with the folder's name, so Return accepts it; when
/// several folders were imported at once they're named one after another.
struct SessionPickerSheet: View {
    @Binding var newSessionName: String
    let folderName: String
    let fileCount: Int
    let rawOnly: Bool
    let note: String?
    let remainingAfterThis: Int
    var onCreate: (String) -> Void
    var onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Session")
                .font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Label(folderName, systemImage: "folder")
                    .font(.subheadline.weight(.semibold))
                Text("\(fileCount) \(rawOnly ? "RAW file" : "photo")\(fileCount == 1 ? "" : "s") to import\(rawOnly ? " — JPEG and other formats skipped" : "")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            TextField("Session Name", text: $newSessionName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)

            HStack {
                if remainingAfterThis > 0 {
                    Text("\(remainingAfterThis) more folder\(remainingAfterThis == 1 ? "" : "s") after this")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(remainingAfterThis > 0 ? "Skip" : "Cancel", role: .cancel, action: onSkip)
                    .keyboardShortcut(.cancelAction)
                Button("Import", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var trimmedName: String {
        newSessionName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func create() {
        guard !trimmedName.isEmpty else { return }
        onCreate(newSessionName)
    }
}
