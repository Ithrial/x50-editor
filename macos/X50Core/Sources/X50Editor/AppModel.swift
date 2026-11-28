import SwiftUI
import AppKit
import X50Core

enum SidebarItem: Hashable {
    case buffer(PatchKind)           // the synth's current edit buffer
    case slot(PatchKind, Int?)       // a patch in the open library
}

enum Connection: Equatable {
    case disconnected
    case connected(String)
}

@MainActor
final class AppModel: ObservableObject {
    // MARK: state
    @Published var library = Library()
    @Published var libraryURL: URL?
    @Published var libraryDirty = false
    @Published var item: SidebarItem?
    @Published private(set) var editor: PatchEditor?
    /// bumped on every change so views re-read the editor
    @Published private(set) var revision = 0
    @Published var connection: Connection = .disconnected
    @Published var live = true
    @Published var busy: String?
    @Published var status = "Ready."
    @Published var error: String?
    @Published var search = ""

    // MARK: MIDI input (controller → X50) and MIDI learn
    @Published var midiPanelOpen: Bool = (UserDefaults.standard.object(forKey: "midiPanelOpen") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(midiPanelOpen, forKey: "midiPanelOpen") }
    }
    @Published var midiInputs: [String] = []
    /// Controllers that are listened to (notes are forwarded to the X50; knobs and faders can be learned). Any number at once.
    @Published var enabledInputs: Set<String> = {
        let d = UserDefaults.standard
        if let a = d.stringArray(forKey: "midiInputs") { return Set(a) }
        if let old = d.string(forKey: "midiInput"), !old.isEmpty { return [old] }       // migrate the single-input setting
        return []
    }() {
        didSet { UserDefaults.standard.set(Array(enabledInputs).sorted(), forKey: "midiInputs"); applyMIDIInput() }
    }
    /// 0 = keep the controller's own channel, 1…16 = force everything onto that channel.
    @Published var midiChannel: Int = UserDefaults.standard.integer(forKey: "midiChannel") {
        didSet { UserDefaults.standard.set(midiChannel, forKey: "midiChannel"); player?.setChannel(midiChannel == 0 ? nil : midiChannel) }
    }
    @Published var bindings: [CCBinding] = {
        guard let d = UserDefaults.standard.data(forKey: "ccBindings"), let b = try? JSONDecoder().decode([CCBinding].self, from: d) else { return [] }
        return b
    }()
    @Published var learning: (target: String, label: String)?
    @Published var showMappings = false
    private(set) var player: MIDIPlayer?

    // MARK: write to synth
    @Published var showWrite = false
    @Published var writeDest = 0
    @Published var writeOccupant: String?
    @Published var writeProtected = false
    @Published var writeResult: String?
    @Published var writeOK = false

    private var device: X50Device?
    private var unsubscribe: (() -> Void)?
    /// What we believe the synth's edit buffer holds (so edits can be sent as the smallest parameter changes).
    fileprivate var lastSent: [UInt8]?
    private var syncDirty = false
    private var syncTask: Task<Void, Never>?
    private var bufferKind: PatchKind?

    init() { connect(quiet: true) }

    var isConnected: Bool { if case .connected = connection { return true } else { return false } }
    var title: String {
        let name = libraryURL?.deletingPathExtension().lastPathComponent ?? (library.count > 0 ? "Untitled library" : "X50 Editor")
        return name + (libraryDirty ? " — edited" : "")
    }

    // MARK: connection

    func connect(quiet: Bool = false) {
        do {
            let d = try X50Device.autoConnect()
            d.link.onSetupChanged = { [weak self] in DispatchQueue.main.async { self?.setupChanged() } }
            device = d
            let pl = MIDIPlayer(link: d.link)
            pl.setControlHandler { [weak self] dev, ch, cc, v, learned in
                Task { @MainActor in self?.handleCC(device: dev, channel: ch, cc: cc, value: v, learned: learned) }
            }
            player = pl
            pl.setMapped(bindings.map(\.match))
            refreshMIDIInputs()
            player?.setChannel(midiChannel == 0 ? nil : midiChannel)
            applyMIDIInput()
            connection = .connected(d.link.destinationName ?? "X50")
            status = "Connected to \(d.link.destinationName ?? "X50")."
        } catch {
            device = nil; connection = .disconnected
            if !quiet { self.error = "\(error)" }
            status = "No X50 connected."
        }
    }

    func refreshMIDIInputs() {
        midiInputs = MIDILink.sources().map(\.name).filter { !$0.lowercased().contains("x50") }
    }
    private func applyMIDIInput() {
        guard let player else { return }
        let eps = MIDILink.sources().filter { enabledInputs.contains($0.name) }
        player.setInputs(eps)
        if !eps.isEmpty { status = "Listening to " + eps.map(\.name).joined(separator: ", ") + "." }
    }
    var inputSummary: String {
        let on = midiInputs.filter { enabledInputs.contains($0) }
        return on.isEmpty ? "None" : on.count == 1 ? on[0] : "\(on[0]) + \(on.count - 1) more"
    }
    func panic() { player?.panic(); status = "All notes off." }

    // MARK: MIDI learn

    func binding(for target: String) -> CCBinding? { bindings.first { $0.target == target } }

    func startLearn(target: String, label: String) {
        guard isConnected else { error = "Connect the X50 first — MIDI learn listens through the same USB connection."; return }
        guard !enabledInputs.isEmpty else { midiPanelOpen = true; error = "Tick your controller under “MIDI inputs” in the panel at the bottom, then click the dial again."; return }
        learning = (target, label)
        player?.setLearning(true)
        status = "Move a knob or fader on any enabled controller to map it to \(label)."
    }
    func cancelLearn() { learning = nil; player?.setLearning(false); status = "MIDI learn cancelled." }

    func toggleInvert(_ target: String) {
        guard let i = bindings.firstIndex(where: { $0.target == target }) else { return }
        bindings[i].invert.toggle(); saveBindings()
    }
    func clearBinding(_ target: String) { bindings.removeAll { $0.target == target }; saveBindings() }
    func clearAllBindings() { bindings = []; saveBindings() }

    private func saveBindings() {
        if let d = try? JSONEncoder().encode(bindings) { UserDefaults.standard.set(d, forKey: "ccBindings") }
        player?.setMapped(bindings.map(\.match))
    }

    func setBindingChannel(_ target: String, _ ch: Int?) {
        guard let i = bindings.firstIndex(where: { $0.target == target }) else { return }
        bindings[i].channel = ch; saveBindings()
    }

    private func handleCC(device: String, channel: Int, cc: Int, value: Int, learned: Bool) {
        if learned {
            guard let l = learning else { return }              // a late message after the mapping was made
            // learned from this device on any channel, so a fader box works whatever channel it is set to
            let nb = CCBinding(device: device, channel: nil, cc: cc, target: l.target, label: l.label)
            bindings.removeAll { $0.target == l.target || $0.match.overlaps(nb.match) }
            bindings.append(nb)
            learning = nil; player?.setLearning(false); saveBindings()
            status = "Mapped CC \(cc) from \(device) to \(l.label)."
            return
        }
        guard let b = bindings.first(where: { $0.match.matches(device: device, channel: channel, cc: cc) }) else { return }
        apply(b, value: value)
    }

    private static var fieldIndex: [PatchKind: [String: ParamField]] = [:]
    private func field(_ kind: PatchKind, _ uid: String) -> ParamField? {
        if Self.fieldIndex[kind] == nil {
            var d: [String: ParamField] = [:]
            for g in Pages.groups(for: kind) { for p in g.pages { for bl in p.blocks { for f in bl.fields { d[f.uid] = f } } } }
            Self.fieldIndex[kind] = d
        }
        return Self.fieldIndex[kind]?[uid]
    }

    private func apply(_ b: CCBinding, value cc: Int) {
        guard let ed = editor else { return }
        let parts = b.target.split(separator: "|").map(String.init)
        guard parts.count >= 3, parts[1] == ed.patch.kind.rawValue else { return }
        if parts[0] == "f", let f = field(ed.patch.kind, parts[2]) {
            switch ValueFormat.control(for: f) {
            case .range(let mn, let mx, _):
                let v = CCScale.value(cc, min: mn, max: mx, invert: b.invert)
                if v != value(f) { set(f, v) }
            case .choices(let opts) where !opts.isEmpty:
                let raw = opts[CCScale.index(cc, count: opts.count, invert: b.invert)].value
                if raw != ValueFormat.raw(f, natural: value(f)) { set(f, f.isSigned ? toSigned(raw, width: f.bitWidth) : raw) }
            default: break
            }
        } else if parts[0] == "x", parts.count == 4, let slot = FxSlot(rawValue: parts[2]), let sub = Int(parts[3]),
                  let def = Effects.get(Int(ed.data[slot.typeByte])), let p = def.params.first(where: { $0.sub == sub }) {
            let cur = readEffectParam(ed.data, base: slot.base, p)
            switch ValueFormat.control(for: p) {
            case .range(let mn, let mx, _):
                let v = CCScale.value(cc, min: mn, max: mx, invert: b.invert)
                if v != cur { setEffectParam(slot, p, v) }
            case .choices(let o) where !o.isEmpty:
                let v = o[CCScale.index(cc, count: o.count, invert: b.invert)].value
                if v != cur { setEffectParam(slot, p, v) }
            default: break
            }
        }
    }

    // MARK: write to synth

    func beginWrite() {
        guard let ed = editor, isConnected else { return }
        let k = ed.patch.kind
        if case .slot(_, let i?) = item { writeDest = i } else { writeDest = 0 }
        if k == .global { writeDest = 0 }
        writeResult = nil; writeOK = false; writeOccupant = nil; writeProtected = false
        showWrite = true
        refreshOccupant()
    }

    func refreshOccupant() {
        guard showWrite, writeResult == nil, let dev = device, let kind = editor?.patch.kind else { return }
        let dest = writeDest
        writeOccupant = nil
        Task {
            await syncTask?.value
            if let bit = X50Device.protectBit(kind), let prot = try? await dev.memoryProtect() { self.writeProtected = prot >> bit & 1 == 1 }
            else { self.writeProtected = false }
            let occ = try? await dev.readSlot(kind, dest)
            if dest == self.writeDest { self.writeOccupant = occ.map { kind.hasName ? $0.name : kind.label } ?? "(could not read the slot)" }
        }
    }

    func confirmWrite() {
        guard let ed = editor else { return }
        let patch = ed.patch, dest = writeDest, snapshot = ed.data
        work("Writing “\(patch.name)” to \(slotLabel(patch.kind, patch.kind == .global ? nil : dest))…") { dev in
            do {
                let r = try await dev.write(patch, to: dest)
                if ParamMap.editMode(for: patch.kind) != nil { self.lastSent = snapshot }
                let where_ = patch.kind == .global ? "Global" : slotLabel(patch.kind, dest)
                if r.verified {
                    self.writeOK = true
                    self.writeResult = "Stored in \(where_). Read back from the X50: all \(patch.data.count) bytes identical."
                } else {
                    self.writeOK = false
                    self.writeResult = "Written to \(where_), but \(r.mismatches.count) byte\(r.mismatches.count == 1 ? "" : "s") read back differently (first at offset \(r.mismatches[0])). The X50 may have normalized them."
                }
                self.status = self.writeResult ?? ""
            } catch {
                self.writeOK = false
                self.writeResult = "Not written: \(error)"
            }
        }
    }

    private func setupChanged() {
        refreshMIDIInputs()
        let present = !MIDILink.destinations().filter { $0.name.lowercased().contains("x50") }.isEmpty
        if present && !isConnected { connect(quiet: true) }
        else if !present && isConnected { player?.releaseHeld(); player = nil; device = nil; connection = .disconnected; status = "The X50 was disconnected." }
    }

    private func requireDevice() -> X50Device? {
        if device == nil { connect(quiet: true) }
        if device == nil { error = "No X50 found. Connect it by USB, switch it on, and press Device ▸ Connect."; return nil }
        return device
    }

    /// Run a long synth operation with a busy indicator and uniform error reporting.
    private func work(_ what: String, _ body: @escaping (X50Device) async throws -> Void) {
        guard let dev = requireDevice(), busy == nil else { return }
        busy = what
        Task {
            await syncTask?.value
            do { try await body(dev) } catch { self.error = "\(error)" }
            self.busy = nil
        }
    }

    // MARK: selection / editor

    func select(_ it: SidebarItem?) {
        item = it
        guard let it else { detach(); return }
        switch it {
        case .slot(let kind, let idx):
            guard let p = library.get(kind, idx) else { detach(); return }
            attach(PatchEditor(p))
            loadIntoSynth(p)
        case .buffer(let kind):
            readEditBuffer(kind)
        }
    }

    private func detach() { unsubscribe?(); unsubscribe = nil; editor = nil; lastSent = nil }

    private func attach(_ ed: PatchEditor) {
        unsubscribe?()
        editor = ed
        unsubscribe = ed.subscribe { [weak self] change in
            Task { @MainActor in self?.editorChanged(change) }
        }
        revision += 1
    }

    private var liveKind: PatchKind? {
        guard live, isConnected, let k = editor?.patch.kind, ParamMap.editMode(for: k) != nil else { return nil }
        return k
    }

    private func loadIntoSynth(_ p: Patch) {
        guard live, isConnected, let mode = ParamMap.editMode(for: p.kind), let dev = device else { lastSent = nil; return }
        var clean = p; clean.index = nil
        lastSent = nil
        Task {
            await syncTask?.value
            do {
                try await dev.setMode(mode)
                try await dev.sendEditBuffer(clean)
                self.lastSent = p.data
                self.status = "Loaded “\(p.name)” into the X50's edit buffer."
            } catch { self.error = "\(error)" }
        }
    }

    func readEditBuffer(_ kind: PatchKind) {
        guard let mode = ParamMap.editMode(for: kind) else { return }
        work("Reading the \(kind.label.lowercased()) edit buffer…") { dev in
            try await dev.setMode(mode)
            let p = try await dev.readCurrent(kind)
            self.item = .buffer(kind)
            self.attach(PatchEditor(p))
            self.lastSent = p.data
            self.status = "Read “\(p.name)” from the X50's edit buffer."
        }
    }

    // MARK: edits

    func value(_ f: ParamField) -> Int { editor?.getField(f) ?? 0 }

    func set(_ f: ParamField, _ v: Int) {
        guard let ed = editor else { return }
        do { try ed.setField(f, v, coalesce: true) } catch { self.error = "\(error)" }
    }
    func setEffectParam(_ slot: FxSlot, _ p: EffectParam, _ v: Int) {
        do { try editor?.setEffectParam(slot, p, v, coalesce: true) } catch { self.error = "\(error)" }
    }
    func setEffectType(_ slot: FxSlot, _ id: Int) {
        do { try editor?.setEffectType(slot, id) } catch { self.error = "\(error)" }
    }
    func setName(_ name: String) {
        do { try editor?.setName(name) } catch { self.error = "\(error)" }
    }
    func undo() { editor?.undo() }
    func redo() { editor?.redo() }
    var canUndo: Bool { editor?.canUndo ?? false }
    var canRedo: Bool { editor?.canRedo ?? false }

    private func editorChanged(_ c: Change) {
        revision += 1
        guard let ed = editor else { return }
        if case .slot(let k, let i) = item, ed.patch.kind == k, ed.patch.index == i {
            library.put(ed.patch)
            libraryDirty = true
        }
        scheduleSync()
    }

    // MARK: live sync

    private func scheduleSync() {
        guard liveKind != nil, device != nil else { return }
        syncDirty = true
        if syncTask != nil { return }
        syncTask = Task { [weak self] in
            await self?.runSync()
            self?.syncTask = nil
        }
    }

    private func runSync() async {
        guard let dev = device else { return }
        while syncDirty {
            syncDirty = false
            guard let ed = editor, let kind = liveKind, let sent = lastSent else { return }
            let now = ed.data
            if now == sent { continue }
            do {
                let edits = ByteEdit.diff(sent, now)
                if edits.count <= 48, let msgs = try ParamMap.messages(kind: kind, edits: edits, data: now), !msgs.isEmpty {
                    try await dev.sendParameterChanges(msgs)
                } else {
                    var p = ed.patch; p.index = nil
                    try await dev.sendEditBuffer(p)
                }
                lastSent = now
            } catch {
                self.error = "Lost contact with the X50: \(error)"
                return
            }
        }
        await verifyAgainstSynth(dev)
    }

    /// The synth is the source of truth: after a burst of edits, read the buffer back and adopt anything the X50
    /// itself changed (effect types reset their parameters, program changes update the bank, refused values snap back).
    private func verifyAgainstSynth(_ dev: X50Device) async {
        guard let ed = editor, let kind = liveKind, let sent = lastSent, !syncDirty else { return }
        do {
            var back = try await dev.readCurrent(kind)
            if syncDirty { return }
            if back.data != sent {
                // A few parameters (STATUS, multi PROGRAM BANK, VEL Z BOTTOM…) are not accepted as single parameter
                // changes. Whole-buffer load does deliver them, so try that once before believing the synth.
                var wanted = ed.patch; wanted.index = nil
                try await dev.sendEditBuffer(wanted)
                back = try await dev.readCurrent(kind)
                if syncDirty { return }
            }
            if back.data != sent {
                let n = ByteEdit.diff(sent, back.data).count
                lastSent = back.data
                try ed.setBytes(0, back.data, label: "X50 adjusted values")
                status = "The X50 adjusted \(n) byte\(n == 1 ? "" : "s") itself (effect defaults / values it does not accept)."
            }
        } catch { /* a missed verification is not an error the user can act on */ }
    }

    // MARK: synth actions

    func backUpSynth() {
        work("Reading everything from the X50 — this takes about 40 seconds…") { dev in
            let bytes = try await dev.readAll()
            let lib = try Library.fromSyx(bytes)
            guard isCompleteBackup(lib) else { throw DeviceError("The X50 sent an incomplete backup.") }
            self.library = lib; self.libraryURL = nil; self.libraryDirty = true
            self.detach(); self.item = nil
            self.status = "Read \(lib.count) objects from the X50. Save the library to keep this backup."
        }
    }

    // MARK: files

    private func panelOpen(_ message: String) -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "syx") ?? .data, .data]
        p.message = message; p.canChooseDirectories = false
        return p.runModal() == .OK ? p.url : nil
    }

    func openLibrary() {
        guard confirmDiscard(), let url = panelOpen("Open a .syx file: a full X50 backup or any set of patches") else { return }
        do {
            let r = try importSyx([UInt8](try Data(contentsOf: url)))
            guard !r.patches.isEmpty else { throw DeviceError("That file contains no X50 patches.") }
            library = Library(r.patches); libraryURL = url; libraryDirty = false
            detach(); item = nil
            status = "Opened \(r.patches.count) objects from \(url.lastPathComponent)" + (r.skipped.isEmpty ? "." : " (\(r.skipped.count) other messages ignored).")
        } catch { self.error = "\(error)" }
    }

    /// Add the patches in a .syx file to the open library (overwriting the same slots).
    func importIntoLibrary() {
        guard let url = panelOpen("Choose a .syx file to merge into the library") else { return }
        do {
            let r = try importSyx([UInt8](try Data(contentsOf: url)))
            for p in r.patches where p.index != nil || p.kind == .global { library.put(p) }
            libraryDirty = true
            status = "Merged \(r.patches.count) objects from \(url.lastPathComponent)."
            if case .slot(let k, let i) = item, let p = library.get(k, i) { attach(PatchEditor(p)) }
        } catch { self.error = "\(error)" }
    }

    func saveLibrary(saveAs: Bool = false) {
        guard library.count > 0 else { return }
        var url = libraryURL
        if saveAs || url == nil {
            let p = NSSavePanel()
            p.allowedContentTypes = [.init(filenameExtension: "syx") ?? .data]
            p.nameFieldStringValue = libraryURL?.lastPathComponent ?? (isCompleteBackup(library) ? "X50 Backup.syx" : "X50 Library.syx")
            guard p.runModal() == .OK else { return }
            url = p.url
        }
        guard let url else { return }
        do {
            let bytes: [UInt8]
            if isCompleteBackup(library) { bytes = try exportAllData(library) }
            else {
                let order = allLayout + [.extControl]
                bytes = try exportSyx(library.all.sorted { (order.firstIndex(of: $0.kind)!, $0.index ?? 0) < (order.firstIndex(of: $1.kind)!, $1.index ?? 0) })
            }
            try Data(bytes).write(to: url, options: .atomic)
            libraryURL = url; libraryDirty = false
            status = "Saved \(url.lastPathComponent) (\(bytes.count / 1024) KB)."
        } catch { self.error = "\(error)" }
    }

    func exportCurrentPatch() {
        guard let ed = editor else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.init(filenameExtension: "syx") ?? .data]
        p.nameFieldStringValue = ed.patch.name.trimmingCharacters(in: .whitespaces) + ".syx"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try Data(try exportSyx([ed.patch])).write(to: url, options: .atomic); status = "Exported \(url.lastPathComponent)." }
        catch { self.error = "\(error)" }
    }

    func confirmDiscard() -> Bool {
        guard libraryDirty else { return true }
        let a = NSAlert()
        a.messageText = "Discard unsaved changes to the library?"
        a.informativeText = "The open library has edits that have not been saved to a file."
        a.addButton(withTitle: "Discard"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}
