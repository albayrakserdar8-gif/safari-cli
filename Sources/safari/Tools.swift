import AppKit
import Foundation
import UniformTypeIdentifiers

struct ToolError: Error {
    let msg: String
    /// What went wrong, for callers that branch on it (`--json`): gone, timeout, check, blocked,
    /// offline, noanswer, or error for everything else.
    let kind: String
    init(_ msg: String, kind: String = "error") { self.msg = msg; self.kind = kind }
}

enum Content {
    case text(String)
    case image(Data)
}

func jsonString(_ value: Any) -> String {
    let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
}

final class Tools {
    static let names: Set = ["tabs", "navigate", "read", "table", "act", "js", "screenshot", "logs", "locator", "highlight", "route", "storage", "cookies", "record", "emulate", "network", "video"]

    /// A tab we know about. `id` is ours and stable; `pos` is where Safari has it now.
    private struct Tab {
        let id: Int
        var pos: TabRef
        var url: String
        var title: String
        var visible: Bool
        /// Stamped into the page's agent once we have worked in the tab.
        var handle: String?
        /// Safari's tab id when the extension is in use; matched before anything else.
        var xid: Int? = nil
        /// In a private window (reported by the extension, or opened by us as one).
        var priv = false
    }

    private let bridge = Bridge()
    private lazy var ext = ExtBrowser(bridge)
    private var extGeneration = 0

    /// Safari, through the Safari CLI Bridge extension (the only way in). When it is not
    /// connected, the first call throws the setup message (`Bridge.downReason`).
    private var safari: ExtBrowser {
        _ = bridge.ready()  // right after start, wait briefly for the extension to connect
        if bridge.generation != extGeneration {
            let first = extGeneration == 0
            extGeneration = bridge.generation  // before reconnected(): its sync comes back through here
            if !first { reconnected() }
            // A new daemon clears what an earlier one on this port left; after a reconnect the new
            // copy of the extension (or the same one, back within 5 s with our old rules) gets the
            // rules of the routes that kept their tabs. Retried after the next call if this fails.
            rulesStale = (try? bridge.call("rules", ["rules": networkRules()], timeout: 3)) == nil
        }
        return ext
    }

    /// Another copy of the extension took over (Safari restarted it): its tab and window ids
    /// differ. A tab whose URL is unique in both lists keeps its id; a tab we have worked in is
    /// kept unconfirmed (`xid` nil) for `sync` to find by the handle in its page; the rest are
    /// dropped. Old positions are never acted on: the sync here (or, if it fails, the one
    /// `resolve`/`live` force) re-matches or drops every unconfirmed tab first.
    /// Routes stay with the tabs that keep their ids (their pages still hold them; the caller
    /// sends the network rules to the new copy); those of dropped tabs go, mocks included.
    private func reconnected() {
        log("extension reconnected")
        frameIDs = [:]
        focusFrame = [:]
        let list = (try? ext.listTabs()) ?? []
        var fresh: [Int: Tab] = [:]
        for t in tabs.values {
            var n = t
            let hits = list.filter { $0.url == t.url }
            if hits.count == 1, tabs.values.filter({ $0.url == t.url }).count == 1 {
                n.pos = hits[0].ref
                n.visible = hits[0].current
                n.xid = hits[0].xid
                n.priv = n.priv || hits[0].priv
            } else if t.handle != nil {
                n.xid = nil
            } else { continue }
            fresh[t.id] = n
        }
        tabs = fresh
        counts = [:]
        try? sync()
        // `opened` is filtered where it is read (resolve, saveState).
        shown = shown.filter { tabs[$0] != nil }
        blocked = blocked.filter { tabs[$0] != nil }
        lastUse = lastUse.filter { tabs[$0.key] != nil }
        if let c = current, tabs[c] == nil { current = nil; defaultLost = true }
        pruneRoutes(send: false)
    }

    /// `safari --ext OP JSON`: one raw extension op, for debugging. `"tab": "t3"` fills in its address.
    func rawExt(_ op: String, _ a: [String: Any]) throws -> String {
        var m = a
        if a["tab"] != nil, let t = tabs[try resolve(a)] {
            m["w"] = t.pos.wid; m["i"] = t.pos.idx; m["n"] = -1; m["u"] = "*"
            m["tab"] = nil
        }
        return jsonString(try bridge.call(op, m))
    }

    /// One line for `safari status`.
    func status() -> String {
        let ext = bridge.ready() ? "extension connected (port \(bridge.port))" : "extension NOT connected: " + bridge.downReason
        let apps = bridge.webApps
        let ignored = apps > 0 && bridge.connected ? " · \(apps) web app cop\(apps == 1 ? "y" : "ies") ignored" : ""
        let old = bridge.connected && (try? self.ext.listTabs()) != nil && !self.ext.checksXid
            ? " · extension predates tab-id checks; run Extension/build.sh" : ""
        return "daemon pid \(getpid()) · \(ext)\(ignored) · \(tabs.count) tabs tracked\(old)"
    }

    /// Window server id for a tab's window, for capture, real input and native dialogs.
    private func cg(_ wid: Int) throws -> Int {
        guard let n = safari.cgWindow(wid), n > 0, CGWindowID(exactly: n) != nil else {
            throw ToolError("Cannot uniquely identify the Safari window. Move or resize overlapping windows and retry.")
        }
        return n
    }
    private var tabs: [Int: Tab] = [:]
    /// Ids in Safari's order: windows front to back, tabs left to right.
    private var order: [Int] = []
    private var counts: [Int: Int] = [:]
    /// Tab ids are never reused, not even by a later daemon: an agent still holding t5 from
    /// before a restart must get "gone", not whichever tab the new daemon numbers t5.
    private var nextTab: Int = {
        let s = try? String(contentsOfFile: Paths.dir + "/next-tab", encoding: .utf8)
        return max(1, Int(s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 1)
    }() {
        didSet { try? String(nextTab).write(toFile: Paths.dir + "/next-tab", atomically: true, encoding: .utf8) }
    }
    private var synced = false
    /// Tab used when a call does not name one.
    private var current: Int?
    /// Set once the default tab went away; from then on calls must name a tab rather than
    /// fall back to whatever the user happens to be looking at.
    private var defaultLost = false
    /// Tabs opened with tabs new. Several agents can share this daemon; once more than one
    /// of these is open, "the last tab used" may be another agent's, so calls must name a tab.
    private var opened = Set<Int>()
    /// When each tab was last named by a call; `reap` closes opened tabs left unused.
    private var lastUse: [Int: Date] = [:]
    /// Tabs brought forward with `show`: the user may be looking at them, so never reaped.
    private var shown = Set<Int>()
    private let session = String(UInt32.random(in: 0...UInt32.max), radix: 36)
    private var seq = 0
    /// URL the last successful `exec` verified before it ran.
    private var verifiedURL = ""

    func call(_ name: String, _ a: [String: Any]) throws -> [Content] {
        dialogs = []
        callTab = nil
        relisted = false
        navigated = false
        download = false
        seenURL = []
        seenTitle = []
        defer { if let c = current { lastUse[c] = Date() } }
        var out: [Content]
        do {
            out = try dispatch(name, a)
        } catch let e as ToolError where e.kind == "noanswer" {
            // Most likely a dialog the page agent could not intercept (shown before it was injected).
            guard let id = current else { throw e }
            blocked.insert(id)
            throw ToolError(e.msg + " If so, `safari t\(id) dialog accept` (or dismiss) answers it; it needs Accessibility permission and shows the tab.", kind: "noanswer")
        }
        saveState()
        pruneRoutes()
        followRoutes()
        followMedia()
        if !dialogs.isEmpty {
            let note = dialogs.map { "⚠ dialog " + $0 }.joined(separator: "\n")
            if let i = out.lastIndex(where: { if case .text = $0 { return true } else { return false } }), case .text(let t) = out[i] {
                out[i] = .text(t + "\n" + note)
            } else { out.append(.text(note)) }
        }
        return out
    }

    /// Dialogs the page agent answered during this call.
    private var dialogs: [String] = []
    /// The tab this call named or worked in, whether it loaded a page there, and which tabs had
    /// their address or title read from Safari or the page during it (`reply`).
    private var callTab: Int?
    private var navigated = false
    /// The last action started a download (reply `dl`: the client waits for the file).
    private var download = false
    /// The tab's download count before the current action, while it may start one (`act`).
    private var dlBase: Int?
    private var seenURL = Set<Int>(), seenTitle = Set<Int>()

    /// Fields for the daemon's reply about the last call: `tab`, and `url`/`title` only when they
    /// were read during the call (so they describe the tab after it), `nav` when it loaded a page.
    /// With `failed`, only the tab.
    func reply(failed: Bool = false) -> [String: Any] {
        guard let id = callTab else { return [:] }
        var r: [String: Any] = ["tab": "t\(id)"]
        guard !failed, let t = tabs[id] else { return r }
        if seenURL.contains(id) { r["url"] = t.url }
        if seenTitle.contains(id) { r["title"] = t.title }
        if navigated { r["nav"] = true }
        if download { r["dl"] = true }
        return r
    }
    /// Tabs whose last call timed out, probably behind a native dialog.
    private var blocked: Set<Int> = []

    private func dispatch(_ name: String, _ a: [String: Any]) throws -> [Content] {
        switch name {
        case "tabs": return [.text(try tabsTool(a))]
        case "navigate": return [.text(try navigate(a))]
        case "read": return [.text(try page("read", a, ["mode", "query", "ref", "selector", "full", "diff", "max_chars", "offset"]))]
        case "table": return [.text(try page("table", a, ["ref", "selector", "rows", "json", "max_chars", "offset"]))]
        case "act": return [.text(try act(a))]
        case "locator":
            var v = try page("locator", a, ["ref", "selector", "x", "y"])
            if let r = a["ref"] as? String, r.hasPrefix("f") { v += " (inside frame \(r.prefix { $0 != "e" }): --sel looks in the top page only)" }
            return [.text(v)]
        case "route": return [.text(try route(a))]
        case "storage": return [.text(try page("storage", a, ["area", "key", "value", "del", "clear", "max_chars", "load"]))]
        case "cookies": return [.text(try cookies(a))]
        case "record":
            let v = try page("record", a, ["stop"])
            return [.text(a["stop"] as? Bool == true ? Tools.recordLines(v, playwright: a["as"] as? String == "playwright").text : v)]
        case "emulate": return [.text(try emulate(a))]
        case "video":
            if a["action"] as? String == "stop" { return [.text(try Video.stop(tab: a["tab"] as? String))] }
            if a["action"] as? String == "consume" {
                Video.consume(a["key"] as? String ?? "")
                return [.text("consumed")]
            }
            if a["action"] as? String == "confirm" {
                guard let s = try Video.state(), s.key.uuidString == a["key"] as? String,
                      s.status == "recording", !s.stopping else { throw ToolError("Recording is no longer starting.") }
                do {
                    try sync(seen: false)
                    guard let id = Int(s.tab.dropFirst()), let t = tabs[id], t.visible, t.xid == s.xid,
                          try cg(t.pos.wid) == s.wid, Capture.onScreen(s.wid) else {
                        throw ToolError("Recording target changed during startup.")
                    }
                    try s.write(".ok")
                } catch { try? s.write(".stop"); throw error }
                return [.text("confirmed")]
            }
            let id = try resolve(a)
            try sync(seen: false)
            guard let t = tabs[id], let xid = t.xid else { throw gone(id) }
            guard t.visible else { throw ToolError("t\(id) is not the visible tab of its window, so its window shows another page; `safari t\(id) show` it (or resize it into a window of its own) first.") }
            return [.text(try Video.start(wid: cg(t.pos.wid), xid: xid, file: a["file"] as? String ?? "", tab: "t\(id)"))]
        case "network":
            var r = a
            r["pattern"] = "*"
            r["action"] = a["undo"] as? Bool == true ? "remove" : "add"
            return [.text(try route(r))]
        case "highlight": return [.text(try page("highlight", a, ["ref", "selector", "x", "y", "secs", "hide"]))]
        case "js": return [.text(try js(a))]
        case "screenshot": return try screenshot(a)
        case "logs":
            let keys = ["kind", "level", "new", "pattern", "id", "limit", "clear", "wr"]
            guard a["kind"] as? String == "network", a["id"] == nil else { return [.text(try page("logs", a, keys))] }
            let id = try resolve(a)
            guard let t = tabs[id], let wr = ext.requests(t.pos, xid: t.xid) else { return [.text(try page("logs", a, keys))] }
            // The request list stays here: anything sent to the page crosses a DOM event its
            // scripts can hear. An empty `wr` keeps the page from adding its own resource list.
            var la = a
            la["wr"] = [String]()
            let v = try page("logs", la, keys)
            let from = a["new"] as? Bool == true ? Tools.netStart(wr, seen: netSeen[id]) : 0
            netSeen[id] = (wr.count, wr.last ?? "")
            return [.text(Tools.mergeNet(wr, from: from, page: v, pattern: a["pattern"] as? String,
                                         limit: a["limit"] as? Int ?? 30, isNew: a["new"] as? Bool == true))]
        default: throw ToolError("Unknown tool \(name)")
        }
    }

    /// Per tab, how much of the extension's request list `logs --net` has shown.
    private var netSeen: [Int: (count: Int, last: String)] = [:]

    /// Where `--new` picks up in the tab's request list: after the line last shown. The list is a
    /// ring (and restarts with each page), so a line that moved is found again; one that is gone
    /// means everything is new.
    static func netStart(_ all: [String], seen: (count: Int, last: String)?) -> Int {
        guard let seen, seen.count > 0 else { return 0 }
        if seen.count <= all.count, all[seen.count - 1] == seen.last { return seen.count }
        return all.lastIndex(of: seen.last).map { $0 + 1 } ?? 0
    }

    /// `logs --net`: the extension's request lines from `from` on (fetch/XHR are the page's own
    /// lines; images, scripts and styles only with a pattern), then the page's lines.
    static func mergeNet(_ wr: [String], from: Int, page: String, pattern: String?, limit: Int, isNew: Bool) -> String {
        let quiet: Set = ["img", "css", "link", "script", "font", "video", "audio", "image", "icon", "stylesheet", "media"]
        let re = pattern.flatMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
        func hit(_ l: String) -> Bool {
            guard let pattern else { return true }
            if let re { return re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil }
            return l.lowercased().contains(pattern.lowercased())
        }
        func cut(_ l: String) -> String {
            let s = l.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return s.count > 180 ? s.prefix(179) + "…" : s
        }
        var hidden = 0
        var lines: [String] = []
        for l in wr.dropFirst(from) {
            let type = String(l.prefix { $0 != " " })
            if ["xmlhttprequest", "fetch", "ping", "beacon"].contains(type) { continue }
            if pattern == nil, quiet.contains(type) { hidden += 1; continue }
            if hit(l) { lines.append(cut(l)) }
        }
        var tail: [String] = []
        for l in page.split(separator: "\n").map(String.init) where l != "(nothing new)" && l != "(no entries)" {
            if l.hasPrefix("(this page was loaded before") { tail.append(l) } else { lines.append(l) }
        }
        let n = limit > 0 ? limit : 30
        let body = (Array(lines.suffix(n)) + tail).joined(separator: "\n")
        return (hidden > 0 ? "(\(hidden) images/scripts/styles hidden; pass -p to include them)\n" : "")
            + (body.isEmpty ? (isNew ? "(nothing new)" : "(no entries)") : body)
    }

    /// `record --stop` as commands the user may paste into a shell. The list comes from the
    /// page's world, which can edit it, so only the exact forms the recorder writes pass, each
    /// value re-quoted here. Parsing stops at the first line that is anything else.
    /// With `playwright`, the same lines as a Playwright test (`record --stop --as playwright`):
    /// the selectors are the recorder's CSS, so `page.locator` takes them as they are.
    static func recordLines(_ raw: String, playwright: Bool = false) -> (text: String, dropped: Int) {
        let header = "# replay: export SAFARI_TAB=<tab>; run each line"
        enum Tok: Equatable { case word(String), quoted(String), password }
        let c = Array(raw.unicodeScalars)
        var i = 0
        func ends(_ k: Int) -> Bool { k >= c.count || c[k] == " " || c[k] == "\n" }
        func at(_ k: Int, _ w: String) -> Bool {
            let u = Array(w.unicodeScalars)
            return k + u.count <= c.count && Array(c[k..<k + u.count]) == u
        }
        /// One shell word at `i`; nil when it is not a form the recorder writes.
        func token() -> Tok? {
            if c[i] == "'" {
                var v = String.UnicodeScalarView()
                i += 1
                while true {
                    guard i < c.count else { return nil }
                    if c[i] == "\0" { return nil }
                    if c[i] != "'" { v.append(c[i]); i += 1; continue }
                    if at(i, "'\\''") { v.append("'"); i += 4; continue }
                    i += 1
                    return ends(i) ? .quoted(String(v)) : nil
                }
            }
            if at(i, "\"$PASSWORD\"") {
                i += 11
                return ends(i) ? .password : nil
            }
            var w = ""
            while i < c.count, c[i].isASCII, c[i].properties.isAlphabetic || ("0"..."9").contains(c[i]) || c[i] == "-" {
                w.unicodeScalars.append(c[i])
                i += 1
            }
            return !w.isEmpty && ends(i) ? .word(w) : nil
        }
        // Single quotes keep everything literal; \u{1E} would make a line of the value a note.
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "\u{1E}", with: "").replacingOccurrences(of: "'", with: "'\\''") + "'" }
        func command(_ t: [Tok]) -> String? {
            let sel = Tok.word("--sel")
            switch (t.first, t.count) {
            case (.word("go"), 2):
                if case .quoted(let u) = t[1] { return "go " + q(u) }
            case (.word("click"), 3), (.word("dblclick"), 3):
                if case .word(let v) = t[0], t[1] == sel, case .quoted(let s) = t[2] { return "\(v) --sel " + q(s) }
            case (.word("select"), 4):
                if t[1] == sel, case .quoted(let s) = t[2], case .quoted(let o) = t[3] { return "select --sel \(q(s)) \(q(o))" }
            case (.word("fill"), 4):
                guard t[1] == sel, case .quoted(let s) = t[2] else { return nil }
                if t[3] == .password { return "fill --sel \(q(s)) \"$PASSWORD\"" }
                if case .quoted(let v) = t[3] { return "fill --sel \(q(s)) \(q(v))" }
            case (.word("key"), 4):
                if t[1] == .word("Enter"), t[2] == sel, case .quoted(let s) = t[3] { return "key Enter --sel " + q(s) }
            case (.word("key"), 2):
                if t[1] == .word("Escape") { return "key Escape" }
            default: break
            }
            return nil
        }
        // A JS string literal: JSON, with the two line separators JSON leaves raw escaped.
        func J(_ s: String) -> String {
            jsonString(s).replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        }
        /// The Playwright statement for a line `command` accepted.
        func js(_ t: [Tok]) -> String {
            var v: [String] = []
            for x in t.dropFirst() { if case .quoted(let s) = x { v.append(s) } }
            switch t.first {
            case .word("go"): return "await page.goto(\(J(v[0])));"
            case .word("click"): return "await page.locator(\(J(v[0]))).click();"
            case .word("dblclick"): return "await page.locator(\(J(v[0]))).dblclick();"
            case .word("select"): return "await page.locator(\(J(v[0]))).selectOption({ label: \(J(v[1])) });"
            case .word("fill"): return "await page.locator(\(J(v[0]))).fill(" + (t[3] == .password ? "process.env.PASSWORD ?? ''" : J(v[1])) + ");"
            case .word("key") where t.count == 4: return "await page.locator(\(J(v[0]))).press('Enter');"
            default: return "await page.keyboard.press('Escape');"
            }
        }
        var out = playwright ? ["import { test, expect } from '@playwright/test';", "", "test('recorded in Safari', async ({ page }) => {"] : [header]
        var bad = false
        while i < c.count {
            if c[i] == "\n" { i += 1; continue }
            if c[i] == "#" {
                var l = String.UnicodeScalarView()
                while i < c.count, c[i] != "\n" {
                    if c[i].value >= 0x20, c[i].value != 0x7F { l.append(c[i]) }
                    i += 1
                }
                let line = String(l).replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                    .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
                if line != header {
                    if !playwright { out.append(line) }
                    else if line.hasPrefix("# → ") { out.append("  await expect(page).toHaveURL(\(J(String(line.dropFirst(4)))));") }
                    else { out.append("  // " + line.dropFirst(1).trimmingCharacters(in: .whitespaces)) }
                }
                continue
            }
            let start = i
            var toks: [Tok] = []
            var ok = at(i, "safari ")
            if ok { i += 7 }
            while ok, i < c.count, c[i] != "\n" {
                if c[i] == " " { i += 1; continue }
                if let t = token() { toks.append(t) } else { ok = false }
            }
            guard ok, let line = command(toks) else { i = start; bad = true; break }
            out.append(playwright ? "  " + js(toks) : "safari " + line)
        }
        if playwright { out.append("});") }
        var dropped = 0
        if bad { dropped = String(String.UnicodeScalarView(c[i...])).split(separator: "\n").count }
        let note = dropped > 0 ? "\n\u{1E}\(dropped) recorded line\(dropped == 1 ? " was" : "s were") not safari commands and left out" : ""
        return (out.joined(separator: "\n") + note, dropped)
    }

    // MARK: tab tracking

    private func nextID(_ prefix: String) -> String {
        seq += 1
        return "\(prefix)\(session)\(seq)"
    }

    private func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    private func gone(_ id: Int) -> ToolError {
        ToolError("Tab t\(id) is gone (closed, or changed outside this session); run `safari tabs` for current ids.", kind: "gone")
    }

    private func sameHost(_ a: String, _ b: String) -> Bool {
        guard let ha = URLComponents(string: a)?.host, let hb = URLComponents(string: b)?.host else { return false }
        return ha == hb
    }

    /// Re-reads Safari's tabs and carries our ids over to wherever each tab is now: by
    /// Safari's tab id (`xid`); a tab left unconfirmed by `reconnected` (`xid` nil) by the
    /// handle in its page. Old tabs not found are dropped (the model gets "gone"); listed
    /// tabs not matched get new ids, or their old one back after a daemon restart (below).
    // A restarted daemon (idle exit, rebuild) gives tabs we worked in back the ids they had.
    // They are matched by the handle stored in the page (Safari's extension tab ids change
    // between connections), and only on the same site.
    private var restoreLoaded = false
    private var restored: [(id: Int, url: String, handle: String)] = []
    private var savedState = ""
    /// The agent tab list last sent to the extension, with the connection it went to.
    private var sentAgents = ""
    /// The link the last --os click was aimed at, for adoptPopups.
    private var osLink = ""
    private var statePath: String { Paths.dir + "/tabs.json" }

    private func loadRestored() {
        guard !restoreLoaded else { return }
        restoreLoaded = true
        guard let d = FileManager.default.contents(atPath: statePath),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        for v in j["h"] as? [[Any]] ?? [] {
            if v.count == 3, let id = v[0] as? Int, let u = v[1] as? String, let h = v[2] as? String { restored.append((id, u, h)) }
        }
        opened.formUnion(j["o"] as? [Int] ?? [])
        shown.formUnion(j["s"] as? [Int] ?? [])
    }

    private func saveState() {
        // A private tab's address stays off the disk.
        let h = tabs.values.compactMap { t in t.handle.map { [t.id, t.priv ? "" : t.url, $0] as [Any] } }
        let s = jsonString(["h": h, "o": opened.filter { tabs[$0] != nil }.sorted(), "s": shown.filter { tabs[$0] != nil }.sorted()])
        pushAgents()
        guard s != savedState else { return }
        savedState = s
        try? s.write(toFile: statePath, atomically: true, encoding: .utf8)
    }

    /// The extension arms agent tabs' pages as they commit (console capture, dialog answers from
    /// the start of each load); it needs their Safari ids again after every reconnect.
    private func pushAgents() {
        let xids = opened.compactMap { tabs[$0]?.xid }.sorted()
        let key = "\(safari.generation):\(xids)"
        guard key != sentAgents else { return }
        sentAgents = key
        safari.agents(xids)
    }

    /// Tabs an action opened (a target=_blank link, window.open): adopted as agent tabs when Safari
    /// names this tab their opener, or, when it names none, they opened in this tab's window at an
    /// address the page asked for. Never by position or timing alone. `link` is a link the click
    /// should have opened: Safari blocks that load from a dispatched click, so it is opened here,
    /// in the background, as a cmd-click would. `visible` is the tab that was visible in this
    /// window before the action; a popup Safari brought forward gives way to it again.
    private func adoptPopups(_ id: Int, after n: Int?, link: String, asked: [String], visible: Int?) -> String {
        guard let n, let t = tabs[id] else { return "" }
        func bare(_ u: String) -> String { u.components(separatedBy: "#")[0] }
        let want = Set((asked + (link.isEmpty ? [] : [link])).map(bare))
        var found: [Int] = []
        var waitedFor = Set<Int>()
        let t0 = Date()
        // A new tab may not know its address yet: give it up to 1.5 s.
        while true {
            let list = safari.born(after: n)?.list ?? []
            var pending = false
            found = list.filter { b in
                if b.opener >= 0 { return b.opener == t.xid }
                guard b.wid == t.pos.wid else { return false }
                if b.url.isEmpty || b.url == "about:blank" { pending = true; waitedFor.insert(b.xid); return false }
                return want.contains(bare(b.url))
            }.map(\.xid)
            if !found.isEmpty || (!pending && (link.isEmpty || Date().timeIntervalSince(t0) > 0.4)) || Date().timeIntervalSince(t0) > 1.5 { break }
            usleep(100_000)
        }
        if found.isEmpty, !link.isEmpty, waitedFor.isEmpty, let x = popup(t, link) {
            found = [x]
        }
        let out = adopt(found, source: t)
        // Safari shows a popup it opened itself; the user keeps what they were looking at.
        if let v = visible, (try? sync(seen: false)) != nil, tabs[v]?.pos.wid == t.pos.wid,
           tabs.values.contains(where: { $0.pos.wid == t.pos.wid && $0.visible && opened.contains($0.id) && found.contains($0.xid ?? -1) }) {
            try? guardedOp(v) { try safari.select($0, $1) }
            try? sync()
        }
        return out
    }

    /// Makes the tabs with these Safari ids agent tabs and waits for their pages: " → opened tN: …" each.
    private func adopt(_ xids: [Int], source: Tab, note: String = "") -> String {
        guard !xids.isEmpty, (try? sync()) != nil else { return "" }
        var out = ""
        for x in xids {
            guard let nid = tabs.values.first(where: { $0.xid == x && $0.priv == source.priv })?.id, !opened.contains(nid) else { continue }
            opened.insert(nid)
            saveState()
            let (text, _, status) = waitLoad(nid, marked: false, from: "about:blank", timeout: 10, grace: 4)
            let page = (try? passCheck(nid, text, status)) ?? text
            _ = try? agentCall(nid, ["op": "nop"])
            out += " → opened t\(nid): " + page + note
        }
        return out
    }

    static func allowedPopup(_ link: String) -> Bool {
        guard let url = URLComponents(string: link), let host = url.host, !host.isEmpty else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    // The extension can fall back to a normal window. Never give that fallback the URL.
    private func popup(_ source: Tab, _ link: String) -> Int? {
        guard Self.allowedPopup(link), ext.checksXid,
              let p = try? safari.newTab(in: source.pos.wid, url: ""), let xid = p.xid else { return nil }
        let expected = Expect(count: -1, url: nil, xid: xid)
        guard p.ref.wid == source.pos.wid, let list = try? safari.listTabs(),
              list.contains(where: { $0.xid == source.xid && $0.ref.wid == source.pos.wid && $0.priv == source.priv }),
              list.contains(where: { $0.xid == xid && $0.ref == p.ref && $0.priv == source.priv }),
              (try? safari.setURL(p.ref, link, expected)) == true else {
            _ = try? safari.close(p.ref, expected)
            return nil
        }
        return xid
    }

    /// window.open calls Safari blocked (a dispatched click is no user gesture), opened here as
    /// background agent tabs when the action asked for it (--popups). The page gets no window
    /// handle back, so it loses window.opener; only http(s) addresses are opened.
    private func openBlocked(_ id: Int, _ urls: [String]) -> String {
        guard let t = tabs[id] else { return "" }
        let ok = urls.filter(Self.allowedPopup)
        let xids = ok.prefix(3).compactMap { popup(t, $0) }
        return adopt(xids, source: t, note: " (no window.opener)")
    }

    /// With `seen` false the fresh addresses and titles do not count as read by this call, so a
    /// `--json` reply does not gain `url`/`title` from a check made only to confirm positions.
    private func sync(seen: Bool = true) throws {
        loadRestored()
        let list = try safari.listTabs()
        var result: [Int: Tab] = [:]
        var slot = [Int?](repeating: nil, count: list.count)

        func assign(_ old: Tab, _ li: Int) {
            var t = old
            t.pos = list[li].ref
            t.url = list[li].url
            t.title = list[li].title
            t.visible = list[li].current
            t.xid = list[li].xid
            t.priv = old.priv || list[li].priv
            result[t.id] = t
            slot[li] = t.id
        }

        // Every listed tab has a fixed Safari id within one connection of the extension.
        var byXid: [Int: Int] = [:]
        for li in list.indices { if let x = list[li].xid { byXid[x] = li } }
        for old in tabs.values { if let x = old.xid, let li = byXid[x] { assign(old, li) } }

        // After a reconnect: worked-in tabs are found by the handle in the page, never by position.
        let looseOld = tabs.values.filter { result[$0.id] == nil && $0.handle != nil && $0.xid == nil }.sorted { $0.id < $1.id }
        if !looseOld.isEmpty {
            var probed: [Int: String] = [:]
            for old in looseOld {
                for li in list.indices where slot[li] == nil {
                    if probed[li] == nil {
                        probed[li] = (try? safari.js(list[li].ref, "window.__smcp?__smcp.h||'':''", Expect(count: -1, url: nil, xid: list[li].xid)))?.result ?? ""
                    }
                    if probed[li] == old.handle { assign(old, li); break }
                }
            }
        }
        for li in list.indices where slot[li] == nil {
            var id = nextTab, handle: String?
            // A private tab is saved without its address, so it can only match a private tab.
            let cands = restored.indices.filter { k in
                result[restored[k].id] == nil && (restored[k].url.isEmpty ? list[li].priv : sameHost(restored[k].url, list[li].url))
            }
            if !cands.isEmpty, let h = (try? safari.js(list[li].ref, "window.__smcp?__smcp.h||'':''", Expect(count: -1, url: nil, xid: list[li].xid)))??.result,
               !h.isEmpty, let k = cands.first(where: { restored[$0].handle == h }) {
                id = restored[k].id
                handle = h
                restored.remove(at: k)
            } else {
                nextTab += 1
            }
            let t = Tab(id: id, pos: list[li].ref, url: list[li].url, title: list[li].title, visible: list[li].current, handle: handle, xid: list[li].xid, priv: list[li].priv)
            result[t.id] = t
            slot[li] = t.id
        }

        // A tab in a window we know is private is private too.
        let pw = Set(result.values.filter(\.priv).map(\.pos.wid))
        for (k, t) in result where !t.priv && pw.contains(t.pos.wid) { result[k]?.priv = true }
        tabs = result
        order = slot.compactMap { $0 }
        if seen {
            seenURL.formUnion(result.keys)
            seenTitle.formUnion(result.keys)
        }
        counts = [:]
        for t in list { counts[t.ref.wid, default: 0] += 1 }
        synced = true
        saveState()
        if let c = current, tabs[c] == nil {
            current = nil
            defaultLost = true
        }
    }

    /// Closes tabs opened with `open` that no call has named for `limit` seconds, except
    /// visible ones in the user's windows and ones brought forward with `show`. Returns "tN url" for each closed tab.
    func reap(olderThan limit: TimeInterval) -> [String] {
        guard !opened.isEmpty, (try? sync()) != nil else { return [] }
        let now = Date()
        var closed: [String] = []
        for id in opened.sorted() {
            guard let t = tabs[id] else { continue }
            // A visible tab is the user's view, unless its window holds only agent tabs (open --window).
            let ownWindow = !tabs.values.contains { $0.pos.wid == t.pos.wid && !opened.contains($0.id) }
            if (t.visible && !ownWindow) || shown.contains(id) { continue }
            // A tab restored from an earlier daemon starts its clock now (limit 0: at idle exit).
            let last = lastUse[id] ?? (limit > 0 ? now : .distantPast)
            lastUse[id] = last
            guard now.timeIntervalSince(last) >= limit else { continue }
            if (try? guardedOp(id, { try safari.close($0, $1) })) != nil {
                tabs[id] = nil
                opened.remove(id)
                closed.append(t.priv ? "t\(id) (private)" : "t\(id) \(t.url)")  // goes to daemon.log
                if current == id { current = nil; defaultLost = true }
            }
        }
        if !closed.isEmpty { try? sync(); saveState(); pruneRoutes() }
        return closed
    }

    private func resolve(_ a: [String: Any]) throws -> Int {
        _ = safari  // notices an extension reconnect before any position is used
        if let raw = a["tab"] {
            let s = "\(raw)"
            guard let id = Int(s.hasPrefix("t") ? String(s.dropFirst()) : s) else {
                throw ToolError("Bad tab id \(s); use an id from `safari tabs`, like t3.")
            }
            callTab = id
            if tabs[id]?.xid == nil { try sync(); relisted = true }  // unknown, or unconfirmed since a reconnect
            else { try relistOnce() }
            guard tabs[id] != nil else {
                // Never let later calls without a tab fall back to the user's visible tab instead.
                if current == nil { defaultLost = true }
                throw gone(id)
            }
            current = id
            defaultLost = false
            return id
        }
        opened = opened.filter { tabs[$0] != nil }
        if opened.count > 1 {
            throw ToolError("Several tabs opened here are open (\(opened.sorted().map { "t\($0)" }.joined(separator: ", "))); put the tab id first: safari t3 <verb> (or set SAFARI_TAB=t3).")
        }
        if let c = current {
            callTab = c
            if tabs[c] != nil, tabs[c]?.xid == nil { try sync(); relisted = true } else { try relistOnce() }
            guard tabs[c] != nil else { throw gone(c) }
            return c
        }
        if defaultLost { throw ToolError("The default tab was closed; put a tab id first (ids from `safari tabs`).") }
        try sync()
        guard let front = order.first(where: { tabs[$0]?.visible == true }) else { throw ToolError("Safari has no open tab; use `safari open <url>`.") }
        current = front
        callTab = front
        return front
    }

    private func expect(_ t: Tab, url: Bool = true) -> Expect {
        Expect(count: counts[t.pos.wid] ?? -1, url: url ? t.url : nil, xid: t.xid)
    }

    /// Set once this command has re-read Safari's tabs.
    private var relisted = false

    /// An extension without the tab-id check acts on whatever is at the position, so positions
    /// are re-read once per command. This only narrows the window to milliseconds.
    private func relistOnce() throws {
        guard !ext.checksXid, !relisted else { return }
        relisted = true
        try sync(seen: false)
    }

    /// The tab as it is now. Reading `safari` first lets a reconnect (which re-syncs) happen
    /// before the position is taken; a tab still unconfirmed after one is re-matched first.
    private func live(_ id: Int) throws -> Tab {
        _ = safari
        if tabs[id] != nil, tabs[id]?.xid == nil { try sync() }
        guard let t = tabs[id] else { throw gone(id) }
        return t
    }

    /// Runs `op` on the tab's position; Safari refuses if the tab is not what we expect,
    /// in which case positions are re-read and the call retried.
    private func guardedOp(_ id: Int, _ op: (TabRef, Expect) throws -> Bool) throws {
        for _ in 0..<3 {
            if !ext.checksXid { try sync(seen: false) }
            let t = try live(id)
            if try op(t.pos, expect(t)) { return }
            try sync()
        }
        throw ToolError("Tab t\(id) keeps changing; run `safari tabs`.")
    }

    /// Runs JavaScript in the tab after Safari has verified it is the tab we mean.
    private func exec(_ id: Int, _ code: String) throws -> String {
        for _ in 0..<3 {
            let t = try live(id)
            if let r = try safari.js(t.pos, code, expect(t)) {
                blocked.remove(id)  // the page answered, so no native dialog is holding it
                verifiedURL = t.url
                tabs[id]?.url = r.url
                seenURL.insert(id)
                return r.result
            }
            try sync()
        }
        throw ToolError("Tab t\(id) keeps changing; run `safari tabs`.")
    }

    /// JavaScript without the URL check, for polling while a navigation is in flight.
    private func poll(_ id: Int, _ code: String) -> (url: String, result: String)? {
        guard let t = try? live(id) else { return nil }
        if let r = try? safari.js(t.pos, code, expect(t, url: false)) {
            tabs[id]?.url = r.url
            seenURL.insert(id)
            return r
        }
        try? sync()
        return nil
    }

    /// Runs `body(handle)` inside the page with the agent present and the handle verified.
    /// `body` is JS statements that return a JSON envelope string.
    private func agent(_ id: Int, _ body: (String) -> String) throws -> [String: Any] {
        // A frame the extension cannot script (srcdoc, about:blank; `jsFrame`) is reached from
        // the top document: the code runs through the frame window's own Function.
        func run(_ expr: String) throws -> String {
            guard aeFrame != 0 else { return try exec(id, expr) }
            let r = try exec(id, frameJS(aeFrame, "return " + expr))
            if r == Tools.noFrame { throw ToolError("This frame cannot be reached (cross-origin, or the page blocks scripts).") }
            return r
        }
        for _ in 0..<4 {
            let h = tabs[id]?.handle
            let r = try run("(function(){if(!window.__smcp)return '\(PageAgent.absent)';\(body(h ?? ""))})()")
            if r == PageAgent.absent {
                let nh = h ?? nextID("h")
                // The main-world part is already in the page as the extension's main.js.
                let src = PageAgent.source
                let installed = aeFrame == 0
                    ? try exec(id, src + ";__smcp.h=\(jsonString(nh));'ok'")
                    : try exec(id, frameJS(aeFrame, src + ";__smcp.h=\(jsonString(nh));return 'ok'"))
                guard installed == "ok" else {
                    throw ToolError("Could not run script in this tab (still loading, showing a dialog, or not a web page).")
                }
                tabs[id]?.handle = nh
                continue
            }
            guard !r.isEmpty else { throw ScriptEmpty() }
            guard let env = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any] else {
                throw ToolError("Unexpected reply from page: \(clip(r, 120))")
            }
            if let m = env["m"] as? String {
                if tabs.values.contains(where: { $0.handle == m && $0.id != id }) {
                    // This position holds another tab we know: tabs moved since the last sync
                    // (same window count and URL, so Safari's check passed). Sync re-reads
                    // positions by Safari's tab id; nothing else needs forgetting.
                    try sync()
                    guard tabs[id] != nil else { throw gone(id) }
                } else {
                    // Agent left by an earlier session: adopt it.
                    let nh = h ?? nextID("h")
                    _ = try run("(__smcp.h=\(jsonString(nh)),'ok')")
                    tabs[id]?.handle = nh
                }
                continue
            }
            if let d = env["d"] as? [String] { dialogs += d }
            if let e = env["e"] as? String { throw ToolError(e) }
            return env
        }
        throw ToolError("Tab t\(id) keeps changing; run `safari tabs`.")
    }

    private func agentCall(_ id: Int, _ op: [String: Any]) throws -> [String: Any] {
        // In the top document the call also names the route copy we stand behind for this tab
        // (`rt`): main.js drops any other before the op runs and says what it holds (`routeReport`).
        let top = ext.frame == 0 && aeFrame == 0
        do {
            let env = try agent(id) { h in
                var o = op
                o["h"] = h
                if top { o["rt"] = routeTag[id] ?? "" }
                // Old agents stay in open documents across daemon upgrades. Check before dispatch.
                let guardMode = op["background"] as? Bool == true
                    ? "if(!__smcp.background)return JSON.stringify({e:'reload this tab before using --background'})\n" : ""
                let axGuard = op["token"] == nil ? "" : "if(!__smcp.axTokens)return JSON.stringify({e:'reload this tab before using --ax'});"
                return guardMode + axGuard + "return __smcp.call(\(jsonString(o)))"
            }
            if top, op["list"] == nil, let held = env["rt"] as? String { routeReport(id, held, env["u0"] as? String) }
            return env
        } catch is ScriptEmpty {
            throw ToolError("The page did not respond (still loading, showing a dialog, or not a web page).")
        }
    }

    private func pick(_ a: [String: Any], _ keys: [String]) -> [String: Any] {
        var o: [String: Any] = [:]
        for k in keys { if let v = a[k] { o[k] = v } }
        return o
    }

    private func page(_ op: String, _ a: [String: Any], _ keys: [String]) throws -> String {
        let id = try resolve(a)
        var o = pick(a, keys)
        o["op"] = op
        // Valid on one origin only: the agent checks it in the step that acts, and one from
        // before this check does not acknowledge it.
        let origin = a["origin"] as? String
        if let origin { o["o"] = origin }
        let frame = try frameOf(&o, id)
        let env = try inFrame(frame) { try agentCall(id, o) }
        if origin != nil, env["oo"] == nil { throw ToolError("this tab carries an older page agent; reload the tab and retry") }
        var v = env["v"] as? String ?? ""
        if op == "read", frame == 0, a["ref"] == nil, a["selector"] == nil { v += frameBlocks(id, o) }
        return v
    }

    // MARK: frames (extension only)

    /// Refs like f12e5 point into child frame 12. Strips the frame from `ref` (or from the
    /// keys of `fields`) so the frame's own agent understands it, and returns the frame.
    /// Safari's frame ids are long; the model sees f1, f2… per tab instead.
    private var frameIDs: [Int: [Int]] = [:]
    /// Per tab, the frame the last targeted act went to: focus is there, so keys without a target follow it.
    private var focusFrame: [Int: Int] = [:]

    private func frameOf(_ o: inout [String: Any], _ tab: Int) throws -> Int {
        func split(_ r: String) -> (Int, String)? {
            guard let m = r.wholeMatch(of: #/f(\d+)(e\d+)/#), let f = Int(m.1) else { return nil }
            return (f, String(m.2))
        }
        var frame = 0
        if let r = o["ref"] as? String, let (f, rr) = split(r) { frame = f; o["ref"] = rr }
        if let r = o["to"] as? String, let (f, rr) = split(r) {
            guard f == frame else { throw ToolError("drag works within one frame") }
            o["to"] = rr
        }
        if let fields = o["fields"] as? [String: Any] {
            var out: [String: Any] = [:]
            var seen = Set<Int>()
            for (k, v) in fields {
                if let (f, rr) = split(k) { seen.insert(f); out[rr] = v } else { seen.insert(0); out[k] = v }
            }
            guard seen.count <= 1 else { throw ToolError("fields must all be in the same frame") }
            frame = seen.first ?? 0
            o["fields"] = out
            if let s = o["submit"] as? String, let (_, rr) = split(s) { o["submit"] = rr }
        }
        if frame == 0 { return 0 }
        guard let list = frameIDs[tab], frame >= 1, frame <= list.count else { throw ToolError("frame f\(frame) is unknown; read again") }
        return list[frame - 1]
    }

    private func inFrame<T>(_ f: Int, _ body: () throws -> T) rethrows -> T {
        guard f != 0 else { return try body() }
        // A negative id is a frame reached from the top document (srcdoc frames with the extension).
        if f > 0 {
            ext.frame = f
            defer { ext.frame = 0 }
            return try body()
        }
        aeFrame = abs(f)
        defer { aeFrame = 0 }
        return try body()
    }

    /// A frame the extension cannot script (srcdoc, about:blank), reached from the top document
    /// as its 1-based index among the iframes. Only same-origin frames whose CSP allows Function.
    private var aeFrame = 0
    static let noFrame = "__smcp_noframe__"

    /// JS for the top document that runs `body` (a function body) inside frame `i`.
    private func frameJS(_ i: Int, _ body: String) -> String {
        "(function(){var F=document.querySelectorAll('iframe,frame')[\(i - 1)],W=null;try{W=F&&F.contentWindow;if(W&&!W.document)W=null}catch(e){W=null}"
            + "if(!W)return '\(Tools.noFrame)';try{return String(W.Function(\(jsonString(body)))())}catch(e){return '\(Tools.noFrame)'}})()"
    }

    /// The top document's visible iframes, with whether the top document can script them.
    private func aeFrames(_ id: Int) -> [(id: Int, url: String, ok: Bool)] {
        let js = "JSON.stringify([].map.call(document.querySelectorAll('iframe,frame'),function(f,i){var r=f.getBoundingClientRect(),u='',ok=0;"
            + "try{u=f.contentWindow.location.href;f.contentWindow.Function('');ok=1}catch(e){u=u||f.src||''}return[i+1,u,ok,r.width>20&&r.height>20?1:0]}))"
        guard let r = try? exec(id, js), let list = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [[Any]] else { return [] }
        return list.compactMap { x in
            guard x.count == 4, let i = x[0] as? Int, let u = x[1] as? String, (x[3] as? Int) == 1 else { return nil }
            return (i, u, (x[2] as? Int) == 1)
        }
    }

    /// The same read in each child frame, as `--- frame f12 <url>` blocks with frame refs.
    private func frameBlocks(_ id: Int, _ o: [String: Any]) -> String {
        guard let t = tabs[id] else { return "" }
        var frames: [(id: Int, url: String)]
        var unread = 0
        guard let list = try? ext.frames(t.pos, expect(t)) else { return "" }
        frames = list.filter { $0.url.hasPrefix("http") }
        if list.count > frames.count {
            // Safari does not let the extension script srcdoc/about:blank frames (rich-text editors
            // such as TinyMCE); reach them from the top document.
            frames += aeFrames(id).filter { $0.ok && $0.url.hasPrefix("about:") }.map { (-$0.id, $0.url) }
        }
        var fo = o
        let fm = o["max_chars"] as? Int ?? 6000
        fo["max_chars"] = fm == 0 ? 0 : min(fm / 2, 3000)
        var out = ""
        for f in frames.prefix(8) {
            guard let body = try? inFrame(f.id, { try agentCall(id, fo)["v"] as? String }) else {
                if !f.url.hasPrefix("about:") { unread += 1 }
                continue
            }
            var list = frameIDs[id] ?? []
            if !list.contains(f.id) { list.append(f.id); frameIDs[id] = list }
            let alias = list.firstIndex(of: f.id)! + 1
            let lines = body.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            guard let first = lines.first, !first.isEmpty,
                  !["(nothing", "no match", "no link", "(no links", "no changes", "no text"].contains(where: { first.hasPrefix($0) }) else { continue }
            let pre = "f\(alias)"
            let fixed = lines.map { l -> String in
                if l.hasPrefix("- e") && l.split(separator: " ").dropFirst().allSatisfy({ $0.wholeMatch(of: #/e\d+/#) != nil }) {
                    return "-" + l.split(separator: " ").dropFirst().map { " " + pre + $0 }.joined()
                }
                return String(l).replacing(#/^([+~] )?(e\d+ )/#) { m in (m.1.map(String.init) ?? "") + pre + m.2 }
            }
            out += "\n--- frame \(pre) \(clip(f.url, 120))\n" + fixed.joined(separator: "\n")
        }
        if unread > 0 { out += "\n(\(unread) iframe\(unread > 1 ? "s" : "") not read: the extension could not reach them)" }
        return out
    }

    // MARK: loading

    private struct PageState {
        /// document.readyState, or "old" for a document marked before navigating away,
        /// or "leaving" once it has started to unload.
        let ready: String
        let url: String
        /// HTTP status of the document, 0 when unknown.
        let status: Int
        /// False when nothing on the page has changed since the last act call.
        let changed: Bool
        let title: String
        /// Safari's URL for the tab, which already shows a navigation that has not committed.
        let tabURL: String

        private func bare(_ u: String) -> String {
            var b = u.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? u
            if b.hasSuffix("/") { b.removeLast() }
            return b
        }

        /// Safari is heading somewhere else but still shows this document.
        var pending: Bool { !tabURL.isEmpty && bare(tabURL) != bare(url) && !url.hasPrefix("safari-resource:") }
    }

    /// Value of the marker put on the document we are navigating away from. Unique per
    /// navigation, so a marked document restored by back/forward does not count as old.
    private var mark = 0
    private var stateJS: String {
        "(window.__smcpOld===\(mark)?'old':window.__smcp&&__smcp.bye&&Date.now()-__smcp.bye<10000?'leaving':document.readyState)+'\\n'+location.href+'\\n'+((performance.getEntriesByType('navigation')[0]||{}).responseStatus||0)+'\\n'+(window.__smcp&&__smcp.fx===0?0:1)+'\\n'+document.title"
    }

    private func peek(_ id: Int) -> PageState? {
        guard let r = poll(id, stateJS) else { return nil }
        let f = r.result.split(separator: "\n", maxSplits: 4, omittingEmptySubsequences: false)
        guard f.count == 5 else { return nil }
        tabs[id]?.title = String(f[4])
        seenTitle.insert(id)
        return PageState(ready: String(f[0]), url: String(f[1]), status: Int(f[2]) ?? 0, changed: f[3] != "0", title: String(f[4]), tabURL: r.url)
    }

    /// Waits for a navigation to finish. With `marked`, the old document carries a marker,
    /// so any unmarked document is the new one; otherwise a change away from `from` is.
    /// `stuck` means nothing happened: the marked document stayed and Safari was not
    /// heading anywhere.
    private func waitLoad(_ id: Int, marked: Bool, from: String?, timeout: Double, grace: Double = 1.2) -> (text: String, stuck: Bool, status: Int) {
        let start = Date()
        var moved = false
        var stuck = false
        var inPage = false
        var last: PageState?
        // A loaded page is accepted only once it is still there, at the same address, a moment
        // later: some pages redirect again by script right after loading.
        var settled: String?
        while true {
            let t = Date().timeIntervalSince(start)
            guard tabs[id] != nil else { return ("lost track of the tab while it was loading; run `safari tabs`", false, 0) }
            if let s = peek(id) {
                last = s
                // A load Safari saves as a download leaves the page where it was (marked, or
                // "leaving" after its beforeunload).
                if (s.ready == "old" || s.ready == "leaving"), s.url == from || marked, let n = dlBase, t > 0.3,
                   let tab = tabs[id], let now = safari.downloads(tab.pos, xid: tab.xid), now > n {
                    download = true
                    stuck = true
                    // The page stays: its beforeunload no longer means it is leaving.
                    _ = poll(id, "if(window.__smcp)__smcp.bye=0;''")
                    break
                }
                if s.ready == "old" {
                    // Same document, new address: an in-page navigation (fragment, pushState).
                    if let from, s.url != from { inPage = true; break }
                    if t > grace && !s.pending { stuck = true; break }
                } else if s.ready != "leaving" {
                    if marked || s.url != from { moved = true }
                    // Accept "interactive" after a few seconds: some pages never finish loading.
                    if (s.ready == "complete" && (moved || t > grace)) || (s.ready == "interactive" && moved && t > 4) {
                        if settled == s.url || t > timeout { break }
                        settled = s.url
                        usleep(250_000)
                        continue
                    }
                    settled = nil
                }
            } else {
                moved = true
            }
            if t > timeout { break }
            usleep(t < 1 ? 60_000 : 150_000)
        }
        defer { mark += 1 }
        guard let last else { return ("(page did not respond)", false, 0) }
        if last.ready == "old" { _ = poll(id, "delete window.__smcpOld;''") }
        tabs[id]?.title = last.title
        seenTitle.insert(id)
        var note = ""
        if stuck { note = download ? " (a download, no navigation)" : " (no navigation happened)" }
        else if last.ready == "old" && !inPage { note = " (the new page has not arrived yet)" }
        else if last.ready != "complete" && last.ready != "old" { note = " (still loading)" }
        let status = last.status != 0 ? last.status : tabs[id].map { safari.status($0.pos, xid: $0.xid) } ?? 0
        if status >= 400 { note += " (HTTP \(status))" }
        return ((last.title.isEmpty ? "" : clip(last.title, 80) + " | ") + clip(last.url, 200) + note, stuck, status)
    }

    // MARK: tools

    /// A tab put to sleep by the Tab Sleeper extension is a data: page with the original
    /// address in its fragment (`#tabsleeper&u=…&t=…`).
    private func sleeping(_ url: String) -> (title: String, url: String)? {
        guard url.hasPrefix("data:"), let r = url.range(of: "#tabsleeper&") else { return nil }
        let q = URLComponents(string: "?" + url[r.upperBound...])?.queryItems ?? []
        guard let u = q.first(where: { $0.name == "u" })?.value, !u.isEmpty else { return nil }
        return (q.first(where: { $0.name == "t" })?.value ?? "", u)
    }

    /// Safari never lets extensions into file:// pages, so safari cannot work in them.
    private func noFile(_ url: String) throws {
        if url.lowercased().hasPrefix("file:") {
            throw ToolError("Safari does not let extensions into file:// pages; serve the folder over HTTP instead, e.g. (cd DIR && python3 -m http.server 8765 --bind 127.0.0.1), then open http://127.0.0.1:8765/FILE")
        }
    }

    private func tabsTool(_ a: [String: Any]) throws -> String {
        switch a["action"] as? String ?? "list" {
        case "list":
            try sync()
            if order.isEmpty { return "(no tabs)" }
            var lines: [String] = []
            var lastWid: Int?
            for id in order {
                guard let t = tabs[id] else { continue }
                if let lastWid, lastWid != t.pos.wid { lines.append("-- another window --") }
                lastWid = t.pos.wid
                let s = sleeping(t.url)
                lines.append("t\(id)\(t.visible ? "*" : "")\(opened.contains(id) ? " (agent)" : "")\(t.priv ? " (private)" : "")\(s != nil ? " (sleeping)" : "") \(clip(s?.title ?? t.title, 60)) | \(clip(s?.url ?? t.url, 120))")
            }
            return lines.joined(separator: "\n")
        case "new":
            var url = a["url"] as? String ?? ""
            try noFile(url)
            if !url.isEmpty { url = Tools.withScheme(url) }
            let priv = a["private"] as? Bool ?? false
            try sync()
            // Prefer the current tab's window, but never mix private and normal tabs in one window.
            let cands = ([current].compactMap { $0 } + order).compactMap { tabs[$0] }.filter { $0.priv == priv }
            let pos: (ref: TabRef, xid: Int?)
            // A tab for a private window opens blank and gets its URL only once it is known to be
            // private: if the window is gone, `newtab` falls back to a normal one.
            var loadLater = false
            if priv, a["window"] as? Bool == true {
                pos = try openPrivateWindow(url)
            } else if !priv, a["window"] as? Bool == true {
                pos = try safari.newTab(in: nil, url: url)
            } else if priv, let wid = cands.first?.pos.wid {
                let p = try safari.newTab(in: wid, url: "")
                if p.ref.wid == wid {
                    pos = p
                    loadLater = !url.isEmpty
                } else {
                    _ = try? safari.close(p.ref, Expect(count: 1, url: nil, xid: p.xid))
                    pos = try openPrivateWindow(url)
                }
            } else if let wid = cands.first?.pos.wid {
                pos = try safari.newTab(in: wid, url: url)
            } else if priv {
                pos = try openPrivateWindow(url)
            } else {
                pos = try safari.newTab(in: nil, url: url)
            }
            try sync()
            // By Safari's tab id when it gave one: a position may already hold another tab.
            guard let id = (pos.xid != nil ? tabs.values.first { $0.xid == pos.xid } : tabs.values.first { $0.pos == pos.ref })?.id else { throw ToolError("Opened a tab but lost track of it; run `safari tabs`.") }
            if priv, tabs[id]?.priv != true {
                if let t = tabs[id] { _ = try? safari.close(t.pos, expect(t, url: false)) }
                try? sync()
                throw ToolError("Safari did not open the tab in a private window; closed it" + (loadLater ? ", nothing was loaded." : "."))
            }
            if loadLater { try guardedOp(id) { try safari.setURL($0, url, $1) } }
            current = id
            callTab = id
            defaultLost = false
            opened.insert(id)
            saveState()
            var loaded = ""
            if !url.isEmpty {
                let (text, _, status) = waitLoad(id, marked: false, from: "about:blank", timeout: 15, grace: 8)
                // Unreachable host: Safari's error page, which no script can enter. Close the tab rather
                // than hand back an id for a page that is not there (scripts use `open --id-only`).
                let errorPage = peek(id)?.url.hasPrefix("safari-resource:") == true
                if text.hasPrefix("(page did not respond)") || errorPage {
                    if let t = tabs[id] { _ = try? safari.close(t.pos, expect(t, url: false)) }
                    opened.remove(id)
                    tabs[id] = nil
                    if current == id { current = nil }
                    saveState()
                    throw ToolError("Safari could not load \(clip(url, 120)) (unreachable host, or not a web page); closed the tab it opened.")
                }
                navigated = true
                loaded = ": " + (try passCheck(id, text, status))
            }
            // Stamp the page now, so the tab keeps its id even if the daemon restarts next.
            if !url.isEmpty { _ = try? agentCall(id, ["op": "nop"]) }
            return "opened t\(id)" + loaded
        case "close":
            guard a["tab"] != nil else { throw ToolError("close needs a tab id: safari t3 close.") }
            let previous = current, wasLost = defaultLost
            let id = try resolve(a)
            try guardedOp(id) { try safari.close($0, $1) }
            tabs[id] = nil
            // Closing a tab must not change which tab is the default, except to lose it.
            current = previous == id ? nil : previous
            defaultLost = previous == id || (previous == nil && wasLost)
            try sync()
            return "closed t\(id)"
        case "select":
            let id = try resolve(a)
            try guardedOp(id) { try safari.select($0, $1) }
            try sync()
            shown.insert(id)
            return "selected t\(id)"
        case "closeagents":
            let closed = reap(olderThan: 0)
            let kept = opened.filter { tabs[$0] != nil }.sorted().map { "t\($0)" }
            return (closed.isEmpty ? "no agent tabs to close" : "closed " + closed.map { String($0.prefix { $0 != " " }) }.joined(separator: ", "))
                + (kept.isEmpty ? "" : "\n\u{1E}kept \(kept.joined(separator: ", ")) (on screen or shown; close them by id)")
        case "resize":
            return try resize(a)
        default:
            throw ToolError("action must be list, new, close or select.")
        }
    }

    /// Routes per tab, newest last. A tab's routes go to its page, where main.js routes the
    /// tab's own fetch/XHR (mocks to `mocks`). `--global` routes become the extension's network
    /// rules instead, which cover every kind of request but, in Safari, every tab: its rules
    /// ignore `tabIds`, and its request events do not reliably say which tab asked.
    private var routes: [Int: [[String: Any]]] = [:]
    private let mocks = MockServer()
    // A page's copy of its tab's routes must never outlive what this daemon stands behind. The
    // copy carries a tag (this daemon's `session` and a counter, new with every change) and a
    // lease. main.js applies it only within the lease, which is renewed while the daemon runs:
    // a daemon that died without clearing it (crash, lost tab, a site the tab has left) stops
    // altering requests within one lease. Every agent call names the tag we stand behind for
    // the tab ('' for none) and main.js drops any other copy before the call runs. Copies we
    // left on sites the tab has moved on from are tracked, so a stale one is cleared after the
    // command that brings the tab back. Exiting clears what it can reach (`shutdown`).
    /// Tag of tab id's plain routes, when it has any.
    private var routeTag: [Int: String] = [:]
    private var routeSeq = 0
    /// Per tab and site ("" for a page without an origin): the tag of the copy we left in that
    /// site's sessionStorage, and when it was written or last confirmed. One whose tag is not the
    /// tab's `routeTag` is stale. Entries go when their copy's lease is over.
    private var routeCopies: [Int: [String: (tag: String, at: Date)]] = [:]
    /// When tab id's page last took, confirmed or was asked about its routes.
    private var routeSeen: [Int: Date] = [:]
    /// The extension may lack our network rules (the call after a reconnect failed); sent again after the next call.
    private var rulesStale = false
    /// How long a page applies routes it has not heard about: longer than the daemon lives
    /// without commands plus `routeRenew` and a margin, so a running daemon's routes never lapse.
    static let routeLease = Daemon.idleLimit + 7 * 60
    /// After a call, a routed tab whose page has not confirmed its routes for this long is renewed.
    static let routeRenew: TimeInterval = 5 * 60
    static func origin(_ url: String?) -> String? {
        guard let c = URLComponents(string: url ?? ""), let h = c.host else { return nil }
        return "\(c.scheme ?? "")://\(h)" + (c.port.map { ":\($0)" } ?? "")
    }

    private func describe(_ r: [String: Any]) -> String {
        let p = (r["p"] as? String ?? "") + (r["g"] as? Bool == true ? " (global" + (r["doc"] as? Bool == true ? ", pages too)" : ")") : "")
        let hdr = { (k: String, label: String) -> String in
            let l = (r[k] as? [[String]] ?? []).map { $0[1].isEmpty ? "-\($0[0])" : "\($0[0]): \($0[1])" }
            return l.isEmpty ? "" : " \(label) " + l.joined(separator: ", ")
        }
        switch r["k"] as? String {
        case "block": return r["off"] as? Bool == true ? "\(p) → blocked (network offline)" : "\(p) → blocked"
        case "lag": return "\(p) → slowed \(r["ms"] as? Int ?? 0) ms (network slow)"
        case "redirect": return "\(p) → redirect \(r["to"] as? String ?? "")"
        case "headers": return "\(p) →" + hdr("hq", "request") + hdr("hs", "response")
        default:
            let s = r["s"] as? Int ?? 200
            let body = [101, 204, 205, 304].contains(s) ? "no body" : "\(r["n"] as? Int ?? 0) B body"
            return "\(p) → \(s) \(r["t"] as? String ?? "") (\(body)" + ((r["delay"] as? Double).map { ", \(Int($0 * 1000)) ms delay" } ?? "") + ")" + hdr("hs", "headers")
        }
    }

    /// A route pattern as a regex for the extension's rules: a glob ('*' = anything) matches
    /// the whole URL, text without '*' anywhere, re:REGEX is passed on.
    static func ruleRegex(_ p: String) -> String {
        if p.hasPrefix("re:") { return String(p.dropFirst(3)) }
        var out = ""
        for ch in p {
            if ch == "*" { out += ".*" } else if ".+?^${}()|[]\\/".contains(ch) { out += "\\" + String(ch) } else { out.append(ch) }
        }
        return p.contains("*") ? "^" + out + "$" : out
    }

    static let contentTypes = ["json": "application/json", "js": "text/javascript", "javascript": "text/javascript", "css": "text/css", "html": "text/html; charset=utf-8", "text": "text/plain; charset=utf-8", "xml": "application/xml", "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "woff2": "font/woff2", "mp4": "video/mp4"]

    /// The `--global` routes of every tab as extension rules, plus one rule per plain mock that
    /// sends requests carrying its secret marker (added by main.js) to the mock server. No
    /// "object": Safari drops a rule whose list has it next to other types.
    private func networkRules() -> [[String: Any]] {
        var out: [[String: Any]] = []
        var types = Set<String>()
        for r in routes.values.flatMap({ $0 }) where r["g"] as? Bool != true && r["k"] as? String == "mock" {
            let t = ["xmlhttprequest", "other"]
            types.formUnion(t)
            out.append(["action": ["type": "redirect", "redirect": ["url": (r["url"] as? String ?? "") + "/p"]],
                        "condition": ["regexFilter": "[?&]" + Tools.marker(r), "resourceTypes": t]])
        }
        for r in routes.values.flatMap({ $0 }) where r["g"] as? Bool == true {
            var t = ["sub_frame", "stylesheet", "script", "image", "font", "xmlhttprequest", "ping", "media", "websocket", "other"]
            if r["doc"] as? Bool == true { t.insert("main_frame", at: 0) }
            types.formUnion(t)
            let hs = { (k: String) in (r[k] as? [[String]] ?? []).map { h -> [String: Any] in
                h[1].isEmpty ? ["header": h[0], "operation": "remove"] : ["header": h[0], "operation": "set", "value": h[1]] } }
            let action: [String: Any]
            switch r["k"] as? String {
            case "block": action = ["type": "block"]
            case "redirect": action = ["type": "redirect", "redirect": ["url": r["to"] as? String ?? ""]]
            case "headers":
                var x: [String: Any] = ["type": "modifyHeaders"]
                if !hs("hq").isEmpty { x["requestHeaders"] = hs("hq") }
                if !hs("hs").isEmpty { x["responseHeaders"] = hs("hs") }
                action = x
            default: action = ["type": "redirect", "redirect": ["url": (r["url"] as? String ?? "") + "/g"]]
            }
            out.append(["action": action, "condition": ["regexFilter": Tools.ruleRegex(r["p"] as? String ?? ""), "resourceTypes": t]])
        }
        if out.isEmpty { return [] }
        // Our own answers must not be redirected again. Safari ignores every rule when an allow
        // rule names no resource types.
        out.append(["action": ["type": "allow"], "condition": ["regexFilter": "^http://127\\.0\\.0\\.1:474[0-9][0-9]/m/", "resourceTypes": Array(types)]])
        return out
    }

    /// The query parameter main.js adds to a request a plain mock answers: the mock's secret id.
    static func marker(_ r: [String: Any]) -> String {
        "__smcp_m=" + ((r["url"] as? String ?? "").split(separator: "/").last.map(String.init) ?? "")
    }

    /// The tab's own routes as main.js takes them (its fetch/XHR).
    private func pageRoutes(_ list: [[String: Any]]) -> [[String: Any]] {
        list.filter { $0["g"] as? Bool != true }.map { r in
            var o: [String: Any] = ["p": r["p"] ?? "", "k": r["k"] ?? "mock"]
            for k in ["to", "hq", "hs", "ms", "off"] { if let v = r[k] { o[k] = v } }
            if r["k"] as? String == "mock" { o["mk"] = Tools.marker(r); o["hs"] = nil }
            return o
        }
    }

    /// Routes of tabs that are gone (closed, or lost track of): their mocks are dropped, and
    /// their --global rules too (unless `send` is false: the caller sends the rules). A lost
    /// tab's page keeps its copy only until its lease ends or we contact it again: then no
    /// tag names it and main.js drops it.
    private func pruneRoutes(send: Bool = true) {
        netSeen = netSeen.filter { tabs[$0.key] != nil }
        let dead = Set(routes.keys).union(routeTag.keys).union(routeCopies.keys).union(routeSeen.keys).filter { tabs[$0] == nil }
        guard !dead.isEmpty else { return }
        for id in dead {
            for r in routes[id] ?? [] { if let u = r["url"] as? String { mocks.remove(url: u) } }
            routes[id] = nil
            routeTag[id] = nil
            routeCopies[id] = nil
            routeSeen[id] = nil
        }
        if send { _ = try? bridge.call("rules", ["rules": networkRules()], timeout: 5) }
    }

    /// A new tag for tab id's page routes after a change (none when it has no page routes), so
    /// copies of the old list, on this site or one the tab has left, are no longer named.
    private func retag(_ id: Int) {
        if pageRoutes(routes[id] ?? []).isEmpty { routeTag[id] = nil; return }
        routeSeq += 1
        routeTag[id] = "\(session).\(routeSeq)"
    }

    /// Records what tab id's page on `url`'s site (the tab's address when nil) holds now: a copy
    /// tagged `tag`, or none ('' or nil). Copies whose lease is over are dropped from the record.
    private func noteCopy(_ id: Int, _ url: String?, _ tag: String?) {
        let now = Date()
        var c = (routeCopies[id] ?? [:]).filter { now.timeIntervalSince($0.value.at) < Tools.routeLease }
        c[Tools.origin(url ?? tabs[id]?.url) ?? ""] = (tag ?? "").isEmpty ? nil : (tag!, now)
        routeCopies[id] = c.isEmpty ? nil : c
        routeSeen[id] = routeTag[id] == nil && c.isEmpty ? nil : now
    }

    /// Sends all routes to the extension, and tab `id`'s to its page. Returns a note when the
    /// page runs a main.js from before route leases.
    @discardableResult
    private func applyRoutes(page id: Int?) throws -> String? {
        pruneRoutes(send: false)  // closed tabs; the rules go out next
        do {
            _ = try bridge.call("rules", ["rules": networkRules()])
        } catch let e as ToolError {
            if e.msg.hasPrefix("unknown op") { throw ToolError("The Safari CLI Bridge extension is out of date; rebuild it with Extension/build.sh.") }
            if let m = e.msg.firstMatch(of: #/The header `([^`]+)` is not recognized/#) {
                throw ToolError("Safari lets extensions change only standard headers, and \(m.1) is not one (custom X- headers are refused)")
            }
            throw ToolError("Safari refused the route: \(e.msg)")
        }
        rulesStale = false
        guard let id else { return nil }
        return try sendRoutes(id)
    }

    /// Puts tab id's page routes, tag and a fresh lease into its page (an empty list clears the
    /// copy). A main.js from before leases answers without its state: it gets the bare list,
    /// which it keeps until the tab's session ends, and the result says so.
    private func sendRoutes(_ id: Int) throws -> String? {
        let list = pageRoutes(routes[id] ?? [])
        let lease = Int(Tools.routeLease * 1000)
        var env = try agentCall(id, ["op": "route", "list": ["o": routeTag[id] ?? "", "t": lease, "l": list]])
        var note: String?
        if !(env["v"] is [String: Any]) {
            env = try agentCall(id, ["op": "route", "list": list])
            if !list.isEmpty { note = "this page runs a main.js from before route leases (reload it, or rebuild the extension with Extension/build.sh): its routes outlive the daemon" }
        }
        noteCopy(id, env["u"] as? String, routeTag[id])
        return note
    }

    /// `safari route`: mock, block, redirect or rewrite headers of the tab's requests, of every
    /// kind: fetch/XHR, scripts, styles, images, fonts, media, frames, and with --doc the page.
    private func route(_ a: [String: Any]) throws -> String {
        let id = try resolve(a)
        let list = routes[id] ?? []
        let action = a["action"] as? String ?? "list"
        var head: String
        var next = list
        var added: [String: Any]?
        switch action {
        case "add":
            guard mocks.start() else { throw ToolError("route cannot answer requests: ports \(MockServer.ports) are all in use") }
            let p = a["pattern"] as? String ?? ""
            var r: [String: Any] = ["p": p]
            let net = a["net"] as? String
            if let net { r["net"] = net }
            if a["global"] as? Bool == true { r["g"] = true }
            if a["doc"] as? Bool == true { r["doc"] = true }
            if let hq = a["hq"] as? [[String]] { r["hq"] = hq }
            if let hs = a["hs"] as? [[String]] { r["hs"] = hs }
            var m = MockServer.Mock()
            if net == "offline" { r["k"] = "block"; r["off"] = true }
            else if net == "slow" { r["k"] = "lag"; r["ms"] = a["ms"] as? Int ?? 0 }
            else if a["block"] as? Bool == true { r["k"] = "block" }
            else if let to = a["to"] as? String { r["k"] = "redirect"; r["to"] = to }
            else if a["status"] == nil, a["body"] == nil, a["body64"] == nil, a["ctype"] == nil, a["latency"] == nil, r["hq"] != nil || r["hs"] != nil {
                r["k"] = "headers"
            } else {
                let body = (a["body64"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data((a["body"] as? String ?? "").utf8)
                var ct = a["ctype"] as? String
                if let c = ct { ct = Tools.contentTypes[c.lowercased()] ?? c }
                if ct == nil { ct = body.first.map { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") } == true ? "application/json" : "text/plain; charset=utf-8" }
                m.headers = [("Content-Type", ct!)]
                for h in r["hs"] as? [[String]] ?? [] where !h[1].isEmpty {
                    m.headers.removeAll { $0.0.lowercased() == h[0].lowercased() }
                    m.headers.append((h[0], h[1]))
                }
                m.status = a["status"] as? Int ?? 200
                m.body = body
                m.delay = a["latency"] as? Double ?? 0
                r["k"] = "mock"; r["s"] = m.status; r["t"] = ct; r["n"] = body.count
                if m.delay > 0 { r["delay"] = m.delay }
            }
            if r["k"] as? String == "mock" { r["url"] = mocks.add(m) }
            added = r
            // network offline/slow keep one entry each, apart from the user's own routes.
            if let net { next.removeAll { $0["net"] as? String == net } } else { next.removeAll { $0["p"] as? String == p && $0["net"] == nil } }
            next.append(r)
            head = net == "offline" ? "t\(id) offline: the page's fetch/XHR fail, navigator.onLine is false"
                : net == "slow" ? "t\(id) slow: the page's fetch/XHR wait \(r["ms"] as? Int ?? 0) ms before they are sent"
                : "routed " + describe(r)
            if r["g"] as? Bool == true { head += "\n\u{1E}--global: this applies to every Safari tab, the user's too, until `unroute`, t\(id) closes or the daemon exits" }
        case "remove":
            if let net = a["net"] as? String {
                guard list.contains(where: { $0["net"] as? String == net }) else { return "t\(id) was not " + (net == "offline" ? "offline" : "slowed") }
                next.removeAll { $0["net"] as? String == net }
                head = net == "offline" ? "t\(id) online again" : "t\(id) no longer slowed"
            } else if let p = a["pattern"] as? String {
                guard list.contains(where: { $0["p"] as? String == p && $0["net"] == nil }) else {
                    throw ToolError("no route \(p) on t\(id)" + (list.isEmpty ? "" : "; routes: " + list.compactMap { $0["p"] as? String }.joined(separator: ", ")))
                }
                next.removeAll { $0["p"] as? String == p && $0["net"] == nil }
                head = "removed route \(p)"
            } else {
                head = list.isEmpty ? "no routes" : "removed \(list.count) route\(list.count == 1 ? "" : "s")"
                next = []
            }
        default:
            // Asking the page first makes main.js drop a copy we do not stand behind (a stale one,
            // an earlier daemon's), so the list is what applies. A main.js from before leases cannot
            // tell them apart: when it holds routes and we have none for it, they are cleared.
            if let env = try? agentCall(id, ["op": "route"]), let n = env["v"] as? Int, n > 0, routeTag[id] == nil {
                _ = try? agentCall(id, ["op": "route", "list": [Any]()])
            }
            return list.isEmpty ? "no routes on t\(id)" : list.map(describe).joined(separator: "\n")
        }
        routes[id] = next.isEmpty ? nil : next
        let oldTag = routeTag[id]
        retag(id)
        var note: String?
        do {
            note = try applyRoutes(page: id)
        } catch {
            routes[id] = list.isEmpty ? nil : list
            routeTag[id] = oldTag
            if let u = added?["url"] as? String { mocks.remove(url: u) }
            _ = try? applyRoutes(page: id)
            throw error
        }
        for r in list where !next.contains(where: { $0["url"] as? String == r["url"] as? String }) {
            if let u = r["url"] as? String { mocks.remove(url: u) }
        }
        return head + (note.map { "\n\u{1E}" + $0 } ?? "")
    }

    /// After a load in tab `id`: its fetch/XHR routes live in the site's sessionStorage, so a
    /// new site needs them again, and a stale copy left on this site is replaced or cleared.
    /// Dialogs answered in another tab than the call's are labelled.
    private func reapplyRoutes(_ id: Int) {
        let n = dialogs.count
        _ = try? sendRoutes(id)
        if id != current, dialogs.count > n { for i in n..<dialogs.count { dialogs[i] = "(t\(id)) " + dialogs[i] } }
    }

    /// What main.js said about tab id's route copy before a call ran (it has just dropped any
    /// copy we did not name): it holds our tag, renewed, or none.
    private func routeReport(_ id: Int, _ held: String, _ url: String?) {
        guard routeTag[id] != nil || routeCopies[id] != nil else { return }
        noteCopy(id, url, held)
    }

    /// After any call, for each tab with routes or with copies left on other sites: one now on
    /// a site without its current routes (a click, a script, the user) gets them; a stale copy
    /// on this site is cleared; and one not heard from for `routeRenew` is asked again, which
    /// renews the lease or drops a stale copy wherever the tab is now.
    private func followRoutes() {
        if rulesStale {
            rulesStale = false  // once: an extension without the op keeps failing
            _ = try? bridge.call("rules", ["rules": networkRules()], timeout: 5)
        }
        let now = Date()
        for id in Set(routeTag.keys).union(routeCopies.keys).sorted() where tabs[id] != nil {
            if let c = routeCopies[id] {
                let live = c.filter { now.timeIntervalSince($0.value.at) < Tools.routeLease }
                routeCopies[id] = live.isEmpty ? nil : live
            }
            let tag = routeTag[id]
            guard tag != nil || routeCopies[id] != nil else { routeSeen[id] = nil; continue }  // nothing left anywhere
            if routeCopies[id]?[Tools.origin(tabs[id]?.url) ?? ""]?.tag != tag { reapplyRoutes(id) }
            else if now.timeIntervalSince(routeSeen[id] ?? .distantPast) > Tools.routeRenew, !blocked.contains(id) { renewRoutes(id) }
        }
    }

    // MARK: emulate

    /// Media features faked per tab (`emulate`), and where and when they were last sent: the page
    /// copy lives in one site's sessionStorage, with the route lease, so it is sent again after the
    /// tab moves to another site and renewed every routeRenew.
    private var media: [Int: [String: String]] = [:]
    // Remember origins reached by old installed extensions that persisted overrides.
    private var mediaCopies: [Int: Set<String>] = [:]
    private var mediaSent: [Int: (origin: String, at: Date)] = [:]

    private func emulate(_ a: [String: Any]) throws -> String {
        let id = try resolve(a)
        let f = a["off"] as? Bool == true ? nil : a["features"] as? [String: String]
        let n = try sendMedia(id, f)
        media[id] = f
        guard let f else { return "t\(id) emulates nothing (the page's own media again)" }
        let names = [f["scheme"], f["motion"] == "reduce" ? "reduced-motion" : f["motion"] == nil ? nil : "motion", f["media"]].compactMap { $0 }
        var out = "t\(id) emulating " + names.joined(separator: ", ")
        out += " (\(n.rules) stylesheet\(n.rules == 1 ? "" : "s") rewritten"
        if n.skipped > 0 { out += "; \(n.skipped) cross-origin left as they are" }
        return out + "; matchMedia too)"
    }

    /// Sends the tab's media features (nil: none) to main.js in its page. Rewritten and skipped sheets.
    @discardableResult
    private func sendMedia(_ id: Int, _ f: [String: String]?) throws -> (rules: Int, skipped: Int) {
        let payload: Any = f.map { ["f": $0, "t": Int(Tools.routeLease * 1000)] as [String: Any] } ?? NSNull()
        let r = try exec(id, Tools.mainCall("setMedia", [payload]))
        guard let j = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any] else {
            throw ToolError("This page has no main.js from the Safari CLI Bridge extension (reload the tab, or rebuild the extension with Extension/build.sh).")
        }
        if let e = j["e"] as? String { throw ToolError(e.contains("setMedia") ? "The extension's main.js predates emulate; rebuild it with Extension/build.sh, then reload the tab." : e) }
        let v = j["v"] as? [String: Any] ?? [:]
        let origin = Tools.origin(tabs[id]?.url) ?? ""
        if f == nil {
            mediaCopies[id]?.remove(origin)
            if mediaCopies[id]?.isEmpty == true { mediaCopies[id] = nil }
        } else { mediaCopies[id, default: []].insert(origin) }
        mediaSent[id] = f == nil ? nil : (origin, Date())
        return (v["r"] as? Int ?? 0, v["s"] as? Int ?? 0)
    }

    /// After each call: tabs that moved to another site get their media features again (a page
    /// loaded since started without them), and long-lived ones a fresh lease.
    private func followMedia() {
        for (id, origins) in mediaCopies where media[id] == nil {
            guard let t = tabs[id] else { mediaCopies[id] = nil; continue }
            if origins.contains(Tools.origin(t.url) ?? ""), !blocked.contains(id) { _ = try? sendMedia(id, nil) }
        }
        for (id, f) in media {
            guard let t = tabs[id] else { media[id] = nil; mediaSent[id] = nil; continue }
            let o = Tools.origin(t.url) ?? ""
            if id != callTab, let s = mediaSent[id], s.origin == o, Date().timeIntervalSince(s.at) < Tools.routeRenew { continue }
            if blocked.contains(id) { continue }
            _ = try? sendMedia(id, f)
        }
    }

    /// Between calls that name the tab: asks its page (wherever the tab is now, the user may
    /// have moved it) to renew the copy we name and drop any other. Runs main.js's check
    /// directly, without the agent (nothing injected, no dialogs taken). A routed page left
    /// without its routes gets them again.
    private func renewRoutes(_ id: Int) {
        let tag = routeTag[id] ?? ""
        routeSeen[id] = Date()  // tried: not again for routeRenew, whatever the answer
        guard let r = try? exec(id, Tools.mainCall("rchk", [tag])),
              let j = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any],
              let held = j["v"] as? String else { return }  // no main.js, or one from before leases
        noteCopy(id, nil, held)  // exec has refreshed the tab's address
        if held != tag { reapplyRoutes(id) }
    }

    /// JS for the extension's isolated world that runs one main.js op and returns its reply
    /// (`{"v":…}`, `{"e":…}` for an op main.js lacks), or '' when the page has no main.js.
    /// It skips the agent and its handle check: only for ops that are safe in any tab.
    static func mainCall(_ op: String, _ args: [Any]) -> String {
        let q = jsonString(["op": op, "a": args])
        return "(function(){var r='',h=function(e){r=e.detail};document.addEventListener('__smcp_r',h);"
            + "document.dispatchEvent(new CustomEvent('__smcp_q',{detail:\(jsonString(q))}));document.removeEventListener('__smcp_r',h);return r})()"
    }

    /// The daemon is exiting, and its routes end with it: clears this daemon's copies in the
    /// pages of tabs that have routes or copies of ours, and its network rules, within `budget`
    /// seconds (each call is short: a tab behind a dialog must not hold up the exit). main.js
    /// drops only copies tagged by this daemon; one from before leases has its bare list cleared.
    /// Only tabs whose position Safari's tab id confirms are reached. Copies it cannot reach
    /// (sites the tab is not on now, a page that did not answer) lapse with their lease, or are
    /// dropped when a later daemon contacts the tab.
    func shutdown(budget: TimeInterval) {
        let end = Date().addingTimeInterval(budget)
        func left() -> Double { min(1, end.timeIntervalSinceNow) }
        let ids = Set(routeTag.keys).union(routeCopies.keys).union(media.keys).filter { tabs[$0] != nil }.sorted()
        let rules = !networkRules().isEmpty
        guard (!ids.isEmpty || rules), bridge.connected else { return }
        var cleared = 0
        if !ids.isEmpty {
            // Fresh positions by Safari's tab id: one short call instead of a sync.
            var at: [Int: (w: Int, i: Int)] = [:]
            if let r = try? bridge.call("tabs", [:], timeout: left()), let l = r["ok"] as? [[String: Any]] {
                for t in l { if let x = t["id"] as? Int, let w = t["w"] as? Int, let i = t["i"] as? Int { at[x] = (w, i) } }
            }
            for id in ids where left() > 0.05 {
                guard let t = tabs[id] else { continue }
                // Only where Safari's tab id confirms the position: a main.js call arms dialog
                // answering in the page it reaches, which must never be another tab.
                guard let x = t.xid, let pos = at[x] else { continue }
                func run(_ code: String) -> String? {
                    (try? bridge.call("run", ["w": pos.w, "i": pos.i, "n": -1, "u": "*", "x": x, "code": code], timeout: left()))?["ok"] as? String
                }
                if media[id] != nil { _ = run(Tools.mainCall("setMedia", [NSNull()])) }
                guard let r = run(Tools.mainCall("rchk", ["", session + "."])) else { continue }
                if r.hasPrefix("{\"v\"") { cleared += 1 }
                else if r.hasPrefix("{\"e\""), run(Tools.mainCall("setRoutes", [[Any]()])) != nil { cleared += 1 }
            }
        }
        if rules, left() > 0.05 { _ = try? bridge.call("rules", ["rules": []], timeout: left()) }
        log("exit: route copies cleared in \(cleared) of \(ids.count) tab\(ids.count == 1 ? "" : "s") (where held)" + (rules ? "; network rules cleared" : ""))
    }

    /// Cookies of the tab's site: through the extension (all, HttpOnly too), else `document.cookie`.
    /// `act`: list (or get with `name`), set, del, clear; dump and load serve `safari state`.
    private func cookies(_ a: [String: Any]) throws -> String {
        let id = try resolve(a)
        let act = a["act"] as? String ?? "list"
        var m: [String: Any] = ["act": act]
        for k in ["name", "value", "domain", "list"] { if let v = a[k] { m[k] = v } }
        var reply: [String: Any]?
        var tries = 0
        while reply == nil {
            let t = try live(id)
            // `expect` carries this exact URL, so the extension checks the origin as it acts.
            if let want = a["origin"] as? String, let on = Tools.origin(t.url), on != want { throw ToolError("the tab is on \(on), not \(want)") }
            if a["origin"] != nil, Tools.origin(t.url) == nil { throw ToolError("state needs an http(s) page in the tab") }
            let r = try ext.cookies(t.pos, expect(t), m)
            if r["no"] != nil { break }  // a private tab whose cookie store Safari does not name
            if r["stale"] == nil { reply = r; break }
            tries += 1
            if tries == 3 { throw ToolError("Tab t\(id) keeps changing; run `safari tabs`.") }
            try sync()
        }
        let full = reply != nil
        if reply == nil {
            if m["domain"] != nil { throw ToolError("--domain is not available in this private window; only the page's own cookies are visible") }
            let v = try page("cookies", a.merging(m) { $1 }, ["act", "name", "value", "list"])
            reply = (try? JSONSerialization.jsonObject(with: Data(v.utf8))) as? [String: Any] ?? [:]
        }
        let host = URL(string: tabs[id]?.url ?? "")?.host ?? "this site"
        let partial = full ? "" : "\n\u{1E}HttpOnly cookies are not visible here (a private window whose cookie store the extension cannot reach)"
        if act == "load" { return "set \(reply?["ok"] as? Int ?? 0) cookies" + partial }
        let list = reply?["ok"] as? [[String: Any]] ?? []
        if act == "dump" {
            let d = try JSONSerialization.data(withJSONObject: list, options: [.sortedKeys, .withoutEscapingSlashes])
            return String(decoding: d, as: UTF8.self) + partial
        }
        let name = a["name"] as? String
        func line(_ c: [String: Any]) -> String {
            var v = c["value"] as? String ?? ""
            if v.count > 120 { v = v.prefix(119) + "…" }
            var s = "\(c["name"] as? String ?? "") = \(v)"
            if let d = c["domain"] as? String { s += "  \(d)\(c["path"] as? String ?? "/")" }
            if c["httpOnly"] as? Bool == true { s += " httpOnly" }
            if c["secure"] as? Bool == true { s += " secure" }
            if let e = c["exp"] as? Double {
                let f = DateFormatter()
                f.dateFormat = "yyyy-MM-dd"
                s += " until " + f.string(from: Date(timeIntervalSince1970: e))
            } else if c["domain"] != nil { s += " session" }
            return s
        }
        switch act {
        case "set":
            guard let c = list.first else { throw ToolError("Safari did not set cookie \(name ?? "")") }
            return "set " + line(c)
        case "del", "clear":
            if list.isEmpty, let name { throw ToolError("no cookie \(name) on \(host)" + partial.replacingOccurrences(of: "\n\u{1E}", with: "; ")) }
            return (act == "del" ? "deleted \(name ?? "")" : "cleared \(list.count) cookie\(list.count == 1 ? "" : "s") of \(host)") + partial
        default:
            if let name {
                guard let c = list.first else { throw ToolError("no cookie \(name) on \(host)" + partial.replacingOccurrences(of: "\n\u{1E}", with: "; ")) }
                let v = c["value"] as? String ?? ""
                let max = a["max_chars"] as? Int ?? 6000
                return max > 0 && v.count > max ? String(v.prefix(max)) + "\n\u{1E}… \(v.count - max) more chars (--max 0 for all)" : v
            }
            if list.isEmpty { return "(no cookies on \(host))" + partial }
            return list.map(line).joined(separator: "\n") + "\n\u{1E}\(list.count) cookie\(list.count == 1 ? "" : "s") on \(a["domain"] as? String ?? host)" + partial
        }
    }

    /// Sets the viewport of the tab's window to W x H. Only in a window that holds nothing but
    /// tabs opened with `open`, so the user's own windows never change size.
    private func resize(_ a: [String: Any]) throws -> String {
        guard let w = a["width"] as? Int, let h = a["height"] as? Int else { throw ToolError("width and height required") }
        let id = try resolve(a)
        try sync()
        guard var t = tabs[id] else { throw gone(id) }
        // Resizing resizes the whole window: a tab that shares one with the user's tabs (or with
        // other agent tabs) first moves into a window of its own.
        var moved = ""
        guard opened.contains(id) else { throw ToolError("Only tabs opened by safari can be resized.") }
        if tabs.values.contains(where: { $0.pos.wid == t.pos.wid && $0.id != id }) {
            guard !t.priv else {
                throw ToolError("t\(id) is a private tab in a shared window; open one with `safari open URL --private --window` and resize that.")
            }
            let cur = try live(id)
            guard try safari.moveToWindow(cur.pos, xid: cur.xid) else {
                throw ToolError("The Safari CLI Bridge extension is out of date and cannot move tabs; rebuild it with Extension/build.sh, or use `safari open URL --window`.")
            }
            try sync()
            guard let now = tabs[id] else { throw gone(id) }
            t = now
            moved = "moved t\(id) to a window of its own · "
        }
        func size() throws -> [Int] {
            let v = try exec(id, "[outerWidth,outerHeight,innerWidth,innerHeight].join(',')").split(separator: ",").compactMap { Int($0) }
            guard v.count == 4 else { throw ToolError("Could not read the window size (page not responding).") }
            return v
        }
        // The window frame includes the toolbar: aim the outer size at viewport + chrome, twice
        // because the chrome can change with the width (a toolbar that wraps).
        // Safari re-lays out its toolbar a moment after a resize, so measure until it settles.
        func settled() throws -> [Int] {
            var v = try size()
            for _ in 0..<6 {
                usleep(150_000)
                let n = try size()
                if n == v { break }
                v = n
            }
            return v
        }
        var v = try size()
        for _ in 0..<3 {
            if v[2] == w && v[3] == h { break }
            try sync(seen: false)
            guard let now = tabs[id], now.xid == t.xid, now.pos.wid == t.pos.wid, opened.contains(id),
                  !tabs.values.contains(where: { $0.pos.wid == t.pos.wid && $0.id != id }) else {
                throw ToolError("The window changed before resize.")
            }
            guard try safari.resize(t.pos.wid, xid: t.xid, width: w + v[0] - v[2], height: h + v[1] - v[3]) else {
                throw ToolError("The Safari CLI Bridge extension is out of date and cannot resize; rebuild it with Extension/build.sh.")
            }
            usleep(200_000)
            v = try settled()
        }
        let note = v[2] == w && v[3] == h ? "" : " (asked \(w)x\(h); the screen or Safari's minimum size limits it)"
        return moved + "t\(id) viewport \(v[2])x\(v[3])" + note
    }

    /// A new private window: through the extension if Safari lets it, else File > New Private
    /// Window via Accessibility, then the window that was not there before.
    private func openPrivateWindow(_ url: String) throws -> (ref: TabRef, xid: Int?) {
        if let r = safari.newPrivateWindow(url: url) { return r }
        let before = Set(try safari.listTabs().map(\.ref.wid))
        guard Capture.newPrivateWindow() else {
            throw ToolError("Opening a private window needs Accessibility permission for the app running safari (your terminal) (System Settings > Privacy & Security > Accessibility).")
        }
        for _ in 0..<30 {
            usleep(100_000)
            // A new window that is not private is someone else's: it never gets the URL.
            if let t = try safari.listTabs().first(where: { !before.contains($0.ref.wid) && $0.priv }) {
                if !url.isEmpty { _ = try safari.setURL(t.ref, url, Expect(count: -1, url: nil, xid: t.xid)) }
                return (t.ref, t.xid)
            }
        }
        throw ToolError("Safari opened a private window, but the extension cannot see it: in Safari > Settings > Extensions, turn on Allow in Private Browsing for Safari CLI Bridge.")
    }

    private func navigate(_ a: [String: Any]) throws -> String {
        guard var url = a["url"] as? String, !url.isEmpty else { throw ToolError("url required") }
        try noFile(url)
        let id = try resolve(a)
        // Mark the current document so the wait below cannot mistake it for the new one.
        mark += 1
        let from: String
        do {
            from = try exec(id, "window.__smcpOld=\(mark);location.href")
        } catch let e as ToolError {
            // A blank tab (about:blank, a new tab) is out of the extension's reach; just load.
            let cur = tabs[id]?.url ?? ""
            guard cur.isEmpty || cur.hasPrefix("about:") || cur.hasPrefix("favorites:"), !["back", "forward", "reload"].contains(url) else { throw e }
            from = cur
        }
        switch url {
        case "back", "forward":
            // A history of one entry has nowhere to go; say so at once instead of waiting.
            if try exec(id, "history.length<=1?(delete window.__smcpOld,'no'):(history.\(url)(),'')") == "no" {
                return "no \(url) history; still on " + (tabs[id]?.url ?? "")
            }
        case "reload": _ = try exec(id, "location.reload();''")
        default:
            url = Tools.withScheme(url)
            try guardedOp(id) { try safari.setURL($0, url, $1) }
        }
        usleep(100_000)
        let (text, _, status) = waitLoad(id, marked: true, from: url == "reload" ? nil : from, timeout: 15, grace: 1.5)
        navigated = true
        if !["back", "forward", "reload"].contains(url), let s = peek(id), s.url.hasPrefix("safari-resource:") {
            throw ToolError("Safari could not open \(clip(url, 120)) (\(clip(s.title, 60))); the tab now shows Safari's error page.")
        }
        // Nothing answered: usually Safari's error page (unreachable host), which no script can enter.
        if text.hasPrefix("(page did not respond)") {
            try? sync()
            let t = tabs[id]
            throw ToolError("Safari could not load \(clip(url, 120)): the page did not respond" + (t.map { "; the tab shows \(jsonString(clip($0.title, 60))) | \(clip($0.url, 120))" } ?? ""))
        }
        return try passCheck(id, text, status)
    }

    /// A URL as typed (`cimri.com/arama?q=a:b`) with its scheme: http for this machine, https
    /// for the rest; one that has a scheme (or is about:, data:, blob:, javascript:) as it is.
    static func withScheme(_ url: String) -> String {
        let l = url.lowercased()
        if l.contains("://") || ["about:", "data:", "blob:", "javascript:"].contains(where: { l.hasPrefix($0) }) { return url }
        let host = l.prefix { !"/?#".contains($0) }
        let local = host == "localhost" || host.hasPrefix("localhost:") || host.hasPrefix("127.") || host.hasPrefix("[::1]")
        return (local ? "http://" : "https://") + url
    }

    /// localhost, 127.*, ::1: a server on this machine (URL.host, with or without brackets).
    static func isLoopback(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h == "::1" || h == "[::1]" || h.wholeMatch(of: #/127(\.\d+){3}/#) != nil
    }

    // MARK: bot checks and pacing

    /// Per-site pacing for navigations; the client sleeps on the slots it hands out.
    let rate = Rate()

    /// The kind of bot check the page shows ("cloudflare", "captcha"…, "blocked" for a block page
    /// that no check follows), "" for none, "~" while loading.
    /// A captcha on a normal page (a login form) does not count: it needs a check-like title,
    /// an HTTP error, or a page with almost nothing else on it.
    private let botJS = #"(function(){if(document.readyState!=='complete')return'~';var d=document,t=(d.title||'').trim(),st=(performance.getEntriesByType('navigation')[0]||{}).responseStatus||0,"#
        + #"n=d.querySelectorAll('a[href],button,input:not([type=hidden]),select,textarea').length,k='',"#
        + #"tm=/^(just a moment|bir dakika|attention required|checking your browser|access denied|please wait|one more step|are you a (robot|human)|security check|güvenlik doğrulamas)/i.test(t);"#
        + #"if(d.querySelector('#challenge-form,#challenge-running,#cf-challenge-running,#cf-please-wait,script[src*="/cdn-cgi/challenge-platform"]'))k='cloudflare';"#
        + #"else if(d.querySelector('#px-captcha'))k='perimeterx';"#
        + #"else if(d.querySelector('iframe[src*="hcaptcha.com"],iframe[src*="recaptcha"],iframe[src*="challenges.cloudflare.com"],.g-recaptcha,.h-captcha,.cf-turnstile'))k='captcha';"#
        + #"else if(d.querySelector('#cf-error-details,[data-translate="block_headline"],.cf-error-code')||(st===403&&/^(attention required|access denied)/i.test(t)))k='blocked';"#
        + #"else if(tm)k='bot check';return k&&(tm||st>=400||n<6)?k:''})()"#

    private func host(_ id: Int) -> String { URL(string: tabs[id]?.url ?? "")?.host ?? "" }

    /// After a load: a bot-check page that passes by itself is waited out (the result then
    /// describes the real page); one that does not is an error naming the tab, so `&&` chains stop.
    /// Either way the site is paced more slowly for the rest of the session. A block page is an
    /// error at once, and the site's loads are refused for 15 min. `status` is waitLoad's.
    private func passCheck(_ id: Int, _ text: String, _ status: Int) throws -> String {
        var text = text
        let h = host(id)
        if status == 429 || status == 503 { text += rate.backoff(host: h) }
        guard let k = poll(id, botJS)?.result, !k.isEmpty, k != "~" else { return text }
        if k == "blocked" {
            let site = h.isEmpty ? "the site" : rate.hold(host: h, for: 900)
            throw ToolError("t\(id): \(site) blocked this browser (block page\(status >= 400 ? ", HTTP \(status)" : "")). Waiting, solving or reloading will not clear it; do not retry or re-submit. Tell the user."
                + (h.isEmpty ? "" : " Loads of \(site) are held for 15 min (safari rate \(site) reset ends that)."), kind: "blocked")
        }
        let what = ["cloudflare": "Cloudflare check", "perimeterx": "PerimeterX check"][k] ?? k
        let limit: Double = k == "cloudflare" || k == "bot check" ? 20 : 10
        let start = Date()
        var clear = 0
        while Date().timeIntervalSince(start) < limit {
            usleep(400_000)
            guard tabs[id] != nil else { throw gone(id) }
            let r = poll(id, botJS)?.result
            clear = r == "" ? clear + 1 : 0
            if clear >= 2, let s = peek(id) {
                tabs[id]?.title = s.title
                tabs[id]?.url = s.url
                seenTitle.insert(id)
                seenURL.insert(id)
                let st = s.status >= 400 ? " (HTTP \(s.status))" : ""
                // Backoff counts from now, after the wait.
                return (s.title.isEmpty ? "" : clip(s.title, 80) + " | ") + clip(s.url, 200) + st + " (passed a \(what))" + rate.backoff(host: h)
            }
        }
        throw ToolError("t\(id): \(what) on \(h) did not clear in \(Int(limit)) s\(rate.backoff(host: h)). Show it to the user (safari t\(id) show), ask them to solve it, then: safari t\(id) wait --load", kind: "check")
    }

    /// Answers the client before a navigation: how long to wait for this site's next slot.
    func reserve(_ a: [String: Any]) -> [String: Any] {
        var u = a["url"] as? String ?? ""
        if ["", "back", "forward", "reload"].contains(u) {
            guard a["tab"] != nil || current != nil, let id = try? resolve(a) else { return ["wait": 0] }
            u = tabs[id]?.url ?? ""
        } else { u = Tools.withScheme(u) }
        guard let h = URL(string: u)?.host else { return ["wait": 0] }
        // After a block page the site is held: no new loads or reloads (back and forward still go).
        if !["back", "forward"].contains(a["url"] as? String ?? ""), let held = rate.heldFor(host: h) {
            return ["wait": 0, "held": held.secs, "site": held.key]
        }
        func rule(_ k: String) -> Rate.Rule? { (a[k] as? [Double]).flatMap { $0.count == 2 ? Rate.Rule(lo: $0[0], hi: $0[1]) : nil } }
        // A site without a rule still gets 2-4 s between loads (its first load goes at once); a server
        // on this machine does not.
        let floor = Tools.isLoopback(h) ? nil : Rate.Rule(lo: 2, hi: 4)
        guard let r = rate.reserve(host: h, override: rule("delay"), fallback: rule("fallback") ?? floor) else { return ["wait": 0] }
        return ["wait": r.wait, "site": r.key]
    }

    /// What `settle` saw right after an action. `act` builds the result line from it, never by
    /// looking into the agent's text, which carries page-controlled names and values.
    private enum Settled: Equatable {
        /// The page or its address changed; `title | url` of where it is now, and its HTTP status.
        case navigated(String, Int)
        /// Nothing on the page reacted (judged only for clicks, keys, hovers, drags, submits).
        case unchanged
        /// Same page: changed in place, or not judged.
        case same
    }

    /// Reports a navigation the action caused, so the model need not look.
    private func settle(_ id: Int, href: String, tabURL: String, wasReady: Bool, twice: Bool) -> Settled {
        var changed = true
        for wait: useconds_t in twice ? [120_000, 250_000] : [120_000] {
            usleep(wait)
            // A failed peek can just mean the window's tab count changed (poll has re-synced): look
            // again before calling it a navigation.
            guard let s = peek(id) ?? peek(id) else { let w = waitLoad(id, marked: false, from: href, timeout: 10); return .navigated(w.text, w.status) }
            if s.url != href || s.ready == "leaving" || (wasReady && s.ready != "complete") {
                let w = waitLoad(id, marked: false, from: href, timeout: 10)
                return w.stuck && download ? .same : .navigated(w.text, w.status)
            }
            if s.tabURL != tabURL {
                // Safari has the new address but still shows the old document: mark it and wait.
                mark += 1
                _ = poll(id, "if(location.href===\(jsonString(href)))window.__smcpOld=\(mark);''")
                let (text, stuck, status) = waitLoad(id, marked: true, from: href, timeout: 10, grace: 1.5)
                return stuck ? .same : .navigated(text, status)
            }
            changed = s.changed
        }
        // Synthetic events are ignored by some pages; tell the model when nothing reacted.
        return twice && !changed ? .unchanged : .same
    }

    /// Prefixes the refs in an agent result from a child frame with the frame's alias
    /// (`e5` → `f1e5`), as `read` showed them. Names, values, roles and option texts come from
    /// the page, so a ref counts only where the agent writes one: outside JSON strings, after
    /// one of the agent's own lead-ins, and in its shape (`e5 role "name"`, `! e5: …`, `ref e5 is …`).
    static func frameRefs(_ s: String, _ alias: String) -> String {
        // Scalars, not Characters: a quote followed by a combining mark is still a quote.
        let c = Array(s.unicodeScalars)
        func at(_ k: Int, _ w: String) -> Bool {
            let u = Array(w.unicodeScalars)
            return k >= 0 && k + u.count <= c.count && c[k..<k + u.count].elementsEqual(u)
        }
        func before(_ i: Int, _ w: String) -> Bool { at(i - w.unicodeScalars.count, w) }
        let leads = ["\n", ", ", ": ", "clicked ", "dragged ", "hovered ", "filled ", "typed into ", "scrolled ", " to ", " in ", " on "]
        // ` role words "` after the ref, as desc() writes it.
        func desc(_ j: Int) -> Bool {
            func word(_ u: Unicode.Scalar) -> Bool { u != "\"" && !u.properties.isWhitespace }
            var k = j, words = 0
            while k + 1 < c.count, c[k] == " " {
                if c[k + 1] == "\"" { return words > 0 }
                guard word(c[k + 1]) else { return false }
                k += 1
                while k < c.count, word(c[k]) { k += 1 }
                words += 1
            }
            return false
        }
        func isRef(_ i: Int) -> Bool {
            var j = i + 1
            while j < c.count, ("0"..."9").contains(c[j]) { j += 1 }
            guard j > i + 1 else { return false }
            // `ref e5 is stale`, and a failed field of a form: `! e5: …`.
            if before(i, "ref ") { return at(j, " is ") }
            if (i == 2 && at(0, "! ")) || before(i, "\n! ") { return desc(j) || at(j, ": ") }
            return desc(j) && (i == 0 || leads.contains { before(i, $0) })
        }
        var out = String.UnicodeScalarView()
        var quoted = false
        var i = 0
        while i < c.count {
            let ch = c[i]
            if quoted {
                out.append(ch)
                if ch == "\\", i + 1 < c.count, c[i + 1] != "\n" { out.append(c[i + 1]); i += 2; continue }
                // JSON.stringify escapes newlines, so a raw one always ends a stray quote.
                if ch == "\"" || ch == "\n" { quoted = false }
            } else {
                if ch == "\"" { quoted = true }
                else if ch == "e", isRef(i) { out.append(contentsOf: alias.unicodeScalars) }
                out.append(ch)
            }
            i += 1
        }
        return String(out)
    }

    private func backgroundAX(_ id: Int, _ a: [String: Any]) throws -> String {
        guard a["background"] as? Bool == true, let action = a["action"] as? String,
              ["click", "fill"].contains(action), a["fields"] == nil, a["submit"] == nil,
              (a["ref"] as? String)?.hasPrefix("f") != true else {
            throw ToolError("--ax requires --background and one top-level button, checkbox or text field")
        }
        guard Input.trusted(prompt: false) else { throw ToolError("--ax requires Accessibility permission") }
        try sync()
        guard let tab = tabs[id], tab.visible, let xid = tab.xid,
              tabs.values.filter({ $0.visible && $0.url == tab.url }).count == 1 else {
            throw ToolError("--ax needs one selected tab with this URL; no tabs were switched")
        }
        let wid = try cg(tab.pos.wid)
        guard Capture.onScreen(wid) else { throw ToolError("--ax: the tab's window is on another desktop (Space), minimized or hidden. No action sent") }
        let token = UUID().uuidString
        var op = pick(a, ["ref", "selector", "action", "background"])
        op["token"] = token
        defer { _ = try? agentCall(id, ["op": "axEnd", "token": token, "cancel": true]) }
        op["op"] = "axInfo"
        guard let target = try agentCall(id, op)["v"] as? [String: Any],
              let dom = target["dom"] as? String, let role = target["role"] as? String,
              let node = target["node"] as? String,
              action == "fill" ? role == "AXTextField" : ["AXButton", "AXCheckBox"].contains(role) else {
            throw ToolError("--ax could not identify a supported target")
        }
        let text = action == "fill" ? a["text"] as? String : nil
        try BackgroundAX.perform(wid: wid, url: tab.url, dom: dom, role: role, text: text) {
            try sync(seen: false)
            guard let now = tabs[id], now.visible, now.xid == xid, now.url == tab.url, now.pos.wid == tab.pos.wid, try cg(now.pos.wid) == wid else {
                throw ToolError("--ax target tab changed; no action sent")
            }
            op["op"] = "axStart"
            op["role"] = role
            op["dom"] = dom
            op["node"] = node
            guard try agentCall(id, op)["v"] as? Bool == true else {
                throw ToolError("--ax could not arm the page guards; no action sent")
            }
        }
        var finish: [String: Any] = ["op": "axEnd", "token": token]
        finish["text"] = text
        guard let result = try agentCall(id, finish)["v"] as? String else {
            throw ToolError("--ax could not verify the action; do not repeat automatically")
        }
        focusFrame[id] = 0
        return result
    }

    private func act(_ a: [String: Any]) throws -> String {
        guard let action = a["action"] as? String else { throw ToolError("action required") }
        let background = a["background"] as? Bool == true
        if background && a["os"] as? Bool == true { throw ToolError("--background cannot use --os") }
        let id = try resolve(a)
        if a["ax"] as? Bool == true { return try backgroundAX(id, a) }
        if action == "select", a["os"] as? Bool == true { throw ToolError("select does not take --os") }
        if action == "wait" { return try waitFor(id, a) }
        if action == "dialog" {
            try sync(seen: false)
            if background, blocked.contains(id) { throw ToolError("--background cannot answer a native dialog") }
            if !background, let r = try nativeDialog(id, a["text"] as? String ?? "accept") { return r }
        }
        // Tabs Safari creates from here on may be popups of this action (adoptPopups).
        let mayPop = ["click", "dblclick", "key"].contains(action) || a["submit"] != nil
        if mayPop && !background { try sync(seen: false) }
        let bornN = mayPop && !background ? safari.born(after: nil)?.n : nil
        let dlN = mayPop && !background ? tabs[id].flatMap { safari.downloads($0.pos, xid: $0.xid) } : nil
        dlBase = dlN
        defer { dlBase = nil }
        let visBefore = tabs[id].flatMap { t in tabs.values.first { $0.pos.wid == t.pos.wid && $0.visible }?.id }
        var result: String
        var env: [String: Any]
        var frame = 0
        if action == "upload" || action == "drop" {
            var o = pick(a, ["ref", "selector", "x", "y", "background"])
            o["op"] = "act"
            o["action"] = action
            if let t = a["text"] as? String, !t.isEmpty { o["files"] = try files(t) }
            if let t = a["dtext"] as? String { o["text"] = t }
            env = try agentCall(id, o)
            result = env["v"] as? String ?? "ok"
        } else if a["os"] as? Bool == true {
            (result, env) = try osAct(id, action, a)
        } else {
            var o = pick(a, ["action", "ref", "x", "y", "text", "key", "dy", "fields", "selector", "to", "to_sel", "submit", "background"])
            o["op"] = "act"
            frame = try frameOf(&o, id)
            let targeted = o["ref"] != nil || o["selector"] != nil || o["x"] != nil || o["fields"] != nil
            if targeted { focusFrame[id] = frame }
            if background, !targeted, action == "key" || action == "type", let f = focusFrame[id], f != 0 {
                // Do not retry on the top document if the intended frame refused the action.
                frame = f
                env = try inFrame(f) { try agentCall(id, o) }
            } else if !targeted, action == "key" || action == "type", let f = focusFrame[id], f != 0,
               let e = try? inFrame(f, { try agentCall(id, o) }) {
                frame = f
                env = e
            } else {
                env = try inFrame(frame) { try agentCall(id, o) }
            }
            result = env["v"] as? String ?? "ok"
            if frame != 0, let alias = frameIDs[id]?.firstIndex(of: frame).map({ "f\($0 + 1)" }) {
                // Report frame refs as the model knows them, and judge page changes by the top document.
                result = Tools.frameRefs(result, alias)
                env["u"] = tabs[id]?.url ?? ""
                env["u0"] = env["u"]
                env["r"] = "complete"
            }
        }
        if ["scroll", "dialog"].contains(action) { return result }
        let twice = ["click", "dblclick", "rclick", "drag", "key", "hover"].contains(action) || a["submit"] != nil
        // The address from before the action, so a pushState route change shows up as one.
        let settled = settle(id, href: env["u0"] as? String ?? env["u"] as? String ?? "", tabURL: verifiedURL,
                             wasReady: env["r"] as? String == "complete", twice: twice)
        if case .navigated(let page, let status) = settled {
            navigated = true
            // The new page may be a bot check or a block page; an error names the action that led there.
            do { return result + " → " + (try passCheck(id, page, status)) } catch let e as ToolError { throw ToolError(result + " → " + e.msg, kind: e.kind) }
        }
        let noChange = " (no change on the page yet)"
        var unchanged = settled == .unchanged
        if a["os"] as? Bool == true {
            // osAct already put the user's visible tab back.
            let opens = (try? agentCall(id, ["op": "pops"]))?["v"] as? [[String: Any]] ?? []
            let pop = adoptPopups(id, after: bornN, link: osLink, asked: opens.compactMap { $0["u"] as? String }, visible: nil)
            osLink = ""
            return result + (unchanged && pop.isEmpty ? noChange : "") + pop
        }
        // Pages often react a moment later (a timer, an animation): give them up to 1.2 s more.
        if frame == 0, unchanged {
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 1.2 {
                usleep(150_000)
                if peek(id)?.changed == true { unchanged = false; break }
            }
        }
        // The page may still be waiting for its own requests (adding to a cart, an address lookup):
        // let them finish, so what they change is part of this result.
        let start = Date()
        var waited = false
        while Date().timeIntervalSince(start) < 2,
              let n = try? inFrame(frame, { try agentCall(id, ["op": "pend"])["v"] as? Int }), n > 0 {
            usleep(150_000)
            waited = true
        }
        if waited { usleep(150_000) }
        // Same page, changed in place: the new lines (a form result, a message), other fields that
        // changed (an address lookup, a reset) and failed requests, so the model need not read again.
        var extra = ""
        var changed = false
        if let d = try? inFrame(frame, { try agentCall(id, ["op": "delta"])["v"] as? [String: Any] }) {
            if twice, let t = d["t"] as? String, !t.isEmpty { extra += " · new text: " + t; changed = true }
            if var c = d["c"] as? String, !c.isEmpty {
                if frame != 0, let alias = frameIDs[id]?.firstIndex(of: frame).map({ "f\($0 + 1)" }) {
                    c = Tools.frameRefs(c, alias)
                }
                extra += " · also changed: " + c
                changed = true
            }
            if let f = d["f"] as? String, !f.isEmpty { extra += " · failed: " + f }
            if d["dl"] as? Int == 1 { download = true }
            let opens = d["o"] as? [[String: Any]] ?? []
            let blocked = opens.filter { $0["b"] as? Int == 1 }.compactMap { $0["u"] as? String }
            let pop = background ? "" : adoptPopups(id, after: bornN, link: d["p"] as? String ?? "",
                                  asked: opens.filter { $0["b"] as? Int != 1 }.compactMap { $0["u"] as? String }, visible: visBefore)
            if !pop.isEmpty { extra += pop; changed = true }
            if !blocked.isEmpty, a["popups"] as? Bool == true, !background {
                let opened = openBlocked(id, blocked)
                extra += opened.isEmpty ? " · popup blocked: " + blocked.prefix(3).map { clip($0, 100) }.joined(separator: ", ") + " (not opened)" : opened
                changed = true
            } else if !blocked.isEmpty {
                extra += " · popup blocked: " + blocked.prefix(3).map { clip($0, 100) }.joined(separator: ", ") + (["click", "dblclick", "key"].contains(action) && !background ? " (use --popups for supported links)" : " (check whether the form was submitted before retrying)")
                changed = true
            }
        }
        // A download leaves the page as it was; the client waits for it and names the file (reply `dl`).
        if !download, let n = dlN, let t = tabs[id], let now = safari.downloads(t.pos, xid: t.xid), now > n { download = true }
        if download { changed = true }
        // A dialog in a frame reaches the top document by postMessage, after the frame call returned.
        if frame != 0 { _ = try? agentCall(id, ["op": "nop"]) }
        // settle judges the top document right after the action; later or in-frame changes count too.
        if changed { unchanged = false }
        return result + (unchanged ? noChange : "") + extra
    }

    /// Answers a dialog Safari shows natively, via Accessibility. Only tried when the tab's last
    /// call timed out (walking AX wakes the page); otherwise act dialog sets the agent's answer.
    private func restoreSelection(_ back: Tab?, replacing id: Int) {
        guard let back, (try? sync(seen: false)) != nil,
              tabs[id]?.visible == true, tabs[id]?.pos.wid == back.pos.wid,
              let prior = tabs[back.id], prior.xid == back.xid, prior.pos.wid == back.pos.wid else { return }
        _ = try? safari.select(prior.pos, expect(prior))
        try? sync(seen: false)
    }

    private func nativeDialog(_ id: Int, _ answer: String) throws -> String? {
        guard blocked.contains(id) else { return nil }
        guard Input.trusted(prompt: false), let t = tabs[id] else {
            throw ToolError("Answering this dialog needs Accessibility permission for the app running safari (your terminal) (System Settings > Privacy & Security > Accessibility), or answer it in Safari.")
        }
        if t.visible {
            if let msg = try Capture.dialog(wid: cg(t.pos.wid), answer: answer) {
                blocked.remove(id)
                return "answered dialog \(jsonString(clip(msg, 120))) (\(answer))"
            }
            return nil
        }
        // Safari only shows a background tab's dialog once the tab is selected.
        let back = tabs.values.first { $0.pos.wid == t.pos.wid && $0.visible }
        try guardedOp(id) { try safari.select($0, $1) }
        usleep(400_000)
        defer { restoreSelection(back, replacing: id) }
        let msg = try Capture.dialog(wid: cg(t.pos.wid), answer: answer)
        blocked.remove(id)
        guard let msg else { return "no dialog found in t\(id)" }
        return "answered dialog \(jsonString(clip(msg, 120))) (\(answer))" + (back.map { "; t\($0.id) is visible again" } ?? "")
    }

    /// Polls the page until the text, ref or selector appears (or with gone, disappears).
    /// Keeps going across navigations, so it also works for "wait for the next page".
    private func waitFor(_ id: Int, _ a: [String: Any]) throws -> String {
        if a["load"] as? Bool == true {
            // The page has finished loading and is not a bot check (after the user solved one).
            let limit = min(max(a["timeout"] as? Double ?? 15, 0.5), 30)
            let (text, _, status) = waitLoad(id, marked: false, from: nil, timeout: limit, grace: 0)
            return try passCheck(id, text, status)
        }
        var o = pick(a, ["ref", "selector", "text"])
        guard !o.isEmpty else { throw ToolError("wait needs text, ref or selector") }
        o["op"] = "has"
        let frame = try frameOf(&o, id)
        let gone = a["gone"] as? Bool == true
        var limit = a["timeout"] as? Double ?? 10
        if limit > 100 { limit /= 1000 }  // given in milliseconds
        limit = min(max(limit, 0.5), 30)
        let what = (a["text"] as? String).map { "text " + jsonString($0) } ?? (a["ref"] as? String ?? (a["selector"] as? String).map { "selector " + $0 } ?? "")
        let start = Date()
        var first = true
        while true {
            if let env = try? inFrame(frame, { try agentCall(id, o) }), let v = env["v"] as? Bool, v != gone {
                if first && !gone { return "\(what) already present (it may be from before; wait for something new)" }
                return "\(what) \(gone ? "gone" : "present") after \(String(format: "%.1f", Date().timeIntervalSince(start)))s"
            }
            first = false
            if Date().timeIntervalSince(start) > limit {
                throw ToolError("timed out after \(String(format: "%g", limit))s waiting for \(what) to \(gone ? "disappear" : "appear")", kind: "timeout")
            }
            usleep(150_000)
        }
    }

    /// Files for an upload, base64-encoded for the page agent.
    private func files(_ list: String) throws -> [[String: String]] {
        let paths = list.split(separator: ",").map { NSString(string: $0.trimmingCharacters(in: .whitespaces)).expandingTildeInPath }
        guard !paths.isEmpty else { throw ToolError("upload needs the file path(s)") }
        var total = 0
        return try paths.map { p in
            guard let data = FileManager.default.contents(atPath: p) else { throw ToolError("cannot read \(p)") }
            total += data.count
            guard total <= 10_000_000 else { throw ToolError("upload is limited to 10 MB in total") }
            let ext = (p as NSString).pathExtension
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
            return ["n": (p as NSString).lastPathComponent, "t": mime, "b": data.base64EncodedString()]
        }
    }

    private func osAct(_ id: Int, _ action: String, _ a: [String: Any]) throws -> (String, [String: Any]) {
        guard Input.trusted(prompt: true) else {
            throw ToolError("Real input needs Accessibility permission for the app running safari (your terminal) (System Settings > Privacy & Security > Accessibility). Grant it and retry, or drop --os.")
        }
        // Real input goes to whatever is on screen, so the tab is shown first. The user's
        // visible tab and front app are put back afterwards.
        try sync()
        guard let w = tabs[id]?.pos.wid else { throw gone(id) }
        let back = tabs.values.first { $0.pos.wid == w && $0.visible && $0.id != id }
        let front = NSWorkspace.shared.frontmostApplication
        try guardedOp(id) { try safari.raise($0, $1) }
        defer {
            restoreSelection(back, replacing: id)
            if let front, front.bundleIdentifier != "com.apple.Safari" { front.activate() }
        }
        let wid = try cg(w)
        var tries = 0
        while !Capture.onScreen(wid) && tries < 20 { usleep(100_000); tries += 1 }
        usleep(250_000)

        // Measure only now: a background tab can lay out differently from the shown one.
        var o = pick(a, ["ref", "x", "y", "selector"])
        o["op"] = "geom"
        let env = try agentCall(id, o)
        let verified = verifiedURL
        let g = env["v"] as? [String: Any] ?? [:]
        osLink = ["click", "dblclick"].contains(action) ? g["p"] as? String ?? "" : ""
        let iw = g["iw"] as? Double ?? 0, ih = g["ih"] as? Double ?? 0
        if let cover = g["cover"] as? String, ["click", "dblclick", "rclick", "type", "fill"].contains(action) {
            throw ToolError("\(g["d"] as? String ?? "target") is covered by \(cover) at its centre; not clicking. Close what covers it, or use --xy.")
        }
        // The on-screen point is worked out only for an event that needs one: the exact viewport
        // can walk Accessibility, so keyboard-only input and untargeted scrolls never reach it.
        let hasTarget = g["x"] is Double && g["y"] is Double
        var point: CGPoint?
        func needPoint() throws -> CGPoint {
            if let point { return point }
            guard let x = g["x"] as? Double, let y = g["y"] as? Double else { throw ToolError("pass a ref or --xy x,y") }
            let view = try Capture.viewport(wid: wid, iw: iw, ih: ih, exact: true).rect
            let z = iw > 0 ? Double(view.width) / iw : 1
            let p = CGPoint(x: Double(view.minX) + x * z, y: Double(view.minY) + y * z)
            point = p
            return p
        }
        let text = a["text"] as? String ?? ""
        // Real input lands on whatever is in front: stop if that stops being this tab's window
        // (the user switched app, window or tab). Safari may still be coming forward at first.
        func inFront(wait: Bool = false) throws {
            var tries = 0
            while !Capture.isFront(wid) {
                guard wait, tries < 15 else { throw ToolError("Safari's window is no longer in front, so no more input was sent. Retry, or drop --os.") }
                usleep(100_000)
                tries += 1
            }
            try sync(seen: false)
            guard let t = tabs[id], t.visible, t.pos.wid == w else { throw ToolError("t\(id) is no longer the visible tab, so no more input was sent. Retry, or drop --os.") }
        }
        guard wid > 0 else { throw ToolError("Safari window not found; run `safari tabs`.") }
        try inFront(wait: true)

        switch action {
        case "click": Input.click(try needPoint())
        case "rclick": Input.click(try needPoint(), right: true)
        case "dblclick": Input.click(try needPoint(), count: 2)
        case "hover": Input.move(try needPoint())
        case "type", "fill":
            if !hasTarget, g["ed"] == nil { throw ToolError("nothing is focused; pass a ref") }
            // A click would drop the caret or selection already in the focused field.
            if hasTarget, action == "fill" || g["fo"] == nil { Input.click(try needPoint()); usleep(200_000) }
            if action == "fill" { try inFront(); try Input.key("cmd+a") }
            try Input.type(text) { try inFront() }
            if a["submit"] != nil { usleep(50_000); try inFront(); try Input.key("return") }
        case "key":
            guard let k = a["key"] as? String else { throw ToolError("key required") }
            if hasTarget, g["fo"] == nil { Input.click(try needPoint()); usleep(200_000); try inFront() }
            try Input.key(k)
        case "scroll":
            let dy = (a["dy"] as? Double).map { Int($0) } ?? Int(ih * 0.8)
            if hasTarget {
                Input.scroll(at: try needPoint(), dy: dy)
            } else {
                let view = try Capture.viewport(wid: wid, iw: iw, ih: ih).rect
                Input.scroll(at: CGPoint(x: view.midX, y: view.midY), dy: dy)
            }
        default:
            throw ToolError("\(action) has no os mode; drop --os.")
        }
        verifiedURL = verified
        usleep(150_000)  // let the event land before the user's tab comes back
        let what = (g["d"] as? String).map { " on " + $0 } ?? ""
        return ("real \(action)\(what)", env)
    }

    /// Whether the code has a `return` of its own, outside strings, comments and nested
    /// functions or blocks: `xs.map(x => { return x })` is still a bare expression.
    static func topLevelReturn(_ code: String) -> Bool {
        let c = Array(code.unicodeScalars)
        var i = 0, depth = 0
        func word(at j: Int) -> Bool {
            let w = Array("return".unicodeScalars)
            guard j + w.count <= c.count, Array(c[j..<j + w.count]) == w else { return false }
            func ident(_ u: Unicode.Scalar) -> Bool { u == "_" || u == "$" || u == "." || CharacterSet.alphanumerics.contains(u) }
            if j > 0, ident(c[j - 1]) { return false }
            if j + w.count < c.count, ident(c[j + w.count]), c[j + w.count] != "." { return false }
            return true
        }
        while i < c.count {
            let ch = c[i]
            switch ch {
            case "\"", "'", "`":
                i += 1
                while i < c.count, c[i] != ch { if c[i] == "\\" { i += 1 }; i += 1 }
            case "/" where i + 1 < c.count && c[i + 1] == "/":
                while i < c.count, c[i] != "\n" { i += 1 }
            case "/" where i + 1 < c.count && c[i + 1] == "*":
                i += 2
                while i + 1 < c.count, !(c[i] == "*" && c[i + 1] == "/") { i += 1 }
                i += 1
            case "{", "(", "[": depth += 1
            case "}", ")", "]": depth = max(0, depth - 1)
            case "r" where depth == 0 && word(at: i): return true
            default: break
            }
            i += 1
        }
        return false
    }

    private func js(_ a: [String: Any]) throws -> String {
        guard var code = a["code"] as? String else { throw ToolError("code required") }
        let id = try resolve(a)
        if media[id] != nil || mediaCopies[id] != nil { _ = try sendMedia(id, media[id]) }
        let slot = nextID("s")
        // js skips `__smcp.call`, which is where a page drops a route copy we no longer stand behind.
        if routeTag[id] != nil || routeCopies[id] != nil { _ = try? agentCall(id, ["op": "nop"]) }
        var prelude = ""
        if a["ref"] != nil || a["selector"] != nil || a["x"] != nil {
            // Mark the element in the DOM, which both the page's world and the extension's see.
            var o = pick(a, ["ref", "selector", "x", "y"])
            o["op"] = "mark"
            o["slot"] = slot
            let env = try agentCall(id, o)
            if let e = env["e"] as? String { throw ToolError(e) }
            prelude = "var el=document.querySelector('[data-smcp-el=\"\(slot)\"]');if(!el)throw new Error('the element is gone');el.removeAttribute('data-smcp-el');\n"
        }
        var href = ""
        func start(_ src: String) throws {
            href = try agent(id) { h in
                "if(__smcp.h!==\(jsonString(h)))return JSON.stringify({m:__smcp.h||''});var S=__smcp.slot('\(slot)');var u=location.href;(async function(){\(src)\n})().then(S.done,S.fail);return JSON.stringify({v:1,u:u})"
            }["u"] as? String ?? ""
        }
        // A bare expression is the common case; fall back to statements if it does not parse.
        while let last = code.last, last == ";" || last.isWhitespace { code.removeLast() }
        let hasReturn = Tools.topLevelReturn(code)
        var note = ""
        var inMain = false
        do {
            // The extension's own scripts cannot see page globals; run in the page via main.js.
            func startMain(_ src: String) throws -> String {
                let env = try agent(id) { h in
                    "if(__smcp.h!==\(jsonString(h)))return JSON.stringify({m:__smcp.h||''});var u=location.href;return JSON.stringify({v:__smcp.mrun('\(slot)',\(jsonString(src))),u:u})"
                }
                href = env["u"] as? String ?? ""
                return env["v"] as? String ?? ""
            }
            var v = try startMain(prelude + (hasReturn ? code : "return (\n\(code)\n)"))
            if v.hasPrefix("syntax") && !hasReturn { v = try startMain(prelude + code) }
            if v.hasPrefix("syntax") { throw ToolError("SyntaxError: " + v.dropFirst(8)) }
            if v == "ok" { inMain = true } else {
                note = v == "csp" ? " (page CSP blocks eval: ran in the extension's context, page globals not visible)"
                    : " (page loaded before the extension: ran in the extension's context, page globals not visible; reload the page)"
            }
        }
        if !inMain { do {
            try start(prelude + (hasReturn ? code : "return (\n\(code)\n)"))
        } catch is ScriptEmpty {
            do {
                try start(prelude + code)
            } catch is ScriptEmpty {
                let why = poll(id, "(function(){try{new Function(\(jsonString(code)))}catch(e){return e instanceof SyntaxError?String(e):''}return ''})()")?.result ?? ""
                throw ToolError(why.isEmpty ? "The script did not run (page still loading, showing a dialog, or not a web page)." : why)
            }
        } }

        let before = verifiedURL
        let started = Date()
        var delay: useconds_t = 10_000
        while Date().timeIntervalSince(started) < 15 {
            usleep(delay)
            delay = min(delay * 2, 250_000)
            guard let r = poll(id, "window.__smcp?__smcp.take('\(slot)'):'{\"x\":1}'"),
                  let env = (try? JSONSerialization.jsonObject(with: Data(r.result.utf8))) as? [String: Any] else { continue }
            if env["p"] != nil { continue }
            tabs[id]?.url = r.url
            if env["x"] != nil {
                navigated = true
                let w = waitLoad(id, marked: false, from: nil, timeout: 10)
                do { return "(page navigated before the script returned) " + (try passCheck(id, w.text, w.status)) } catch let e as ToolError {
                    throw ToolError("the script navigated → " + e.msg, kind: e.kind)
                }
            }
            if let e = env["e"] as? String { throw ToolError(clip(e, 600)) }
            var v = env["v"] as? String ?? "undefined"
            // A string result prints as itself, not as a JSON literal, so shell tools can use it.
            if v.hasPrefix("\""), let d = v.data(using: .utf8), let str = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) as? String { v = str }
            // Notes start with \u{1E} and are not data (Client.split); the page's result cannot make one.
            v.removeAll { $0 == "\u{1E}" }
            let max = a["max_chars"] as? Int ?? 4000
            var out = max > 0 && v.count > max ? String(v.prefix(max)) : v
            // The script sent the tab somewhere else: wait, so the next call sees the new page.
            var navigated = r.url != before
            if !navigated, code.range(of: #"location|history\.|\.submit\(|\.click\(|\.open\("#, options: .regularExpression) != nil {
                usleep(120_000)
                if let s = peek(id) { navigated = s.tabURL != before || s.url != href || s.ready != "complete" } else { navigated = true }
            }
            if navigated {
                self.navigated = true
                let w = waitLoad(id, marked: false, from: href, timeout: 10, grace: 6)
                do { out += " → " + (try passCheck(id, w.text, w.status)) } catch let e as ToolError {
                    throw ToolError("the script navigated → " + e.msg, kind: e.kind)
                }
            }
            // Notes last, each on its own line, after the data and the page it led to.
            if max > 0 && v.count > max { out += "\n\u{1E}… \(v.count - max) more chars (--max 0 for all, or -o FILE)" }
            if !note.isEmpty { out += "\n\u{1E}" + note.trimmingCharacters(in: .whitespaces) }
            return out
        }
        throw ToolError("js still running after 15 s; result discarded (the code may keep running in the page)", kind: "timeout")
    }

    private func screenshot(_ a: [String: Any]) throws -> [Content] {
        let id = try resolve(a)
        let background = a["background"] as? Bool == true
        // Only the visible tab of a window can be captured.
        try sync()
        guard let tab = tabs[id] else { throw gone(id) }
        var back: Tab?
        if !tab.visible {
            guard !background else { throw ToolError("--background cannot capture an unselected tab without switching tabs") }
            back = tabs.values.first { $0.pos.wid == tab.pos.wid && $0.visible }
            try guardedOp(id) { try safari.select($0, $1) }
            usleep(350_000)
        }
        // Put the user's visible tab back once the capture is done.
        defer { restoreSelection(back, replacing: id) }
        var o = pick(a, ["ref", "selector"])
        o["op"] = "geom"
        let g = try agentCall(id, o)["v"] as? [String: Any] ?? [:]
        guard let w = tabs[id]?.pos.wid else { throw gone(id) }
        let iw = g["iw"] as? Double ?? 0, ih = g["ih"] as? Double ?? 0
        var region = g["r"] as? [Double]
        if region == nil, let r = a["region"] as? [NSNumber] { region = r.map(\.doubleValue) }
        let maxWidth = a["max_width"] as? Int ?? 1024
        if a["full"] as? Bool == true { return try fullShot(id, w, iw: iw, ih: ih, maxWidth: maxWidth, background: background) }

        // The extension captures the visible tab itself: no Screen Recording permission needed.
        if let jpeg = safari.capture(w) {
            try stillShown(id, w)
            if let shot = Capture.recode(jpeg, viewport: CGSize(width: iw, height: ih), region: region, maxWidth: maxWidth) {
                return [.image(shot.data), .text(shotNote(shot.width, shot.height, k: shot.k, region: region))]
            }
        }

        guard !background else { throw ToolError("--background: Safari could not capture this tab through the extension") }
        let wid = try cg(w)
        let (view, bounds) = try Capture.viewport(wid: wid, iw: iw, ih: ih)
        let z = iw > 0 ? Double(view.width) / iw : 1

        var crop = view
        var origin = (x: 0.0, y: 0.0)
        if let r = region, r.count == 4 {
            crop = CGRect(x: Double(view.minX) + r[0] * z, y: Double(view.minY) + r[1] * z, width: r[2] * z, height: r[3] * z).intersection(view)
            origin = (r[0], r[1])
        }
        let shot: (data: Data, width: Int, height: Int)
        var raised = false
        if Capture.onScreen(wid) {
            shot = try Capture.jpeg(wid: wid, bounds: bounds, crop: crop, maxWidth: maxWidth)
        } else {
            // macOS only renders windows on the active Space. Show Safari for a moment, then
            // go back and let the Space switch finish so the next capture is not mid-animation.
            let front = NSWorkspace.shared.frontmostApplication
            try guardedOp(id) { try safari.raise($0, $1) }
            defer {
                if let front, front.bundleIdentifier != "com.apple.Safari" {
                    front.activate()
                    usleep(700_000)
                }
            }
            var tries = 0
            while !Capture.onScreen(wid) && tries < 20 { usleep(100_000); tries += 1 }
            usleep(250_000)
            shot = try Capture.jpeg(wid: wid, bounds: bounds, crop: crop, maxWidth: maxWidth)
            raised = true
        }
        try stillShown(id, w)

        // Tell the model how image pixels map to the viewport px that act expects.
        let k = Double(crop.width) / z / Double(shot.width)
        var note = shotNote(shot.width, shot.height, k: k, region: origin.x != 0 || origin.y != 0 ? [origin.x, origin.y] : nil)
        if raised { note += "; Safari was brought forward briefly to capture" }
        if !Capture.plainViewport(window: bounds.size, iw: iw, ih: ih) { note += "; sidebar, zoom or docked panel: the crop may include browser chrome" }
        return [.image(shot.data), .text(note)]
    }

    /// A capture takes whatever the window shows: if the tab is no longer the one on show, the
    /// image may be of another tab (the user's) and is thrown away.
    private func stillShown(_ id: Int, _ w: Int) throws {
        try sync(seen: false)
        guard let t = tabs[id], t.visible, t.pos.wid == w else { throw ToolError("the tab was switched away during capture") }
    }

    /// The whole page: scroll one viewport at a time, capture each, and stack them. Fixed and
    /// sticky elements (headers, cookie bars) are hidden after the first screen so they show once.
    private func fullShot(_ id: Int, _ w: Int, iw: Double, ih: Double, maxWidth: Int, background: Bool) throws -> [Content] {
        let info = try exec(id, "var d=document.scrollingElement||document.documentElement;[scrollX,scrollY,d.scrollHeight].join(',')").split(separator: ",").compactMap { Double($0) }
        guard info.count == 3, iw > 0, ih > 0 else { throw ToolError("Could not measure the page.") }
        let (x0, y0) = (info[0], info[1])
        let limit = min(16000, ih * 12)
        let total = min(info[2], limit)
        var raised = false
        let front = NSWorkspace.shared.frontmostApplication
        defer {
            _ = try? exec(id, "(window.__smcpHid||[]).forEach(function(e){e[0].style.setProperty('visibility',e[1],e[2])});delete window.__smcpHid;scrollTo(\(x0),\(y0));''")
            if raised, let front, front.bundleIdentifier != "com.apple.Safari" { front.activate() }
        }
        func grab() throws -> CGImage {
            var data = safari.capture(w)
            if data == nil {
                guard !background else { throw ToolError("--background: Safari could not capture this tab through the extension") }
                let wid = try cg(w)
                if !Capture.onScreen(wid) {
                    try guardedOp(id) { try safari.raise($0, $1) }
                    raised = true
                    var tries = 0
                    while !Capture.onScreen(wid) && tries < 20 { usleep(100_000); tries += 1 }
                    usleep(250_000)
                }
                let (view, bounds) = try Capture.viewport(wid: wid, iw: iw, ih: ih)
                data = try Capture.jpeg(wid: wid, bounds: bounds, crop: view, maxWidth: 10000).data
            }
            try stillShown(id, w)
            guard let d = data, let src = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw ToolError("The screenshot failed.")
            }
            return img
        }
        var slices: [(img: CGImage, y: Double)] = []
        var y = 0.0
        while true {
            let at = Double(try exec(id, "scrollTo(0,\(min(y, max(0, total - ih))));scrollY")) ?? y
            usleep(slices.isEmpty ? 250_000 : 400_000)  // paint, lazy images; Safari also limits captures per second
            slices.append((try grab(), at))
            if slices.count == 1 {
                _ = try exec(id, "var H=window.__smcpHid=[];document.querySelectorAll('body *').forEach(function(e){var p=getComputedStyle(e).position;if(p==='fixed'||p==='sticky'){H.push([e,e.style.getPropertyValue('visibility'),e.style.getPropertyPriority('visibility')]);e.style.setProperty('visibility','hidden','important')}});''")
            }
            if at + ih >= total - 1 || slices.count >= 12 { break }
            y = at + ih
        }
        let s = Double(slices[0].img.width) / iw
        let height = min(total, (slices.last!.y) + ih)
        let pw = slices[0].img.width, ph = Int((height * s).rounded())
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ToolError("Image too large.") }
        // CoreGraphics puts y = 0 at the bottom. Later slices overwrite the overlap of earlier ones.
        for sl in slices {
            let top = sl.y * s
            ctx.draw(sl.img, in: CGRect(x: 0, y: Double(ph) - top - Double(sl.img.height), width: Double(sl.img.width), height: Double(sl.img.height)))
        }
        guard let img = ctx.makeImage() else { throw ToolError("Could not build the image.") }
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { throw ToolError("Could not encode the image.") }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dst), let shot = Capture.recode(data as Data, viewport: CGSize(width: iw, height: height), region: nil, maxWidth: maxWidth) else {
            throw ToolError("Could not encode the image.")
        }
        var note = shotNote(shot.width, shot.height, k: shot.k, region: nil)
        if info[2] > height + 1 {
            note += "; top \(Int(height)) of \(Int(info[2])) px (\(slices.count) screens, the limit)\n\u{1E}page cut: for the rest, scroll and shot, or `text`"
        } else {
            note += "; whole page, \(slices.count) screens"
        }
        if raised { note += "; Safari was brought forward briefly to capture" }
        return [.image(shot.data), .text(note)]
    }

    /// Tells the model how image pixels map to the viewport px that act expects.
    private func shotNote(_ w: Int, _ h: Int, k: Double, region: [Double]?) -> String {
        var note = "\(w)x\(h)"
        let ox = region?.first ?? 0, oy = region.map { $0.count > 1 ? $0[1] : 0 } ?? 0
        if abs(k - 1) > 0.01 || ox != 0 || oy != 0 {
            note += "; viewport px = image px × \(String(format: "%.2f", k))"
            if ox != 0 || oy != 0 { note += " + (\(Int(ox)),\(Int(oy)))" }
        }
        return note
    }
}
