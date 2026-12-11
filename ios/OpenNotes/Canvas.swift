import SwiftUI
import PencilKit

enum Tool: String, CaseIterable, Identifiable {
    case pen, pencil, highlighter, eraser, lasso
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .pencil: "pencil"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        case .lasso: "lasso"
        }
    }
}

/// The page backgrounds (paper, PDFs, pictures), drawn in tiles on background threads so even a
/// 200-page notebook stays light and re-renders sharply at every zoom level.
final class PageBackgroundView: UIView {
    final class Tiles: CATiledLayer {
        override class func fadeDuration() -> CFTimeInterval { 0 } // no tile fade-in: feels instant
    }
    override class var layerClass: AnyClass { Tiles.self }

    let renderer: PageRenderer
    private let lock = NSLock()
    private var pages: [Page] = []
    private var paper = Paper.lined

    init(renderer: PageRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        let tiles = layer as! CATiledLayer
        tiles.levelsOfDetail = 4
        tiles.levelsOfDetailBias = 3
        tiles.tileSize = CGSize(width: 512, height: 512)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ pages: [Page], paper: Paper) {
        lock.lock()
        self.pages = pages
        self.paper = paper
        lock.unlock()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        lock.lock()
        let pages = self.pages, paper = self.paper
        lock.unlock()
        for (page, r) in zip(pages, Layout.rects(pages)) where r.intersects(rect) {
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: UIColor.black.withAlphaComponent(0.12).cgColor)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(r)
            ctx.setShadow(offset: .zero, blur: 0)
            renderer.draw(page, paper: paper, in: r, ctx: ctx)
        }
    }
}

final class NotesCanvasView: PKCanvasView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Owns the PencilKit canvas for one open notebook and everything done to it.
@MainActor
final class CanvasController: NSObject, ObservableObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
    @Published var notebook: Notebook
    @Published var tool = Tool.pen { didSet { applyTool() } }
    @Published var color = Theme.inks[0] { didSet { applyTool() } }
    @Published var width: CGFloat = 3 { didSet { applyTool() } }
    @Published var fingerDraws = false { didSet { canvas.drawingPolicy = fingerDraws ? .anyInput : .pencilOnly } }
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var isPlacing = false
    @Published var pictureMenu: (page: Int, image: UUID)?
    @Published var errorMessage: String?

    let canvas = NotesCanvasView()
    let container = UIView() // grey desk behind the pages; the canvas itself must stay transparent
    private let store: NotebookStore
    private let background: PageBackgroundView
    private let overlay = UIView() // holds a picture while it's being placed
    private var placing: (view: UIImageView, file: String?)?
    private var toolBeforeSqueeze: Tool?
    private var lastWidth: CGFloat = 0
    private var saveTask: Task<Void, Never>?

    init(notebook: Notebook, store: NotebookStore) {
        self.notebook = notebook
        self.store = store
        background = PageBackgroundView(renderer: PageRenderer(folder: store.folder(notebook.id)))
        super.init()

        canvas.drawing = store.drawing(for: notebook.id)
        canvas.delegate = self
        canvas.drawingPolicy = .pencilOnly          // palm rejection: Pencil draws, fingers scroll and zoom
        container.overrideUserInterfaceStyle = .light // paper stays white and ink colours stay true in Dark Mode
        container.backgroundColor = .systemGray5
        canvas.frame = container.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(canvas)
        // PencilKit paints its background colour over everything under the ink, so it must be
        // clear for the page backgrounds (paper, PDFs, pictures) behind it to show.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.alwaysBounceVertical = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInset = UIEdgeInsets(top: 72, left: 0, bottom: 40, right: 0) // room for the tool palette
        canvas.insertSubview(background, at: 0)
        canvas.addSubview(overlay)
        overlay.isUserInteractionEnabled = false
        canvas.onLayout = { [weak self] in self?.layoutIfWidthChanged() }

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        canvas.addInteraction(pencil)

        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        press.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)] // a finger, so the Pencil keeps drawing
        canvas.addGestureRecognizer(press)

        background.show(notebook.pages, paper: notebook.paper)
        applyTool()
    }

    // MARK: Tools

    private func applyTool() {
        switch tool {
        case .pen: canvas.tool = PKInkingTool(.monoline, color: color, width: width)
        case .pencil: canvas.tool = PKInkingTool(.pen, color: color, width: width * 1.6)
        case .highlighter: canvas.tool = PKInkingTool(.marker, color: color == .black ? .systemYellow : color, width: width * 6)
        case .eraser: canvas.tool = PKEraserTool(.bitmap, width: width * 5)
        case .lasso: canvas.tool = PKLassoTool()
        }
    }

    /// Apple Pencil Pro squeeze: erase while squeezing, back to the previous tool on release.
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        switch squeeze.phase {
        case .began:
            guard toolBeforeSqueeze == nil else { return }
            toolBeforeSqueeze = tool
            tool = .eraser
        case .ended, .cancelled:
            if let previous = toolBeforeSqueeze { tool = previous }
            toolBeforeSqueeze = nil
        default:
            break
        }
    }

    func undo() { canvas.undoManager?.undo(); refreshUndo() }
    func redo() { canvas.undoManager?.redo(); refreshUndo() }
    private func refreshUndo() {
        canUndo = canvas.undoManager?.canUndo ?? false
        canRedo = canvas.undoManager?.canRedo ?? false
    }

    // MARK: Layout and zoom

    private func layoutIfWidthChanged() {
        let w = canvas.bounds.width
        guard w > 0, w != lastWidth else { return }
        let first = lastWidth == 0
        lastWidth = w
        let fit = w / Layout.contentWidth // the page fills the width at the smallest zoom
        canvas.minimumZoomScale = fit
        canvas.maximumZoomScale = fit * 5
        canvas.zoomScale = fit
        syncContent()
        if first { canvas.contentOffset = CGPoint(x: 0, y: -canvas.adjustedContentInset.top) }
    }

    /// PencilKit zooms the ink itself; the page views and content size follow the zoom here.
    private func syncContent() {
        let z = canvas.zoomScale
        let size = CGSize(width: Layout.contentWidth, height: Layout.contentHeight(notebook.pages))
        canvas.contentSize = CGSize(width: size.width * z, height: size.height * z)
        for v in [background, overlay] as [UIView] {
            v.transform = .identity
            v.bounds = CGRect(origin: .zero, size: size)
            v.transform = CGAffineTransform(scaleX: z, y: z)
            v.center = CGPoint(x: size.width * z / 2, y: size.height * z / 2)
        }
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { syncContent() }

    /// The page in the middle of the screen.
    var currentPage: Int {
        let mid = (canvas.contentOffset.y + canvas.bounds.height / 2) / canvas.zoomScale
        let rects = Layout.rects(notebook.pages)
        return rects.firstIndex { mid <= $0.maxY + Layout.gap / 2 } ?? rects.count - 1
    }

    // MARK: Saving

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        refreshUndo()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveDrawing()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        saveDrawing()
    }

    private func saveDrawing() {
        do { try store.saveDrawing(canvas.drawing, for: notebook.id) }
        catch { errorMessage = "Your latest ink could not be saved: \(error.localizedDescription)" }
    }

    func saveNotebook() {
        do { notebook = try store.save(notebook) }
        catch { errorMessage = "This notebook could not be saved: \(error.localizedDescription)" }
    }

    // MARK: Pages

    private func pagesChanged() {
        background.show(notebook.pages, paper: notebook.paper)
        syncContent()
        canvas.undoManager?.removeAllActions() // ink undo steps don't survive pages moving under them
        refreshUndo()
        saveNotebook()
    }

    func setPaper(_ paper: Paper) {
        notebook.paper = paper
        pagesChanged()
    }

    /// Moves ink below `y` by `dy`, dropping strokes whose middle falls in `removing`.
    private func shiftInk(below y: CGFloat, by dy: CGFloat, removing: ClosedRange<CGFloat>? = nil) {
        var drawing = canvas.drawing
        drawing.strokes = drawing.strokes.compactMap { stroke in
            let mid = stroke.renderBounds.midY
            if let removing, removing.contains(mid) { return nil }
            guard mid > y else { return stroke }
            var moved = stroke
            moved.transform = stroke.transform.concatenating(CGAffineTransform(translationX: 0, y: dy))
            return moved
        }
        canvas.drawing = drawing
    }

    func insertPages(_ pages: [Page], after index: Int) {
        let r = Layout.rects(notebook.pages)[index]
        shiftInk(below: r.maxY + Layout.gap / 2, by: pages.reduce(0) { $0 + $1.height + Layout.gap })
        notebook.pages.insert(contentsOf: pages, at: index + 1)
        pagesChanged()
        scroll(toPage: index + 1)
    }

    func addPage() { insertPages([Page()], after: currentPage) }

    func addPDF(_ url: URL) {
        do { insertPages(try store.importPDF(url, into: notebook.id), after: currentPage) }
        catch { errorMessage = error.localizedDescription }
    }

    func deletePage(_ index: Int) {
        guard notebook.pages.count > 1 else { return }
        let r = Layout.rects(notebook.pages)[index]
        shiftInk(below: r.maxY + Layout.gap / 2, by: -(r.height + Layout.gap), removing: (r.minY - Layout.gap / 2)...(r.maxY + Layout.gap / 2))
        notebook.pages.remove(at: index)
        pagesChanged()
    }

    private func scroll(toPage index: Int) {
        let r = Layout.rects(notebook.pages)[index]
        let y = min(r.minY * canvas.zoomScale - canvas.contentInset.top, canvas.contentSize.height - canvas.bounds.height + canvas.contentInset.bottom)
        canvas.setContentOffset(CGPoint(x: canvas.contentOffset.x, y: max(-canvas.contentInset.top, y)), animated: true)
    }

    // MARK: Pictures

    /// Shows a picture over the page in the middle of the screen; drag to move, pinch to resize.
    func beginPlacing(_ image: UIImage, frame: CGRect? = nil, file: String? = nil) {
        finishPlacing(keep: false)
        let page = Layout.rects(notebook.pages)[currentPage]
        var w = page.width * 0.5, h = w * image.size.height / image.size.width
        if h > page.height * 0.6 { h = page.height * 0.6; w = h * image.size.width / image.size.height }
        let midY = (canvas.contentOffset.y + canvas.bounds.height / 2) / canvas.zoomScale
        let view = UIImageView(image: image)
        view.frame = frame ?? CGRect(x: page.midX - w / 2, y: min(max(page.minY, midY - h / 2), page.maxY - h), width: w, height: h)
        view.isUserInteractionEnabled = true
        view.layer.borderColor = UIColor.tintColor.cgColor
        view.layer.borderWidth = 3
        view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(movePicture(_:))))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(resizePicture(_:))))
        overlay.addSubview(view)
        overlay.isUserInteractionEnabled = true
        canvas.bringSubviewToFront(overlay)
        canvas.drawingGestureRecognizer.isEnabled = false
        canvas.panGestureRecognizer.isEnabled = false
        canvas.pinchGestureRecognizer?.isEnabled = false
        placing = (view, file)
        isPlacing = true
    }

    @objc private func movePicture(_ g: UIPanGestureRecognizer) {
        guard let v = g.view else { return }
        let t = g.translation(in: overlay)
        v.center = CGPoint(x: v.center.x + t.x, y: v.center.y + t.y)
        g.setTranslation(.zero, in: overlay)
    }

    @objc private func resizePicture(_ g: UIPinchGestureRecognizer) {
        guard let v = g.view else { return }
        let w = max(60, v.bounds.width * g.scale)
        v.bounds.size = CGSize(width: w, height: w * v.bounds.height / v.bounds.width)
        g.scale = 1
    }

    func finishPlacing(keep: Bool) {
        guard let current = placing else { return }
        let view = current.view, existing = current.file
        placing = nil
        isPlacing = false
        view.removeFromSuperview()
        overlay.isUserInteractionEnabled = false
        canvas.drawingGestureRecognizer.isEnabled = true
        canvas.panGestureRecognizer.isEnabled = true
        canvas.pinchGestureRecognizer?.isEnabled = true
        guard keep, let image = view.image else { return }
        let rects = Layout.rects(notebook.pages)
        let index = rects.firstIndex { $0.insetBy(dx: 0, dy: -Layout.gap / 2).contains(view.center) } ?? currentPage
        do {
            let file = try existing ?? store.saveImage(image, into: notebook.id)
            notebook.pages[index].images.append(PlacedImage(file: file, frame: view.frame.offsetBy(dx: -rects[index].minX, dy: -rects[index].minY)))
            pagesChanged()
        } catch {
            errorMessage = "The picture could not be saved: \(error.localizedDescription)"
        }
    }

    /// Long-press a placed picture with a finger to move or delete it.
    @objc private func longPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, !isPlacing else { return }
        let p = g.location(in: background)
        for (i, r) in Layout.rects(notebook.pages).enumerated() where r.contains(p) {
            if let img = notebook.pages[i].images.last(where: { $0.frame.offsetBy(dx: r.minX, dy: r.minY).contains(p) }) {
                pictureMenu = (i, img.id)
            }
        }
    }

    func movePicture(page: Int, id: UUID) {
        guard let k = notebook.pages[page].images.firstIndex(where: { $0.id == id }) else { return }
        let img = notebook.pages[page].images.remove(at: k)
        pagesChanged()
        if let image = background.renderer.image(img.file) {
            beginPlacing(image, frame: img.frame.offsetBy(dx: Layout.rects(notebook.pages)[page].minX, dy: Layout.rects(notebook.pages)[page].minY), file: img.file)
        }
    }

    func deletePicture(page: Int, id: UUID) {
        notebook.pages[page].images.removeAll { $0.id == id }
        pagesChanged()
    }

    // MARK: Export

    /// A PDF of the whole notebook: page backgrounds as vectors, ink at 3x.
    func exportPDF() -> URL? {
        let safeName = notebook.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent((safeName.isEmpty ? "Notes" : safeName) + ".pdf")
        let pages = notebook.pages, paper = notebook.paper, drawing = canvas.drawing
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: Layout.pageWidth, height: Layout.a4Height))
        do {
            try renderer.writePDF(to: url) { ctx in
                for (page, r) in zip(pages, Layout.rects(pages)) {
                    let bounds = CGRect(origin: .zero, size: r.size)
                    ctx.beginPage(withBounds: bounds, pageInfo: [:])
                    background.renderer.draw(page, paper: paper, in: bounds, ctx: ctx.cgContext)
                    var ink = UIImage()
                    UITraitCollection(userInterfaceStyle: .light).performAsCurrent { ink = drawing.image(from: r, scale: 3) }
                    ink.draw(in: bounds)
                }
            }
            return url
        } catch {
            errorMessage = "The PDF could not be made: \(error.localizedDescription)"
            return nil
        }
    }
}

struct CanvasRepresentable: UIViewRepresentable {
    let controller: CanvasController
    func makeUIView(context: Context) -> UIView { controller.container }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
