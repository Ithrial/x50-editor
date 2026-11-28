import SwiftUI
import AppKit

@main
struct X50EditorApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model)
                .onAppear { delegate.model = model }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Library…") { model.openLibrary() }.keyboardShortcut("o")
                Button("Merge .syx Into Library…") { model.importIntoLibrary() }.disabled(model.library.count == 0)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Library") { model.saveLibrary() }.keyboardShortcut("s").disabled(model.library.count == 0)
                Button("Save Library As…") { model.saveLibrary(saveAs: true) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.library.count == 0)
                Button("Export Current Patch…") { model.exportCurrentPatch() }.disabled(model.editor == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
            CommandMenu("Device") {
                Button("Connect") { model.connect() }.keyboardShortcut("k")
                Button("Back Up X50…") { model.backUpSynth() }.disabled(!model.isConnected)
                Divider()
                Toggle("Send edits live", isOn: $model.live)
                Divider()
                Button("Write to X50…") { model.beginWrite() }.keyboardShortcut("w", modifiers: [.command, .shift]).disabled(!model.isConnected || model.editor == nil)
                Toggle("Show MIDI Panel", isOn: $model.midiPanelOpen).keyboardShortcut("p")
                Button("MIDI Mappings…") { model.showMappings = true }
                Button("Panic — All Notes Off") { model.panic() }.keyboardShortcut(".")
            }
        }
    }

    final class Delegate: NSObject, NSApplicationDelegate {
        weak var model: AppModel?
        func applicationDidFinishLaunching(_ n: Notification) {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
        func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
            MainActor.assumeIsolated { (model?.confirmDiscard() ?? true) ? .terminateNow : .terminateCancel }
        }
    }
}
