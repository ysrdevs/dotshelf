import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ImageFormat {
    var typeIdentifier: String {
        switch self {
        case .jpeg: return UTType.jpeg.identifier
        case .png: return UTType.png.identifier
        case .heic: return UTType.heic.identifier
        case .tiff: return UTType.tiff.identifier
        }
    }
}

/// How a picture is made smaller.
enum PictureResize: Equatable {
    /// To a share of its size: 0.5 is half as wide and half as tall.
    case scale(Double)
    /// To fit within this many pixels on its longer side. A picture that fits already is left alone.
    case fit(Int)

    /// The longer side afterwards, or nil when there is nothing to do.
    func longEdge(from long: Int) -> Int? {
        let wanted: Int
        switch self {
        case .scale(let share): wanted = max(Int((Double(long) * share).rounded()), 1)
        case .fit(let limit): wanted = limit
        }
        return wanted < long ? wanted : nil
    }
}

enum StitchDirection { case sideBySide, stacked }

/// Pictures: converting, resizing, cleaning, stitching. All through ImageIO.
extension ActionEngine {
    /// The kinds of picture file macOS can read here.
    static let readableImageTypes: Set<String> = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    static let writableImageTypes: Set<String> = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

    /// Formats a picture stays in when it is resized or cleaned. Anything else macOS can read but not
    /// sensibly write back (camera raw files, WebP, icons) becomes a JPEG, or a PNG when it has see-through parts.
    static let keptImageTypes: Set<String> = writableImageTypes.intersection([
        "public.jpeg", "public.png", "public.heic", "public.tiff", "com.compuserve.gif", "com.microsoft.bmp", "public.jpeg-2000", "public.avif",
    ])

    static func canWrite(_ format: ImageFormat) -> Bool { writableImageTypes.contains(format.typeIdentifier) }

    /// What is known about a picture file without decoding it.
    struct PictureInfo {
        var index: Int
        var type: String
        /// The size as stored, before the orientation is applied.
        var width: Int
        var height: Int
        /// 1 to 8, as EXIF counts: 1 is upright.
        var orientation: Int
        var hasAlpha: Bool
        var dpi: Double

        var turned: Bool { orientation >= 5 }
        /// The size as the picture is meant to be seen.
        var size: (width: Int, height: Int) { turned ? (height, width) : (width, height) }
        var longEdge: Int { max(width, height) }
    }

    static func openPicture(_ url: URL) throws -> (source: CGImageSource, info: PictureInfo) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source) as String? else {
            throw ActionError.unreadable(url.path)
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else {
            throw ActionError.unreadable(url.path)
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let dpi = properties[kCGImagePropertyDPIWidth] as? Double ?? 72
        return (source, PictureInfo(index: index, type: type, width: width, height: height, orientation: (1...8).contains(orientation) ? orientation : 1,
                                    hasAlpha: properties[kCGImagePropertyHasAlpha] as? Bool ?? false, dpi: dpi >= 1 ? dpi : 72))
    }

    /// The picture the right way up, at full size or made smaller.
    ///
    /// This is ImageIO's thumbnail path. Asked for a smaller size it decodes at a smaller size where the format
    /// allows (a JPEG at a half, a quarter or an eighth), so a 24 megapixel photo is never held whole in memory
    /// to make a small one. It applies the orientation and keeps the colour profile.
    static func upright(_ source: CGImageSource, _ info: PictureInfo, longEdge: Int? = nil) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longEdge ?? info.longEdge, info.longEdge),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, info.index, options as CFDictionary) else { throw ActionError.unreadable("picture") }
        return image
    }

    /// Everything the file says about the picture (camera, place, captions), for a copy whose pixels have
    /// been turned upright or made fewer: the orientation is set to upright and the size to the copy's own,
    /// which not every encoder corrects by itself.
    private static func metadata(_ source: CGImageSource, _ info: PictureInfo, for copy: CGImage) -> CGImageMetadata {
        guard let found = CGImageSourceCopyMetadataAtIndex(source, info.index, nil), let metadata = CGImageMetadataCreateMutableCopy(found) else { return CGImageMetadataCreateMutable() }
        CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber)
        CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifPixelXDimension, copy.width as CFNumber)
        CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifPixelYDimension, copy.height as CFNumber)
        return metadata
    }

    private static func encoding(_ type: String, quality: Double) -> [CFString: Any] {
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1)]
        // JPEG has no see-through: what was clear becomes white, as paper is, not black.
        if type == UTType.jpeg.identifier || type == "com.microsoft.bmp" { options[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1) }
        // A TIFF without this is every pixel written out in full.
        if type == UTType.tiff.identifier { options[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] }
        return options
    }

    private static func destination(_ url: URL, _ type: String) throws -> CGImageDestination {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else { throw ActionError.unwritable(url.path) }
        return destination
    }

    private static func finish(_ destination: CGImageDestination, _ url: URL) throws {
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw ActionError.unwritable(url.path)
        }
    }

    /// The format and extension a resized or cleaned copy of this picture is written in.
    static func keptFormat(for url: URL, _ info: PictureInfo) -> (type: String, ext: String) {
        if keptImageTypes.contains(info.type) {
            let own = split(url.lastPathComponent).ext
            return (info.type, own.isEmpty ? (UTType(info.type)?.preferredFilenameExtension ?? "img") : own)
        }
        return info.hasAlpha ? (UTType.png.identifier, "png") : (UTType.jpeg.identifier, "jpg")
    }

    // MARK: Convert

    /// A copy of the picture in another format, written into `folder`. Nil when it is in that format already.
    ///
    /// The copy looks the same: its colour profile is kept, and so is what the file says about the picture.
    /// A picture stored on its side is turned upright in the copy, so it looks right everywhere, including in
    /// formats and programs that take no notice of the orientation mark.
    static func convert(_ url: URL, to format: ImageFormat, quality: Double, into folder: URL) throws -> URL? {
        let (source, info) = try openPicture(url)
        guard info.type != format.typeIdentifier else { return nil }
        let target = folder.appendingPathComponent(join(split(url.lastPathComponent).stem, format.fileExtension))
        let destination = try destination(target, format.typeIdentifier)
        let options = encoding(format.typeIdentifier, quality: quality)
        if info.orientation == 1 {
            // Straight from the file: nothing is decoded here that the encoder does not ask for.
            CGImageDestinationAddImageFromSource(destination, source, info.index, options as CFDictionary)
        } else {
            let image = try upright(source, info)
            CGImageDestinationAddImageAndMetadata(destination, image, metadata(source, info, for: image), options as CFDictionary)
        }
        try finish(destination, target)
        return target
    }

    // MARK: Resize

    /// A smaller copy of the picture, written into `folder` as "Name 1280px.jpg". Nil when the picture is
    /// that small already: nothing is ever made bigger.
    static func resize(_ url: URL, _ how: PictureResize, quality: Double, into folder: URL) throws -> URL? {
        let (source, info) = try openPicture(url)
        guard let long = how.longEdge(from: info.longEdge) else { return nil }
        let image = try upright(source, info, longEdge: long)
        let format = keptFormat(for: url, info)
        let target = folder.appendingPathComponent(join("\(split(url.lastPathComponent).stem) \(max(image.width, image.height))px", format.ext))
        let destination = try destination(target, format.type)
        CGImageDestinationAddImageAndMetadata(destination, image, metadata(source, info, for: image), encoding(format.type, quality: quality) as CFDictionary)
        try finish(destination, target)
        return target
    }

    // MARK: Remove metadata

    /// A copy of the picture that says nothing about where, when, with what or by whom it was made: no EXIF,
    /// GPS, IPTC, XMP or maker notes. Written into `folder` as "Name clean.jpg".
    ///
    /// An upright JPEG, PNG or TIFF is copied without being decoded, so the picture itself is bit for bit the
    /// same. Anything else is drawn upright and encoded again, which carries nothing over but the pixels and
    /// their colour profile.
    static func removeMetadata(_ url: URL, quality: Double, into folder: URL) throws -> URL {
        let (source, info) = try openPicture(url)
        let format = keptFormat(for: url, info)
        let target = folder.appendingPathComponent(join("\(split(url.lastPathComponent).stem) clean", format.ext))
        let lossless: Set<String> = [UTType.jpeg.identifier, UTType.png.identifier, UTType.tiff.identifier]
        if info.orientation == 1, lossless.contains(info.type), CGImageSourceGetCount(source) == 1 {
            let destination = try destination(target, info.type)
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: CGImageMetadataCreateMutable(),
                kCGImageDestinationMergeMetadata: false,
                kCGImageMetadataShouldExcludeGPS: true,
                kCGImageMetadataShouldExcludeXMP: true,
            ]
            // Trusted only as far as it can be checked: anything left behind sends the picture the long way.
            if CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil), metadataLeft(in: target).isEmpty { return target }
            try? FileManager.default.removeItem(at: target)
        }
        let image: CGImage
        if info.orientation == 1 {
            guard let whole = CGImageSourceCreateImageAtIndex(source, info.index, nil) else { throw ActionError.unreadable(url.path) }
            image = whole
        } else {
            image = try upright(source, info)
        }
        let destination = try destination(target, format.type)
        CGImageDestinationAddImage(destination, image, encoding(format.type, quality: quality) as CFDictionary)
        try finish(destination, target)
        return target
    }

    /// What a picture file still says beyond its pixels, as names like "{GPS}" or "{TIFF}.Make". Empty for a
    /// clean file. Sizes, resolution and the like are not counted: they describe the picture, not its maker.
    static func metadataLeft(in url: URL) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return ["unreadable"] }
        let plain: [String: Set<String>] = [
            "{Exif}": ["PixelXDimension", "PixelYDimension", "ColorSpace", "ComponentsConfiguration", "ExifVersion", "FlashPixVersion"],
            "{TIFF}": ["Orientation", "ResolutionUnit", "XResolution", "YResolution", "Compression", "PhotometricInterpretation", "PlanarConfiguration", "TileLength", "TileWidth"],
            "{PNG}": ["InterlaceType", "Chromaticities", "Gamma", "sRGBIntent", "XPixelsPerMeter", "YPixelsPerMeter"],
            "{JFIF}": ["DensityUnit", "JFIFVersion", "XDensity", "YDensity", "IsProgressive"],
            "{GIF}": ["DelayTime", "UnclampedDelayTime", "LoopCount", "HasGlobalColorMap", "ImageColorMap"],
            "{HEICS}": ["DelayTime", "UnclampedDelayTime", "LoopCount"],
        ]
        var left = Set<String>()
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] ?? [:]
            for (name, value) in properties where name.hasPrefix("{") {
                guard let allowed = plain[name] else {
                    left.insert(name)
                    continue
                }
                for key in (value as? [String: Any] ?? [:]).keys where !allowed.contains(key) { left.insert("\(name).\(key)") }
            }
            if let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil), let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] {
                for tag in tags {
                    let prefix = (CGImageMetadataTagCopyPrefix(tag) as String?) ?? ""
                    let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
                    let fine = prefix == "iio" || (prefix == "exif" && plain["{Exif}"]!.contains(name)) || (prefix == "tiff" && plain["{TIFF}"]!.contains(name))
                    if !fine { left.insert("\(prefix):\(name)") }
                }
            }
        }
        return left.sorted()
    }

    // MARK: Stitch

    /// The pictures joined into one PNG, side by side or one above the other, in order. Written into `folder`
    /// as "Stitched.png".
    ///
    /// Pictures of different sizes are brought to the size of the smallest across the join (the shortest of
    /// them when side by side), so the edges line up and nothing is made bigger than it is.
    static func stitch(_ urls: [URL], _ direction: StitchDirection, into folder: URL) throws -> URL {
        guard urls.count >= 2 else { throw ActionError.nothingToDo }
        let pictures = try urls.map { try openPicture($0) }
        let sideBySide = direction == .sideBySide
        func across(_ info: PictureInfo) -> Int { sideBySide ? info.size.height : info.size.width }
        func along(_ info: PictureInfo) -> Int { sideBySide ? info.size.width : info.size.height }
        var shared = Double(pictures.map { across($0.info) }.min()!)
        func lengths() -> [Int] { pictures.map { max(Int((Double(along($0.info)) * shared / Double(across($0.info))).rounded()), 1) } }
        // A strip of many big pictures is brought down to a size that can be held and opened.
        let total = Double(lengths().reduce(0, +))
        let shrink = min(1, 32_000 / total, (120_000_000 / (total * shared)).squareRoot())
        if shrink < 1 { shared = max((shared * shrink).rounded(.down), 1) }
        let parts = lengths()
        let width = sideBySide ? parts.reduce(0, +) : Int(shared)
        let height = sideBySide ? Int(shared) : parts.reduce(0, +)

        let first = try upright(pictures[0].source, pictures[0].info, longEdge: 64)
        var space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let own = first.colorSpace, own.model == .rgb, own.supportsOutput { space = own }
        let clear = pictures.contains { $0.info.hasAlpha }
        let alpha: CGImageAlphaInfo = clear ? .premultipliedLast : .noneSkipLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue) else {
            throw ActionError.unwritable("stitch")
        }
        context.interpolationQuality = .high
        var offset = 0
        for (picture, length) in Swift.zip(pictures, parts) {
            try autoreleasepool {
                let wide = sideBySide ? length : Int(shared), tall = sideBySide ? Int(shared) : length
                let image = try upright(picture.source, picture.info, longEdge: max(wide, tall))
                // The context counts from the bottom; pictures are stacked from the top.
                let rect = sideBySide ? CGRect(x: offset, y: 0, width: wide, height: tall) : CGRect(x: 0, y: height - offset - tall, width: wide, height: tall)
                context.draw(image, in: rect)
                offset += length
            }
        }
        guard let image = context.makeImage() else { throw ActionError.unwritable("stitch") }
        let target = folder.appendingPathComponent("Stitched.png")
        let destination = try destination(target, UTType.png.identifier)
        CGImageDestinationAddImage(destination, image, nil)
        try finish(destination, target)
        return target
    }

    /// Turns the stored picture upright: maps a picture `width` by `height` as stored onto the page it is
    /// meant to be seen on, in Quartz's coordinates, which count from the bottom left.
    static func uprightTransform(orientation: Int, width: CGFloat, height: CGFloat) -> CGAffineTransform {
        switch orientation {
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0)
        case 3: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        case 4: return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        case 5: return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: height, ty: width)
        case 6: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
        case 7: return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        default: return .identity
        }
    }
}
