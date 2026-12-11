import SwiftUI
import PhotosUI

struct EditorView: View {
    enum Area: String { case journal = "Journal", whiteboard = "Whiteboard" }

    @StateObject private var c: CanvasController         // the journal
    @StateObject private var board: WhiteboardController // the whiteboard
    @State private var area = Area.journal
    @AppStorage(InkController.stabilizerKey) private var stabilizer = 1
    @Environment(\.scenePhase) private var scenePhase
    @State private var addingPDF = false
    @State private var pickingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var shared: SharedFile?
    @State private var pageToDelete: Int?

    init(notebook: Notebook, store: NotebookStore) {
        _c = StateObject(wrappedValue: CanvasController(notebook: notebook, store: store))
        _board = StateObject(wrappedValue: WhiteboardController(notebook: notebook, store: store))
    }

    private var ink: InkController { area == .journal ? c : board }

    var body: some View {
        Group {
            if area == .journal { CanvasRepresentable(controller: c) } else { CanvasRepresentable(controller: board) }
        }
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                ToolPalette(c: ink)
                    .padding(.top, 8)
                    .opacity(c.isPlacing && area == .journal ? 0 : 1)
            }
            .overlay(alignment: .bottom) {
                if c.isPlacing { placingBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: c.isPlacing)
            .navigationTitle(c.notebook.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .fileImporter(isPresented: $addingPDF, allowedContentTypes: [.pdf]) { result in
                if case .success(let url) = result { c.addPDF(url) }
            }
            .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        c.beginPlacing(image)
                    }
                    photo = nil
                }
            }
            .sheet(item: $shared) { ShareSheet(url: $0.url) }
            .confirmationDialog(pageToDelete.map { "Delete page \($0 + 1)?" } ?? "", isPresented: Binding(get: { pageToDelete != nil }, set: { if !$0 { pageToDelete = nil } }),
                                titleVisibility: .visible, presenting: pageToDelete) { index in
                Button("Delete Page", role: .destructive) { c.deletePage(index) }
            } message: { _ in
                Text("Its ink and pictures will be removed. This can't be undone.")
            }
            .confirmationDialog("Picture", isPresented: Binding(get: { c.pictureMenu != nil }, set: { if !$0 { c.pictureMenu = nil } }), presenting: c.pictureMenu) { menu in
                Button("Move or Resize") { c.movePicture(page: menu.page, id: menu.image) }
                Button("Delete Picture", role: .destructive) { c.deletePicture(page: menu.page, id: menu.image) }
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { (c.errorMessage ?? board.errorMessage) != nil },
                                                                set: { if !$0 { c.errorMessage = nil; board.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(c.errorMessage ?? board.errorMessage ?? "")
            }
            .onChange(of: area) { _, _ in
                c.finishPlacing(keep: false)
                c.saveNow()
                board.saveNow()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { c.saveNow(); board.saveNow() }
            }
            .onDisappear {
                c.finishPlacing(keep: false)
                c.saveNow()
                board.saveNow()
            }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Area", selection: $area) {
                Text(Area.journal.rawValue).tag(Area.journal)
                Text(Area.whiteboard.rawValue).tag(Area.whiteboard)
            }
            .pickerStyle(.segmented)
            .frame(width: 260)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { ink.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!ink.canUndo)
                .accessibilityLabel("Undo")
            Button { ink.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!ink.canRedo)
                .accessibilityLabel("Redo")
            if area == .journal {
                Menu {
                    Button { c.addPage() } label: { Label("Add Page", systemImage: "doc.badge.plus") }
                    Button { addingPDF = true } label: { Label("Add PDF…", systemImage: "doc.richtext") }
                    Button { pickingPhoto = true } label: { Label("Add Picture…", systemImage: "photo") }
                } label: {
                    Image(systemName: "plus.circle.fill").symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel("Add")
            }
            Menu {
                if area == .journal {
                    Picker(selection: Binding(get: { c.notebook.paper }, set: { c.setPaper($0) })) {
                        ForEach(Paper.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Label("Paper", systemImage: "doc.plaintext")
                    }
                }
                Picker(selection: $stabilizer) {
                    Text("Off").tag(0)
                    Text("Light").tag(1)
                    Text("Strong").tag(2)
                } label: {
                    Label("Stabilizer", systemImage: "scribble")
                }
                Toggle(isOn: Binding(get: { ink.fingerDraws }, set: { ink.fingerDraws = $0 })) {
                    Label("Draw with Finger", systemImage: "hand.draw")
                }
                Button { if let url = ink.exportPDF() { shared = SharedFile(url: url) } } label: {
                    Label("Export PDF", systemImage: "square.and.arrow.up")
                }
                if area == .journal {
                    Divider()
                    Button(role: .destructive) { pageToDelete = c.currentPage } label: {
                        Label("Delete This Page", systemImage: "trash")
                    }
                    .disabled(c.notebook.pages.count < 2)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("More")
        }
    }

    private var placingBar: some View {
        HStack(spacing: 12) {
            Label("Drag to move, pinch to resize", systemImage: "hand.draw")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            Button("Cancel") { c.finishPlacing(keep: false) }
                .buttonStyle(.bordered)
            Button { c.finishPlacing(keep: true) } label: { Text("Place").bold() }
                .buttonStyle(.borderedProminent)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .padding(10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 14, y: 4)
        .padding(.bottom, 28)
    }
}

/// Floating tool palette: tools, ink colours and line widths.
struct ToolPalette: View {
    @ObservedObject var c: InkController
    private let colorNames = ["Black", "Blue", "Red", "Green", "Purple", "Orange"]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases) { t in
                let selected = c.tool == t
                Button { c.tool = t } label: {
                    Image(systemName: t.symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(width: 46, height: 46)
                        .background(selected ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.clear), in: Circle())
                        .shadow(color: selected ? Color.accentColor.opacity(0.4) : .clear, radius: 6, y: 2)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider().frame(height: 30).padding(.horizontal, 6)
            ForEach(Theme.inks.indices, id: \.self) { i in
                let selected = c.color == Theme.inks[i]
                Button {
                    c.color = Theme.inks[i]
                    if c.tool == .eraser || c.tool == .lasso { c.tool = .pen }
                } label: {
                    Circle()
                        .fill(Color(uiColor: Theme.inks[i]))
                        .frame(width: 28, height: 28)
                        .padding(4)
                        .overlay(Circle().strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 3))
                        .frame(width: 38, height: 46)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(colorNames[i])
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            ColorPicker("Custom colour", selection: Binding(
                get: { Color(uiColor: c.color) },
                set: { picked in
                    c.color = UIColor(picked)
                    if c.tool == .eraser || c.tool == .lasso { c.tool = .pen }
                }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 38, height: 46)
            Divider().frame(height: 30).padding(.horizontal, 6)
            // Thickness: preview dot (real size, current colour) and a slider.
            Circle()
                .fill(Color(uiColor: c.color))
                .frame(width: min(30, c.width * 2), height: min(30, c.width * 2))
                .frame(width: 32, height: 46)
                .accessibilityHidden(true)
            Slider(value: $c.width, in: 0.5...15)
                .frame(minWidth: 70, maxWidth: 150) // shrinks on smaller iPads so the palette fits
                .accessibilityLabel("Thickness")
                .padding(.trailing, 6)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 5)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: c.tool)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: c.color)
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
