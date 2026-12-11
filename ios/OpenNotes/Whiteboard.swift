import SwiftUI
import PencilKit

/// Dot grid behind the whiteboard, drawn in tiles so it costs nothing however big the board gets.
final class DotGridView: UIView {
    static let spacing: CGFloat = 40
    final class Tiles: CATiledLayer {
        override class func fadeDuration() -> CFTimeInterval { 0 }
    }
    override class var layerClass: AnyClass { Tiles.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let tiles = layer as! CATiledLayer
        tiles.levelsOfDetail = 5
        tiles.levelsOfDetailBias = 2
        tiles.tileSize = CGSize(width: 512, height: 512)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let g = Self.spacing
        ctx.setFillColor(UIColor(red: 0.78, green: 0.81, blue: 0.86, alpha: 1).cgColor)
        var x = (rect.minX / g).rounded(.down) * g
        while x <= rect.maxX {
            var y = (rect.minY / g).rounded(.down) * g
            while y <= rect.maxY {
                ctx.fillEllipse(in: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2))
                y += g
            }
            x += g
        }
    }
}

/// The notebook's whiteboard: an endless canvas. When the view nears an edge, more room is
/// added there (on the left and top by moving everything over), so there is never a border.
@MainActor
final class WhiteboardController: InkController {
    private let grid = DotGridView()
    private var size = CGSize(width: 16000, height: 16000)
    private let margin: CGFloat = 3000            // keep at least this much board beyond the view
    private let grow: CGFloat = 8000              // multiple of the dot spacing, so the grid doesn't jump
    private var laidOut = false
    private var adjusting = false // moving the ink calls drawingChanged again
    let name: String

    init(notebook: Notebook, store: NotebookStore) {
        name = notebook.name
        super.init(store: store, notebookID: notebook.id, file: "whiteboard.data")
        container.backgroundColor = .white
        canvas.insertSubview(grid, at: 0)
        canvas.minimumZoomScale = 0.2
        canvas.maximumZoomScale = 5
        canvas.bouncesZoom = true
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.onLayout = { [weak self] in self?.firstLayout() }
        // fit an existing board's ink inside the board, with room around it
        let ink = canvas.drawing.bounds
        if !ink.isNull, !ink.isEmpty {
            size = CGSize(width: max(size.width, ink.maxX + 2 * margin), height: max(size.height, ink.maxY + 2 * margin))
        }
    }

    private func firstLayout() {
        guard !laidOut, canvas.bounds.width > 0 else { return }
        laidOut = true
        canvas.zoomScale = 1
        sync()
        // start on the ink, or in the middle of an empty board
        let ink = canvas.drawing.bounds
        let focus = ink.isNull || ink.isEmpty ? CGPoint(x: size.width / 2, y: size.height / 2) : CGPoint(x: ink.midX, y: ink.midY)
        canvas.contentOffset = CGPoint(x: focus.x - canvas.bounds.width / 2, y: focus.y - canvas.bounds.height / 2)
        ensureRoom()
    }

    private func sync() {
        canvas.contentSize = CGSize(width: size.width * canvas.zoomScale, height: size.height * canvas.zoomScale)
        follow(grid, size: size)
    }

    override func didZoom() { sync() }
    override func scrollingEnded() { ensureRoom() }
    override func drawingChanged() { if laidOut { ensureRoom() } }

    /// Adds board wherever the view (or the ink) comes within `margin` of an edge.
    private func ensureRoom() {
        guard !adjusting else { return }
        adjusting = true
        defer { adjusting = false }
        let z = canvas.zoomScale
        var view = CGRect(x: canvas.contentOffset.x / z, y: canvas.contentOffset.y / z,
                          width: canvas.bounds.width / z, height: canvas.bounds.height / z)
        let ink = canvas.drawing.bounds
        if !ink.isNull, !ink.isEmpty { view = view.union(ink) }
        let dx: CGFloat = view.minX < margin ? grow : 0
        let dy: CGFloat = view.minY < margin ? grow : 0
        if dx > 0 || dy > 0 { // room on the left/top: move all ink right/down and scroll along
            var drawing = canvas.drawing
            drawing.transform(using: CGAffineTransform(translationX: dx, y: dy))
            canvas.drawing = drawing
            canvas.undoManager?.removeAllActions() // old undo steps would put ink back at old positions
            refreshUndo()
            size.width += dx
            size.height += dy
        }
        if view.maxX + dx > size.width - margin { size.width += grow }
        if view.maxY + dy > size.height - margin { size.height += grow }
        let offset = CGPoint(x: canvas.contentOffset.x + dx * z, y: canvas.contentOffset.y + dy * z)
        sync()
        if dx > 0 || dy > 0 { canvas.contentOffset = offset }
    }

    /// A one-page PDF of everything on the board.
    override func exportPDF() -> URL? {
        let ink = canvas.drawing.bounds
        guard !ink.isNull, !ink.isEmpty else {
            errorMessage = "The whiteboard is empty."
            return nil
        }
        let area = ink.insetBy(dx: -40, dy: -40)
        let url = exportURL(name + " Whiteboard")
        let drawing = canvas.drawing
        do {
            try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: area.size)).writePDF(to: url) { ctx in
                ctx.beginPage()
                var image = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent { image = drawing.image(from: area, scale: 3) }
                image.draw(in: CGRect(origin: .zero, size: area.size))
            }
            return url
        } catch {
            errorMessage = "The PDF could not be made: \(error.localizedDescription)"
            return nil
        }
    }
}
