import ImageIO
import UIKit
import UniformTypeIdentifiers

struct Sticker: Codable, Equatable, Identifiable, Sendable {
    enum Format: String, Codable, Sendable {
        case png, jpeg

        var type: UTType { self == .png ? .png : .jpeg }
    }

    static let defaultName = "Sticker"

    let id: UUID
    var name: String
    let format: Format
}

/// Pictures made in the app and copied from the keyboard. They live in the shared App Group
/// container. Only the app writes there, so the keyboard needs no locking.
struct StickerLibrary: Sendable {
    enum Failure: Error { case unreadableImage }

    static let appGroup = "group.xyz.depollsoft.monkeykeyboard"
    /// Sharp enough for a message, small enough to copy without straining the keyboard's memory limit.
    static let maxPixels = 1024
    static let thumbnailPixels = 256

    private let folder: URL
    private var index: URL { folder.appending(path: "stickers.json") }

    init(folder: URL = Self.sharedFolder) {
        self.folder = folder
    }

    private static var sharedFolder: URL {
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        return (container ?? .applicationSupportDirectory).appending(path: "Stickers", directoryHint: .isDirectory)
    }

    /// Newest first.
    func stickers() throws -> [Sticker] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        return try JSONDecoder().decode([Sticker].self, from: Data(contentsOf: index))
    }

    @discardableResult
    func add(_ image: CGImage, name: String) throws -> Sticker {
        var all = try stickers()
        let sticker = Sticker(id: UUID(), name: Self.normalized(name), format: image.hasAlpha ? .png : .jpeg)
        let files = [(imageURL(for: sticker), Self.maxPixels), (thumbnailURL(for: sticker), Self.thumbnailPixels)]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            for (url, pixels) in files {
                try Self.encode(image, maxPixels: pixels, as: sticker.format).write(to: url, options: .atomic)
            }
            all.insert(sticker, at: 0)
            try write(all)
        } catch {
            files.forEach { try? FileManager.default.removeItem(at: $0.0) }
            throw error
        }
        return sticker
    }

    func rename(_ id: Sticker.ID, to name: String) throws {
        var all = try stickers()
        guard let position = all.firstIndex(where: { $0.id == id }) else { return }
        all[position].name = Self.normalized(name)
        try write(all)
    }

    func remove(_ id: Sticker.ID) throws {
        var all = try stickers()
        guard let position = all.firstIndex(where: { $0.id == id }) else { return }
        let sticker = all.remove(at: position)
        // Update the list first, so the keyboard never shows a sticker without its picture.
        try write(all)
        for url in [imageURL(for: sticker), thumbnailURL(for: sticker)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func removeAll() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    func imageData(for sticker: Sticker) -> Data? {
        try? Data(contentsOf: imageURL(for: sticker))
    }

    func thumbnail(for sticker: Sticker) -> UIImage? {
        UIImage(contentsOfFile: thumbnailURL(for: sticker).path)
    }

    private func imageURL(for sticker: Sticker) -> URL {
        folder.appending(path: "\(sticker.id.uuidString).\(sticker.format.rawValue)")
    }

    private func thumbnailURL(for sticker: Sticker) -> URL {
        folder.appending(path: "\(sticker.id.uuidString)-thumbnail.\(sticker.format.rawValue)")
    }

    private func write(_ stickers: [Sticker]) throws {
        try JSONEncoder().encode(stickers).write(to: index, options: .atomic)
    }

    private static func normalized(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Sticker.defaultName : String(trimmed.prefix(60))
    }

    private static func encode(_ image: CGImage, maxPixels: Int, as format: Sticker.Format) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw Failure.unreadableImage
        }
        CGImageDestinationAddImage(destination, image, [
            // ImageIO would enlarge a smaller picture to fill the limit.
            kCGImageDestinationImageMaxPixelSize: min(maxPixels, max(image.width, image.height)),
            kCGImageDestinationLossyCompressionQuality: 0.9
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unreadableImage }
        return data as Data
    }

    /// Reads an upright image without decoding a full-size photo into memory.
    static func decode(_ data: Data, maxPixels: Int = maxPixels) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels
              ] as CFDictionary) else { throw Failure.unreadableImage }
        return image
    }
}

private extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }
}
