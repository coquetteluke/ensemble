import AppKit

/// Copy on a picture card: the picture and its file in one pasteboard item, so an image editor or a chat pastes the
/// picture and Finder pastes the file.
enum PictureClipboard {
    @MainActor
    static func copy(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        if url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: url) {
            item.setData(data, forType: .png)
        } else if let image = NSImage(contentsOf: url), let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }
}
