import AppKit
import UniformTypeIdentifiers

/// Builds drag payloads so clips can be dragged out of the notch into other apps.
enum ClipDrag {
    static func itemProvider(for entry: ClipboardEntry, imageFiles: ImageFiles, savesImagesAsFiles: Bool) -> NSItemProvider? {
        if entry.kind == "Files", let fileURL = entry.firstFileURL {
            return NSItemProvider(object: fileURL as NSURL)
        }
        if entry.kind == "Image", let rawData = entry.imageData {
            return imageProvider(for: entry, rawData: rawData, imageFiles: imageFiles, savesImagesAsFiles: savesImagesAsFiles)
        }
        if let webURL = entry.firstWebURL {
            let provider = NSItemProvider(object: webURL as NSURL)
            let text = entry.plainText ?? webURL.absoluteString
            provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
                completion(Data(text.utf8), nil)
                return nil
            }
            return provider
        }
        let text = entry.plainText ?? entry.label
        return NSItemProvider(object: text as NSString)
    }

    private static func imageProvider(
        for entry: ClipboardEntry,
        rawData: Data,
        imageFiles: ImageFiles,
        savesImagesAsFiles: Bool
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        let shortID = String(entry.id.prefix(12))
        provider.suggestedName = "Clipboard image \(shortID)"
        // Provide a PNG file on demand for Finder, browsers, and upload boxes.
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { completion in
            do {
                if savesImagesAsFiles, let file = try imageFiles.write(entry).compactMap({ $0 }).first {
                    completion(file, false, nil)
                    return nil
                }
                let pngData = try ImageFiles.png(from: rawData)
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("notch-clipboard-\(shortID).png")
                try pngData.write(to: tempURL, options: .atomic)
                completion(tempURL, false, nil)
            } catch {
                completion(nil, false, error)
            }
            return nil
        }
        // Also provide raw PNG bytes for apps that accept image drops directly.
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            do {
                let pngData = try ImageFiles.png(from: rawData)
                completion(pngData, nil)
            } catch {
                completion(nil, error)
            }
            return nil
        }
        return provider
    }
}
