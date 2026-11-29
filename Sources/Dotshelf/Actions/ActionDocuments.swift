import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// PDFs and the reading of text.
extension ActionEngine {
    static func isPDF(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .pdf) == true
    }

    // MARK: Make PDF

    /// Pictures and PDFs joined into one PDF, in order, written into `folder`: "Name.pdf" for one thing,
    /// "Combined.pdf" for several. A picture gets a page of its own size; a PDF brings all its pages, with
    /// their links and notes.
    static func makePDF(_ urls: [URL], into folder: URL) throws -> URL {
        guard !urls.isEmpty else { throw ActionError.nothingToDo }
        let joined = PDFDocument()
        // A page belongs to the document it came from: those are kept until the new one is written.
        var kept: [PDFDocument] = []
        for url in urls {
            let document: PDFDocument
            if isPDF(url) {
                guard let opened = PDFDocument(url: url) else { throw ActionError.unreadable(url.path) }
                guard !opened.isLocked else { throw ActionError.locked(url.path) }
                document = opened
            } else {
                guard let made = PDFDocument(data: try page(forPicture: url)) else { throw ActionError.unreadable(url.path) }
                document = made
            }
            kept.append(document)
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                joined.insert(page, at: joined.pageCount)
            }
        }
        guard joined.pageCount > 0 else { throw ActionError.nothingToDo }
        let name = urls.count == 1 ? split(urls[0].lastPathComponent).stem : "Combined"
        let target = folder.appendingPathComponent(name + ".pdf")
        guard joined.write(to: target) else { throw ActionError.unwritable(target.path) }
        return withExtendedLifetime(kept) { target }
    }

    /// A one-page PDF of a picture: the page is the picture's own size (a pixel is a point, unless the file
    /// says how many pixels make an inch), the picture upright on it.
    ///
    /// The picture is handed to Quartz as it comes from the file, undecoded, so a JPEG goes into the PDF as
    /// the JPEG it is: no bigger, and not compressed a second time.
    static func page(forPicture url: URL) throws -> Data {
        let (source, info) = try openPicture(url)
        guard let image = CGImageSourceCreateImageAtIndex(source, info.index, nil) else { throw ActionError.unreadable(url.path) }
        let scale = 72 / info.dpi
        var box = CGRect(x: 0, y: 0, width: Double(info.size.width) * scale, height: Double(info.size.height) * scale)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw ActionError.unwritable("pdf") }
        context.beginPDFPage(nil)
        context.scaleBy(x: scale, y: scale)
        context.concatenate(uprightTransform(orientation: info.orientation, width: CGFloat(info.width), height: CGFloat(info.height)))
        context.draw(image, in: CGRect(x: 0, y: 0, width: info.width, height: info.height))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: Recognize text

    /// The text in pictures and PDFs, read on this Mac: nothing is sent anywhere. Each file's text in order,
    /// a blank line between files. Empty when there is none to read.
    static func recognizeText(in urls: [URL]) throws -> String {
        var parts: [String] = []
        for url in urls {
            let text = try autoreleasepool { try isPDF(url) ? text(inPDF: url) : read(VNImageRequestHandler(url: url, options: [:])) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
        }
        return parts.joined(separator: "\n\n")
    }

    private static func read(_ handler: VNImageRequestHandler) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// A page that has its text in it gives that text, exactly. A page that is only a picture of text (a
    /// scan) is drawn and read.
    private static func text(inPDF url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else { throw ActionError.unreadable(url.path) }
        guard !document.isLocked else { throw ActionError.locked(url.path) }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let text = try autoreleasepool { () -> String in
                let own = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !own.isEmpty { return own }
                guard let image = picture(of: page) else { return "" }
                return try read(VNImageRequestHandler(cgImage: image, options: [:]))
            }
            if !text.isEmpty { pages.append(text) }
        }
        return pages.joined(separator: "\n\n")
    }

    /// A page drawn on white, big enough to read small print from and no bigger than is useful.
    private static func picture(of page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        let turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(max(3, 2000 / max(size.width, size.height)), 4200 / max(size.width, size.height))
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }
}
