import SwiftUI
import X50Core

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            if let ed = model.editor {
                PatchView(editor: ed).id(ObjectIdentifier(ed))
            } else {
                Welcome()
            }
        }
        .navigationTitle(model.title)
        .toolbar { Toolbar() }
        .safeAreaInset(edge: .bottom) { VStack(spacing: 0) { if model.midiPanelOpen { MIDIPanel() }; StatusBar() } }
        .alert("X50 Editor", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .sheet(isPresented: $model.showWrite) { WriteSheet().environmentObject(model) }
        .sheet(isPresented: $model.showMappings) { MappingsSheet().environmentObject(model) }
        .frame(minWidth: 900, minHeight: 560)
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.item }, set: { model.select($0) })) {
            Section("X50 edit buffer") {
                ForEach([PatchKind.program, .combination, .multi], id: \.self) { k in
                    Label(k.label, systemImage: model.isConnected ? "pianokeys" : "pianokeys.inverse")
                        .tag(SidebarItem.buffer(k))
                        .disabled(!model.isConnected)
                }
                if !model.isConnected { Text("No X50 connected").font(.caption).foregroundStyle(.secondary) }
            }
            Section("Library") {
                if model.library.count == 0 {
                    Text("Open a .syx file, or back up the synth, to browse its programs, combinations and more.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach([PatchKind.program, .combination, .multi, .drumkit, .arpPattern, .extControl, .global], id: \.self) { k in
                    let items = model.library.list(k).filter { model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search) || slotLabel(k, $0.index).localizedCaseInsensitiveContains(model.search) }
                    if !items.isEmpty {
                        DisclosureGroup("\(k.label) (\(items.count))") {
                            ForEach(items, id: \.index) { p in
                                HStack {
                                    Text(slotLabel(k, p.index)).monospaced().foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                                    Text(k.hasName ? p.name : k.label)
                                }.tag(SidebarItem.slot(k, p.index))
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $model.search, placement: .sidebar, prompt: "Filter by name")
    }
}

struct Toolbar: ToolbarContent {
    @EnvironmentObject var model: AppModel
    var body: some ToolbarContent {
        ToolbarItemGroup {
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!model.canUndo)
            Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }.disabled(!model.canRedo)
        }
        ToolbarItemGroup {
            Toggle(isOn: $model.midiPanelOpen) { Label("MIDI", systemImage: "cable.connector.horizontal") }
                .help("Show the MIDI panel: forward your controller to the X50 and learn knobs and faders")
            Button { model.beginWrite() } label: { Label("Write to X50", systemImage: "square.and.arrow.down.on.square") }
                .disabled(!model.isConnected || model.editor == nil || model.busy != nil)
                .help("Store the open patch in one of the X50's memory slots")
            Toggle(isOn: $model.live) { Label("Live", systemImage: "dot.radiowaves.left.and.right") }
                .help("Send every edit to the X50's edit buffer as you make it")
            if model.isConnected {
                Button { model.backUpSynth() } label: { Label("Back up X50", systemImage: "externaldrive.badge.timemachine") }
                    .help("Read every program, combination, multi, drum kit and arpeggio pattern from the X50")
            } else {
                Button { model.connect() } label: { Label("Connect", systemImage: "cable.connector") }
            }
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            if let b = model.busy { ProgressView().controlSize(.small); Text(b) }
            else {
                Circle().fill(model.isConnected ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(model.status).lineLimit(1)
            }
            Spacer()
        }
        .font(.caption).padding(.horizontal, 12).padding(.vertical, 5).background(.bar)
    }
}

struct Welcome: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "pianokeys").font(.system(size: 52)).foregroundStyle(.secondary)
            Text("Korg X50 Editor").font(.largeTitle.weight(.semibold))
            Text(model.isConnected ? "Pick a program, combination or multi from the X50 edit buffer, or open a library file."
                                   : "Connect the X50 by USB, or open a .syx backup to browse and edit offline.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack {
                Button("Open library…") { model.openLibrary() }
                if model.isConnected { Button("Back up the X50") { model.backUpSynth() } } else { Button("Connect") { model.connect() } }
            }.controlSize(.large)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
