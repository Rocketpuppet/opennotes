import SwiftUI
import PencilKit

enum Paper: String, Codable, CaseIterable, Identifiable {
    case lined, grid, dots, blank
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// A picture on a page. `frame` is in page coordinates (origin at the page's top-left).
struct PlacedImage: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: String
    var frame: CGRect
}

struct Page: Codable, Identifiable, Equatable {
    var id = UUID()
    var height: CGFloat = Layout.a4Height
    var pdf: String? = nil   // file name of an imported PDF in the notebook's folder
    var pdfPage = 1          // 1-based page number within that PDF
    var images: [PlacedImage] = []
}

struct Notebook: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var cover = 0
    var paper = Paper.lined
    var pages = [Page()]
    var updated = Date()
}

/// Every notebook is one tall PencilKit canvas with its pages stacked top to bottom.
enum Layout {
    static let pageWidth: CGFloat = 820
    static let a4Height: CGFloat = pageWidth * 1.4142
    static let gap: CGFloat = 28
    static let contentWidth = pageWidth + 2 * gap

    static func rects(_ pages: [Page]) -> [CGRect] {
        var y = gap
        return pages.map { p in
            defer { y += p.height + gap }
            return CGRect(x: gap, y: y, width: pageWidth, height: p.height)
        }
    }
    static func contentHeight(_ pages: [Page]) -> CGFloat { pages.reduce(gap) { $0 + $1.height + gap } }
}

enum Theme {
    static let covers: [Color] = [.indigo, .blue, .teal, .green, .orange, .pink, .red, .purple]
    static let inks: [UIColor] = [.black, .systemBlue, .systemRed, .systemGreen, .systemPurple, .systemOrange]
}

enum NotesError: LocalizedError {
    case badPDF
    var errorDescription: String? { "That file could not be opened as a PDF." }
}

/// Notebooks live in Documents/Notebooks/<id>/ as notebook.json, drawing.data, whiteboard.data and the PDFs and
/// pictures they use. Documents is shared with the Files app, which doubles as backup.
@MainActor
final class NotebookStore: ObservableObject {
    @Published private(set) var notebooks: [Notebook] = []
    private let root: URL
    private let fm = FileManager.default

    init() {
        root = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Notebooks", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        notebooks = dirs.compactMap { dir in
            (try? Data(contentsOf: dir.appendingPathComponent("notebook.json"))).flatMap { try? JSONDecoder().decode(Notebook.self, from: $0) }
        }.sorted { $0.updated > $1.updated }
    }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    @discardableResult
    func save(_ notebook: Notebook) throws -> Notebook {
        var nb = notebook
        nb.updated = Date()
        try fm.createDirectory(at: folder(nb.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(nb).write(to: folder(nb.id).appendingPathComponent("notebook.json"), options: .atomic)
        notebooks.removeAll { $0.id == nb.id }
        notebooks.insert(nb, at: 0)
        return nb
    }

    func delete(_ nb: Notebook) {
        try? fm.removeItem(at: folder(nb.id))
        notebooks.removeAll { $0.id == nb.id }
    }

    /// Ink files: drawing.data (journal) and whiteboard.data.
    func drawing(for id: UUID, file: String) -> PKDrawing {
        (try? Data(contentsOf: folder(id).appendingPathComponent(file))).flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
    }

    func saveDrawing(_ drawing: PKDrawing, for id: UUID, file: String) throws {
        try fm.createDirectory(at: folder(id), withIntermediateDirectories: true)
        try drawing.dataRepresentation().write(to: folder(id).appendingPathComponent(file), options: .atomic)
    }

    /// Copies a PDF into the notebook's folder and returns one page per PDF page.
    func importPDF(_ url: URL, into id: UUID) throws -> [Page] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try fm.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let name = UUID().uuidString + ".pdf"
        let dest = folder(id).appendingPathComponent(name)
        try fm.copyItem(at: url, to: dest)
        guard let doc = CGPDFDocument(dest as CFURL), doc.numberOfPages > 0 else {
            try? fm.removeItem(at: dest)
            throw NotesError.badPDF
        }
        return (1...doc.numberOfPages).compactMap { n in
            guard let page = doc.page(at: n) else { return nil }
            let size = PageRenderer.size(of: page)
            return Page(height: (Layout.pageWidth * size.height / size.width).rounded(), pdf: name, pdfPage: n)
        }
    }

    /// Saves a picture (longest side at most 2048 px) into the notebook's folder; returns its file name.
    func saveImage(_ image: UIImage, into id: UUID) throws -> String {
        let k = min(1, 2048 / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * k).rounded(), height: (image.size.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        let alpha = image.cgImage?.alphaInfo ?? CGImageAlphaInfo.none
        let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(alpha)
        let name = UUID().uuidString + (hasAlpha ? ".png" : ".jpg")
        guard let data = hasAlpha ? small.pngData() : small.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
        try fm.createDirectory(at: folder(id), withIntermediateDirectories: true)
        try data.write(to: folder(id).appendingPathComponent(name), options: .atomic)
        return name
    }
}

/// Draws a page's paper, PDF and pictures. Thread-safe: canvas tiles render on background threads.
final class PageRenderer: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private var pdfs: [String: CGPDFDocument] = [:]
    private let images = NSCache<NSString, UIImage>()

    init(folder: URL) { self.folder = folder }

    static func size(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.mediaBox)
        return abs(Int(page.rotationAngle)) % 180 == 90 ? CGSize(width: box.height, height: box.width) : box.size
    }

    func image(_ file: String) -> UIImage? {
        if let img = images.object(forKey: file as NSString) { return img }
        guard let img = UIImage(contentsOfFile: folder.appendingPathComponent(file).path) else { return nil }
        images.setObject(img, forKey: file as NSString)
        return img
    }

    func draw(_ page: Page, paper: Paper, in rect: CGRect, ctx: CGContext) {
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(rect)
        if let pdf = page.pdf {
            drawPDF(pdf, number: page.pdfPage, in: rect, ctx: ctx)
        } else {
            drawPaper(paper, in: rect, ctx: ctx)
        }
        for img in page.images {
            image(img.file)?.draw(in: img.frame.offsetBy(dx: rect.minX, dy: rect.minY))
        }
    }

    private func drawPDF(_ file: String, number: Int, in rect: CGRect, ctx: CGContext) {
        lock.lock() // one PDF draw at a time: CGPDFDocument isn't documented as safe to draw concurrently
        defer { lock.unlock() }
        if pdfs[file] == nil { pdfs[file] = CGPDFDocument(folder.appendingPathComponent(file) as CFURL) }
        guard let page = pdfs[file]?.page(at: number) else { return }
        let size = Self.size(of: page), s = rect.width / size.width
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: s, y: -s)
        // getDrawingTransform never scales up, so map into the page's own size and scale ourselves.
        ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }

    private func drawPaper(_ paper: Paper, in r: CGRect, ctx: CGContext) {
        let g: CGFloat = 41
        ctx.saveGState()
        ctx.setLineWidth(1.2)
        ctx.setStrokeColor(UIColor(red: 0.81, green: 0.86, blue: 0.93, alpha: 1).cgColor)
        switch paper {
        case .lined:
            var y = r.minY + 123
            while y < r.maxY { ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y)); y += g }
            ctx.strokePath()
            ctx.setStrokeColor(UIColor(red: 0.95, green: 0.72, blue: 0.72, alpha: 1).cgColor)
            ctx.move(to: CGPoint(x: r.minX + 99, y: r.minY))
            ctx.addLine(to: CGPoint(x: r.minX + 99, y: r.maxY))
            ctx.strokePath()
        case .grid:
            var x = r.minX + g
            while x < r.maxX { ctx.move(to: CGPoint(x: x, y: r.minY)); ctx.addLine(to: CGPoint(x: x, y: r.maxY)); x += g }
            var y = r.minY + g
            while y < r.maxY { ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y)); y += g }
            ctx.strokePath()
        case .dots:
            ctx.setFillColor(UIColor(red: 0.67, green: 0.72, blue: 0.80, alpha: 1).cgColor)
            var x = r.minX + g
            while x < r.maxX {
                var y = r.minY + g
                while y < r.maxY { ctx.fillEllipse(in: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)); y += g }
                x += g
            }
        case .blank:
            break
        }
        ctx.restoreGState()
    }
}
