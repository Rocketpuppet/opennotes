import SwiftUI
import PencilKit

final class NotesCanvasView: PKCanvasView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// What the journal and the whiteboard share: tools, Pencil squeeze, undo, saving, and
/// clean-up of each finished stroke (stabilizer, highlighter kept under ink).
@MainActor
class InkController: NSObject, ObservableObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
    static let stabilizerKey = "stabilizer" // 0 off, 1 light, 2 strong

    @Published var tool = Tool.pen { didSet { applyTool() } }
    @Published var color = Theme.inks[0] { didSet { applyTool() } }
    @Published var width: CGFloat = 3 { didSet { applyTool() } }
    @Published var fingerDraws = false { didSet { canvas.drawingPolicy = fingerDraws ? .anyInput : .pencilOnly } }
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var errorMessage: String?

    let canvas = NotesCanvasView()
    let container = UIView() // shows behind the canvas, which must stay transparent
    let store: NotebookStore
    let notebookID: UUID
    private let file: String
    private var toolBeforeSqueeze: Tool?
    private var saveTask: Task<Void, Never>?
    private var strokeCount = 0

    init(store: NotebookStore, notebookID: UUID, file: String) {
        self.store = store
        self.notebookID = notebookID
        self.file = file
        super.init()
        canvas.drawing = store.drawing(for: notebookID, file: file)
        strokeCount = canvas.drawing.strokes.count
        canvas.delegate = self
        canvas.drawingPolicy = .pencilOnly            // palm rejection: Pencil draws, fingers scroll and zoom
        container.overrideUserInterfaceStyle = .light // paper stays white and ink colours stay true in Dark Mode
        canvas.frame = container.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(canvas)
        // PencilKit paints its background colour over everything under the ink, so it must be
        // clear for the page and grid views behind it to show.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        canvas.addInteraction(pencil)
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
    func refreshUndo() {
        canUndo = canvas.undoManager?.canUndo ?? false
        canRedo = canvas.undoManager?.canRedo ?? false
    }

    // MARK: Drawing changes

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        cleanUpNewStroke()
        refreshUndo()
        drawingChanged()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveDrawing()
        }
    }

    /// Runs once per finished stroke: stabilizes it and keeps highlighter strokes under ink.
    private func cleanUpNewStroke() {
        let strokes = canvas.drawing.strokes
        let isNew = strokes.count == strokeCount + 1
        strokeCount = strokes.count
        let replaying = canvas.undoManager?.isUndoing == true || canvas.undoManager?.isRedoing == true // already cleaned
        guard isNew, !replaying, [.pen, .pencil, .highlighter].contains(tool), var stroke = strokes.last else { return }

        let points = Array(stroke.path)
        let before = points.map(\.location)
        let level = UserDefaults.standard.object(forKey: Self.stabilizerKey) as? Int ?? 1
        let after = Stabilizer.process(before, strength: level)
        var changed = after != before
        if changed {
            stroke.path = PKStrokePath(controlPoints: zip(points, after).map { p, at in
                PKStrokePoint(location: at, timeOffset: p.timeOffset, size: p.size, opacity: p.opacity,
                              force: p.force, azimuth: p.azimuth, altitude: p.altitude)
            }, creationDate: stroke.path.creationDate)
        }
        var all = strokes
        all[all.count - 1] = stroke
        let isMarker = { (s: PKStroke) in s.ink.inkType == .marker }
        if isMarker(stroke), all.dropLast().contains(where: { !isMarker($0) }) {
            all = all.filter(isMarker) + all.filter { !isMarker($0) } // highlighter always sits under ink
            changed = true
        }
        guard changed else { return }
        var drawing = canvas.drawing
        drawing.strokes = all
        canvas.drawing = drawing // calls back into this method; the stroke count is unchanged, so it's skipped
    }

    /// Hooks for the journal and whiteboard.
    func drawingChanged() {}
    func didZoom() {}
    func scrollingEnded() {}
    func exportPDF() -> URL? { nil }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { didZoom() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { scrollingEnded() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollingEnded() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { scrollingEnded() } }

    /// Sizes a view that lives in canvas coordinates (pages, grid) to follow the zoom.
    func follow(_ v: UIView, size: CGSize) {
        let z = canvas.zoomScale
        v.transform = .identity
        v.bounds = CGRect(origin: .zero, size: size)
        v.transform = CGAffineTransform(scaleX: z, y: z)
        v.center = CGPoint(x: size.width * z / 2, y: size.height * z / 2)
    }

    // MARK: Saving

    func saveNow() {
        saveTask?.cancel()
        saveDrawing()
    }

    private func saveDrawing() {
        do { try store.saveDrawing(canvas.drawing, for: notebookID, file: file) }
        catch { errorMessage = "Your latest ink could not be saved: \(error.localizedDescription)" }
    }

    /// A temp file URL for an export, named after the notebook.
    func exportURL(_ name: String) -> URL {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        return FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "Notes" : safe) + ".pdf")
    }
}
