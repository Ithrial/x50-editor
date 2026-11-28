import Foundation
import X50Core

/// One screen of parameters. Built from the generated spec, so every parameter Korg documents is reachable.
struct Page: Identifiable {
    struct Block { let title: String; let fields: [ParamField] }
    let id: String
    let title: String
    let group: String?
    var blocks: [Block]
    var fx: FxSlot?
    var count: Int { blocks.reduce(0) { $0 + $1.fields.count } }
}

struct PageGroup: Identifiable {
    let id: String
    let title: String
    let pages: [Page]
}

enum Pages {
    private static var cache: [PatchKind: [PageGroup]] = [:]

    static func groups(for kind: PatchKind) -> [PageGroup] {
        if let c = cache[kind] { return c }
        let g = build(kind)
        cache[kind] = g
        return g
    }

    static func pretty(_ s: String) -> String {
        s.split(separator: " ").map { w -> String in
            let t = String(w)
            if t.count <= 3 || t.contains(where: \.isNumber) || t.contains("=") || t.contains("~") || t.hasPrefix("#") { return t.uppercased() == t ? t : t.uppercased() }
            return t.prefix(1).uppercased() + t.dropFirst().lowercased()
        }.joined(separator: " ")
    }

    private static func title(_ kind: PatchKind, _ f: ParamField) -> (title: String, group: String?) {
        let sec = f.section, rep = f.repeatIndex ?? 0
        switch kind {
        case .drumkit: return ("Key \(ValueFormat.noteName(rep))", "Drum keys")
        case .arpPattern:
            if sec.hasPrefix("STEP") { return ("Step \(rep + 1)", "Steps") }
            return ("Pattern", nil)
        case .global: return ("Global", nil)
        case .extControl: return ("External control", nil)
        default: break
        }
        var s = sec.isEmpty ? "Parameters" : sec
        if let r = s.range(of: " TONE ADJUST PARAMETER") { s = String(s[..<r.lowerBound]) + " TONE ADJUST" }
        let t = pretty(s)
        let norm = t.split(separator: " ").filter { !$0.allSatisfy(\.isNumber) }.joined(separator: " ")
        return (t, norm == t ? nil : norm)
    }

    private static func build(_ kind: PatchKind) -> [PageGroup] {
        var pages: [Page] = []
        var index: [String: Int] = [:]
        for f in Spec.shared.table(kind.table).params {
            if case .effectType = f.ui { continue }           // shown on the effect pages
            let (t, g) = title(kind, f)
            let pid = (g ?? "") + "|" + t
            let blockTitle = kind == .drumkit || kind == .arpPattern ? "" : pretty(f.section)
            if let i = index[pid] {
                if let last = pages[i].blocks.last, last.title == blockTitle {
                    pages[i].blocks[pages[i].blocks.count - 1] = .init(title: blockTitle, fields: last.fields + [f])
                } else { pages[i].blocks.append(.init(title: blockTitle, fields: [f])) }
            } else {
                index[pid] = pages.count
                pages.append(Page(id: pid, title: t, group: g, blocks: [.init(title: blockTitle, fields: [f])], fx: nil))
            }
        }
        // effect pages, ahead of everything else for the kinds that have them
        if [.program, .combination, .multi].contains(kind) {
            let fx = FxSlot.allCases.map { Page(id: "fx|\($0.rawValue)", title: $0.label, group: "Effects", blocks: [], fx: $0) }
            pages = fx + pages
        }
        // a page belongs to a group only when a group has several members
        var counts: [String: Int] = [:]
        for p in pages { if let g = p.group { counts[g, default: 0] += 1 } }
        var out: [PageGroup] = []
        var seen: [String: Int] = [:]
        for p in pages {
            if let g = p.group, counts[g]! > 1 {
                if let i = seen[g] { out[i] = PageGroup(id: out[i].id, title: out[i].title, pages: out[i].pages + [p]) }
                else { seen[g] = out.count; out.append(PageGroup(id: "g|" + g, title: g, pages: [p])) }
            } else {
                out.append(PageGroup(id: "p|" + p.id, title: p.title, pages: [p]))
            }
        }
        return out
    }
}
