// Projects and scenes. The active scene numbers the next take.
import SwiftUI

@MainActor
struct ProjectsScreen: View {
    @ObservedObject private var projects = ProjectStore.shared
    @State private var naming: Naming?
    @State private var text = ""

    private enum Naming: Identifiable {
        case newProject, newScene(UUID), renameProject(UUID), renameScene(UUID)
        var id: String {
            switch self {
            case .newProject: return "p"
            case .newScene(let id): return "s" + id.uuidString
            case .renameProject(let id): return "rp" + id.uuidString
            case .renameScene(let id): return "rs" + id.uuidString
            }
        }
        var title: String {
            switch self {
            case .newProject: return "Novo projeto"
            case .newScene: return "Nova sessão"
            case .renameProject: return "Mudar o nome do projeto"
            case .renameScene: return "Mudar o nome da sessão"
            }
        }
    }

    var body: some View {
        List {
            ForEach(projects.book.projects) { project in
                Section {
                    ForEach(project.scenes) { scene in
                        sceneRow(scene)
                    }
                    Button { ask(.newScene(project.id), "") } label: {
                        Label("Nova sessão", systemImage: "plus.circle")
                    }
                } header: {
                    HStack {
                        Text(project.name)
                        Spacer()
                        Button("Nome") { ask(.renameProject(project.id), project.name) }
                            .font(.caption).textCase(nil)
                    }
                }
                .listRowBackground(Palette.panel)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.base)
        .safeAreaInset(edge: .top) { ProjectNotice() }
        .navigationTitle("Projetos")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { ask(.newProject, "") } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Novo projeto")
            }
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Nome", text: $text)
            Button("Guardar") { commit() }
            Button("Cancelar", role: .cancel) { naming = nil }
        }
    }

    private func sceneRow(_ scene: ProjectBook.Scene) -> some View {
        let active = projects.book.activeScene == scene.id
        let count = projects.book.takes(in: scene.id).count
        return Button {
            projects.change { $0.activate(scene: scene.id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(scene.name).foregroundStyle(Color.white)
                    Text(count == 1 ? "1 take" : "\(count) takes")
                        .font(.caption).foregroundStyle(Palette.secondary)
                }
                Spacer()
                if active {
                    Text("Ativa").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Palette.blue.opacity(0.25), in: Capsule()).foregroundStyle(Palette.blue)
                }
            }
        }
        .swipeActions {
            Button("Nome") { ask(.renameScene(scene.id), scene.name) }.tint(Palette.lilac)
            if count == 0 {
                Button("Remover", role: .destructive) { projects.change { $0.removeScene(scene.id) } }
            }
        }
        .accessibilityValue(active ? "Sessão ativa" : "")
    }

    private func ask(_ kind: Naming, _ value: String) {
        text = value
        naming = kind
    }

    private func commit() {
        guard let naming else { return }
        let value = text
        projects.change { book in
            switch naming {
            case .newProject: book.addProject(named: value)
            case .newScene(let project): book.addScene(named: value, to: project)
            case .renameProject(let id): book.renameProject(id, to: value)
            case .renameScene(let id): book.renameScene(id, to: value)
            }
        }
        self.naming = nil
    }
}

struct ProjectNotice: View {
    @ObservedObject private var projects = ProjectStore.shared

    var body: some View {
        if let warning = projects.warning {
            HStack {
                Text(warning).font(.caption)
                if projects.readBlocked {
                    Button("Tentar ler") { projects.retryRead() }
                }
            }
            .padding(8)
            .background(.regularMaterial)
        }
    }
}
