import SwiftUI
import UniformTypeIdentifiers

@main
struct OpenNotesApp: App {
    @StateObject private var store = NotebookStore()
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .tint(.indigo)
        }
    }
}

/// Springy press feedback for custom buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct LibraryView: View {
    @EnvironmentObject private var store: NotebookStore
    @State private var path: [UUID] = []
    @State private var creating = false
    @State private var importing = false
    @State private var renaming: Notebook?
    @State private var newName = ""
    @State private var deleting: Notebook?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 28)], alignment: .leading, spacing: 36) {
                    Button { creating = true } label: { NewNotebookTile() }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("New Notebook")
                    ForEach(store.notebooks) { nb in
                        NavigationLink(value: nb.id) { CoverView(notebook: nb) }
                            .buttonStyle(PressableStyle())
                            .contextMenu {
                                Button { newName = nb.name; renaming = nb } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { deleting = nb } label: { Label("Delete", systemImage: "trash") }
                            }
                    }
                }
                .padding(32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Notebooks")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { importing = true } label: { Label("Import PDF", systemImage: "doc.badge.plus") }
                    Button { creating = true } label: { Label("New Notebook", systemImage: "plus").labelStyle(.titleAndIcon).bold() }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let nb = store.notebooks.first(where: { $0.id == id }) {
                    EditorView(notebook: nb, store: store)
                }
            }
            .sheet(isPresented: $creating) {
                NewNotebookSheet { path.append($0.id) }.environmentObject(store)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { importPDF($0) }
            .alert("Rename Notebook", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { nb in
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { rename(nb) }
            }
            .confirmationDialog(deleting.map { "Delete “\($0.name)”?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { nb in
                Button("Delete Notebook", role: .destructive) { store.delete(nb) }
            } message: { _ in
                Text("All its pages, ink and pictures will be removed. This can't be undone.")
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func rename(_ nb: Notebook) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var renamed = nb
        renamed.name = name
        do { try store.save(renamed) } catch { errorMessage = error.localizedDescription }
    }

    private func importPDF(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            var nb = Notebook(name: url.deletingPathExtension().lastPathComponent, cover: Int.random(in: 0..<Theme.covers.count), pages: [])
            nb.pages = try store.importPDF(url, into: nb.id)
            path.append(try store.save(nb).id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CoverView: View {
    let notebook: Notebook
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Theme.covers[notebook.cover % Theme.covers.count].gradient)
                HStack(spacing: 0) { // book spine
                    Rectangle().fill(.black.opacity(0.18)).frame(width: 12)
                    Rectangle().fill(.white.opacity(0.25)).frame(width: 1.5)
                    Spacer()
                }
                Text(notebook.name)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(4)
                    .padding(.leading, 28)
                    .padding([.top, .trailing], 16)
            }
            .aspectRatio(0.76, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(notebook.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                Text("\(notebook.pages.count) \(notebook.pages.count == 1 ? "page" : "pages") · \(notebook.updated.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct NewNotebookTile: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                .aspectRatio(0.76, contentMode: .fit)
            Text("New Notebook").font(.headline).foregroundStyle(Color.accentColor)
            Text(" ").font(.subheadline)
        }
    }
}

struct NewNotebookSheet: View {
    @EnvironmentObject private var store: NotebookStore
    @Environment(\.dismiss) private var dismiss
    let onCreate: (Notebook) -> Void
    @State private var name = ""
    @State private var cover = Int.random(in: 0..<Theme.covers.count)
    @State private var paper = Paper.lined
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Notebook name", text: $name)
                        .font(.title3)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(create)
                } footer: {
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                }
                Section("Cover") {
                    HStack(spacing: 14) {
                        ForEach(Theme.covers.indices, id: \.self) { i in
                            Button { cover = i } label: {
                                Circle()
                                    .fill(Theme.covers[i].gradient)
                                    .frame(width: 38, height: 38)
                                    .overlay {
                                        if cover == i { Image(systemName: "checkmark").font(.headline.weight(.heavy)).foregroundStyle(.white) }
                                    }
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("Paper") {
                    Picker("Paper", selection: $paper) {
                        ForEach(Paper.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create", action: create).bold() }
            }
            .onAppear { focused = true }
        }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let nb = try store.save(Notebook(name: trimmed.isEmpty ? "Untitled" : trimmed, cover: cover, paper: paper))
            dismiss()
            onCreate(nb)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
