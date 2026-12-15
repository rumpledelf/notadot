import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ChatImage {
    let id = UUID()
    let png: Data
    let preview: NSImage

    private static func decode(_ source: CGImageSource, limit: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    init(data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
              let image = Self.decode(source, limit: 4096),
              let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              let small = Self.decode(source, limit: 512) else { throw AppError.message("Could not read this image.") }
        png = bytes
        preview = NSImage(cgImage: small, size: .zero)
    }

    static func file(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("Attachments").appendingPathComponent(id.uuidString + ".png")
    }

    private static let cache = NSCache<NSUUID, NSImage>()
    static func thumbnail(_ id: UUID, in directory: URL) -> NSImage? {
        if let cached = cache.object(forKey: id as NSUUID) { return cached }
        guard let source = CGImageSourceCreateWithURL(file(id, in: directory) as CFURL, nil),
              let small = decode(source, limit: 512) else { return nil }
        let image = NSImage(cgImage: small, size: .zero)
        cache.countLimit = 250
        cache.setObject(image, forKey: id as NSUUID)
        return image
    }

    func save(in directory: URL) throws {
        let url = Self.file(id, in: directory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try png.write(to: url, options: .atomic)
    }

    var input: [String: Any] { ["type": "image", "url": "data:image/png;base64," + png.base64EncodedString()] }
}

final class ChatTextView: NSTextView {
    var receive: ((Data) -> Void)?
    private let formats: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]
    func enableImages() {
        registerForDraggedTypes(registeredDraggedTypes + formats + [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
    }

    private func files(_ board: NSPasteboard) -> [URL] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL]) ?? []
    }

    private func promises(_ board: NSPasteboard) -> [NSFilePromiseReceiver] {
        let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        return receivers.filter { $0.fileTypes.contains { UTType($0)?.conforms(to: .image) == true } }
    }

    private func accepts(_ board: NSPasteboard) -> Bool {
        board.availableType(from: formats) != nil || !files(board).isEmpty || !promises(board).isEmpty
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        accepts(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        accepts(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        accepts(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        importImages(sender.draggingPasteboard) || super.performDragOperation(sender)
    }
    override func paste(_ sender: Any?) {
        if !importImages(.general) { super.paste(sender) }
    }

    func importImages(_ board: NSPasteboard) -> Bool {
        let urls = files(board)
        for url in urls { receive?((try? Data(contentsOf: url)) ?? Data()) }
        if !urls.isEmpty { return true }
        let pending = promises(board)
        for promise in pending {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            catch { receive?(Data()); continue }
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { [receive] url, error in
                defer { try? FileManager.default.removeItem(at: folder) }
                receive?(error == nil ? (try? Data(contentsOf: url)) ?? Data() : Data())
            }
        }
        if !pending.isEmpty { return true }
        guard let format = board.availableType(from: formats), let data = board.data(forType: format) else { return false }
        receive?(data)
        return true
    }
}
