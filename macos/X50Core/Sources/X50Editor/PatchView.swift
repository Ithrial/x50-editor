import SwiftUI
import X50Core

final class LocalState: ObservableObject {
    @Published var pageID: String?
    @Published var draftName = ""
}

struct PatchView: View {
    @EnvironmentObject var model: AppModel
    let editor: PatchEditor
    // @State is a macro in the current SDK and needs Xcode's plugin; an ObservableObject needs none.
    @StateObject private var ui = LocalState()

    var kind: PatchKind { editor.patch.kind }
    var groups: [PageGroup] { Pages.groups(for: kind) }
    var allPages: [Page] { groups.flatMap(\.pages) }
    var page: Page? { allPages.first { $0.id == ui.pageID } ?? allPages.first }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                pageList.frame(minWidth: 190, idealWidth: 220, maxWidth: 300)
                detail.frame(minWidth: 480)
            }
        }
        .onAppear { ui.draftName = editor.patch.name.trimmingCharacters(in: .whitespaces) }
        .onChange(of: model.revision) { _ in
            let n = editor.patch.name.trimmingCharacters(in: .whitespaces)
            if n != ui.draftName.trimmingCharacters(in: .whitespaces) { ui.draftName = n }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(kind.label).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            if kind.hasName {
                TextField("Name", text: $ui.draftName)
                    .font(.title3.monospaced()).textFieldStyle(.roundedBorder).frame(width: 240)
                    .onChange(of: ui.draftName) { v in if v.count > nameLength { ui.draftName = String(v.prefix(nameLength)) } }
                    .onSubmit { model.setName(ui.draftName) }
            }
            if case .slot(let k, let i) = model.item { Text(slotLabel(k, i)).foregroundStyle(.secondary) }
            if case .buffer = model.item { Text("X50 edit buffer").foregroundStyle(.secondary) }
            Spacer()
            if model.live, model.isConnected, ParamMap.editMode(for: kind) != nil {
                Label("Live", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green).font(.caption)
            }
        }.padding(10)
    }

    private var pageList: some View {
        List(selection: Binding(get: { page?.id }, set: { ui.pageID = $0 })) {
            ForEach(groups) { g in
                if g.pages.count == 1, let p = g.pages.first {
                    Text(p.title).tag(p.id)
                } else {
                    DisclosureGroup(g.title) {
                        ForEach(g.pages) { p in Text(p.title).tag(p.id) }
                    }
                }
            }
        }.listStyle(.sidebar)
    }

    @ViewBuilder private var detail: some View {
        if let page {
            if let fx = page.fx {
                EffectPage(slot: fx).id(model.revision >= 0 ? fx.rawValue : "")
            } else {
                Form {
                    ForEach(page.blocks.indices, id: \.self) { i in
                        let b = page.blocks[i]
                        Section(page.blocks.count > 1 || !b.title.isEmpty && b.title != page.title ? b.title : "") {
                            ForEach(b.fields, id: \.uid) { f in FieldRow(f: f) }
                        }
                    }
                }.formStyle(.grouped)
            }
        } else { Text("Nothing to edit.").foregroundStyle(.secondary) }
    }
}
