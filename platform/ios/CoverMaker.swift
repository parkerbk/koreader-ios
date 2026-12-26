//
// CoverMaker.swift
//
// Makes the library's cover files on another thread: decoding and scaling a
// cover takes longer than all else there is to do for a new book, and it used to
// hold up the app. Lua hands over the image as it is in the book, or a file, and
// hears back as an event for "covers" (see frontend/apps/filemanager/nativelibrary.lua).
//

import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers

private enum CoverMaker {
    static let largest = CGSize(width: 600, height: 900)
    /// One at a time: decoded covers are large.
    static let queue = DispatchQueue(label: "covers", qos: .utility)

    static func make(id: String, out: String, from image: @escaping @Sendable () -> CGImage?) {
        queue.async {
            let made = autoreleasepool { image().map { write($0, to: out) } ?? false }
            DispatchQueue.main.async { postScreenEvent("covers", "made", ["id": id, "ok": made]) }
        }
    }

    /// Nil when it isn't an image iOS can read, such as an SVG.
    static func source(_ data: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0 else { return nil }
        return source
    }

    static func scaled(_ source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 else { return nil }
        let scale = min(largest.width / width, largest.height / height, 1)
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int((max(width, height) * scale).rounded()),
        ] as CFDictionary)
    }

    static func firstPage(_ path: String) -> CGImage? {
        guard let document = PDFDocument(url: URL(fileURLWithPath: path)), !document.isLocked,
              let page = document.page(at: 0) else { return nil }
        return page.thumbnail(of: largest, for: .cropBox).cgImage
    }

    static func write(_ image: CGImage, to path: String) -> Bool {
        // JPEG has no transparency, and black behind a cover isn't what was meant.
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        let data = NSMutableData()
        guard let flat = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return false }
        return data.write(toFile: path, atomically: true)
    }
}

/// Makes the cover file `out` from an image in memory, which is copied. Returns
/// false when iOS can't read it. `id` comes back with the event.
@_cdecl("ko_ios_cover_from_data")
public func ko_ios_cover_from_data(_ id: UnsafePointer<CChar>, _ out: UnsafePointer<CChar>, _ data: UnsafeRawPointer, _ size: Int) -> Bool {
    let copy = Data(bytes: data, count: size)
    guard CoverMaker.source(copy) != nil else { return false }
    CoverMaker.make(id: String(cString: id), out: String(cString: out)) {
        CoverMaker.source(copy).flatMap(CoverMaker.scaled)
    }
    return true
}

/// The same from a file: an image, or a PDF's first page.
@_cdecl("ko_ios_cover_from_file")
public func ko_ios_cover_from_file(_ id: UnsafePointer<CChar>, _ out: UnsafePointer<CChar>, _ path: UnsafePointer<CChar>) {
    let path = String(cString: path)
    CoverMaker.make(id: String(cString: id), out: String(cString: out)) {
        if path.lowercased().hasSuffix(".pdf") { return CoverMaker.firstPage(path) }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return CoverMaker.source(data).flatMap(CoverMaker.scaled)
    }
}
