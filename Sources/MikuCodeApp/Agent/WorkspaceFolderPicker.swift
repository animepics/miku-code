import AppKit

/// Directory chooser for new threads. `chooseOverride` is a test seam so unit
/// tests never present a real panel.
@MainActor
enum WorkspaceFolderPicker {
    static var chooseOverride: (() -> URL?)?

    static func choose() -> URL? {
        if let chooseOverride {
            return chooseOverride()
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder this thread works in"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
