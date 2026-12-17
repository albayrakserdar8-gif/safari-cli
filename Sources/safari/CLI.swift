import Foundation

struct Usage: Error {
    let msg: String
}

/// argv → one `Tools` call. The only place the command syntax is defined.
enum CLI {
    /// Short help per verb; `safari help` prints them all.
    static let verbs: [(name: String, usage: String)] = [
        ("tabs", "tabs                          list tabs (* = visible)"),
        ("open", "open [URL] [--private] [--window] [--id-only] [--delay S]   new background tab → its id"),
        ("go", "[T] go URL|back|forward|reload [--delay S]  load and wait (S: seconds since the site's last load, e.g. 8-14)"),
        ("read", "[T] read [-q Q] [--all] [--full] [--diff] [--ref R] [--sel CSS] [--max N] [--offset K] [-o FILE]"),
        ("text", "[T] text [-q Q] [--diff] [--ref R] [--sel CSS] [--max N] [--offset K] [-o FILE]   page as markdown"),
        ("links", "[T] links [-q Q] [--diff] [--ref R] [--sel CSS] [--max N] [--offset K] [-o FILE]"),
        ("table", "[T] table [--sel CSS|--ref R] [--rows CSS] [--max N] [--offset K] [-o FILE]   TSV or --json (whole rows, no --offset)"),
        ("crawl", "T crawl [--next TEXT] [--pages N (5)] [--delay S] [--sel CSS|--rows CSS] [-o FILE]   from this page on: table, next page, repeat"),
        ("click", "[T] click R [--right] [--answer accept|dismiss|TEXT] [--popups] [--os|--background [--ax]]"),
        ("dblclick", "[T] dblclick R [--answer accept|dismiss|TEXT] [--popups] [--os|--background]"),
        ("hover", "[T] hover R [--os|--background]"),
        ("drag", "[T] drag R --to R2|CSS        drag and drop"),
        ("fill", "[T] fill R TEXT | fill R=V R2=V2 …  (true/false for checkboxes) [--submit] [--os|--background [--ax]]   --submit: then Enter"),
        ("check", "[T] check R | uncheck R      set a checkbox or radio (safe to repeat)"),
        ("uncheck", "[T] uncheck R"),
        ("type", "[T] type [R] TEXT [--submit] [--os|--background]   append key by key; without R into the focused field"),
        ("select", "[T] select R OPTION | select R TEXT   (option of a <select>; text in a field or editor)"),
        ("key", "[T] key KEY [R] [--popups] [--os|--background]        Enter, Escape, cmd+a, shift+Tab…"),
        ("scroll", "[T] scroll [DY] [R] [--os|--background]"),
        ("wait", "[T] wait TEXT | --ref R | --sel CSS | --load  [--gone] [--timeout S]"),
        ("upload", "[T] upload R FILE…"),
        ("dialog", "[T] dialog accept|dismiss|TEXT"),
        ("js", "[T] js CODE|- [R] [--max N] [-o FILE]   async function body; bare expression ok; R is `el`"),
        ("shot", "[T] shot [R|--sel CSS|--full] [--region x,y,w,h] [--width N] [-o FILE]   [--background]   JPEG → path; --full: whole page"),
        ("logs", "[T] logs [--net] [--errors|--warn] [--new] [-p PAT] [--id nN] [--limit N] [--clear]"),
        ("locator", "[T] locator R                 a CSS selector for R that lasts across page loads (--sel)"),
        ("highlight", "[T] highlight R [--for S (5; 0 = until --hide)] | highlight --hide   box around R in the user's view"),
        ("route", "[T] route PATTERN [--status N] [--body TEXT|@FILE] [--type CT] [--resp-header H] [--delay MS] | --block | --redirect URL | --header H  [--global [--doc]] | route --list   the tab's fetch/XHR; --global: every request kind (scripts, images, frames; --doc pages) in EVERY tab"),
        ("unroute", "[T] unroute [PATTERN]         remove one route, or all"),
        ("storage", "[T] storage [local|session] [KEY [VALUE]] [--delete KEY] [--clear] [--max N]   list, get or set web storage"),
        ("cookies", "[T] cookies [NAME [VALUE]] [--domain D] [--delete NAME] [--clear] [--max N]   list, get or set the site's cookies"),
        ("pdf", "[T] pdf [-o FILE]             the page as a paged PDF → path (a snapshot: images that need a login may be missing)"),
        ("state", "[T] state save|load FILE      the site's cookies and web storage to a file (0600) and back; load reloads"),
        ("drop", "[T] drop R FILE… [--text T]   drop files (or text) onto a drop zone"),
        ("record", "T record | T record --stop [--as playwright]   record what the user does in the tab; --stop prints it as commands (or a Playwright test)"),
        ("network", "[T] network offline|online | slow MS|fast   the page's fetch/XHR fail, or wait MS before they go"),
        ("video", "[T] video start [-o FILE.mp4] | video stop   record the tab's window (HEVC .mp4, Screen Recording permission, current desktop; switching tabs changes what is recorded)"),
        ("emulate", "[T] emulate dark|light reduced-motion|motion print|screen | emulate off   fake media features for the tab"),
        ("show", "[T] show                        make the tab visible"),
        ("close", "T close | close --agents   (--agents: every agent tab not on screen)"),
        ("resize", "[T] resize W H               viewport size of a tab you opened (moves it to its own window first)"),
        ("downloads", "downloads [--wait] [--timeout S]   recent downloads; --wait until one finishes"),
        ("rate", "rate [SITE [S|off|reset]]    pace page loads per site (S: seconds, e.g. 10 or 8-14; reset ends a hold)"),
        ("status", "status                       daemon and extension state"),
        ("stop", "stop                         stop the daemon"),
    ]

    static var help: String {
        """
        safari: drive the user's Safari. T = tab id (t3), R = ref from read (e12, f1e5).
        Elements can also be given as --sel CSS or --xy X,Y. Without T: the last tab used.
        --max N caps output (read/text/links/table 6000, js 4000; 0 = all); -o FILE writes it all.
        Notes such as "… N more chars" go to stderr (merged into stdout: after the data, as "note: …").
        --background on input and shot: never raise Safari, switch tabs or send OS events.
        --background --ax: Accessibility click or fill in a selected tab of inactive Safari.
        --json (any verb): one JSON object on stdout (ok, kind, tab, url, text or rows, notes), nothing on stderr.

        """ + verbs.filter { !["uncheck"].contains($0.name) }.map { "  safari " + $0.usage }.joined(separator: "\n")
    }

    private static let valued: [String: String] = [
        "-q": "query", "--query": "query", "--ref": "ref", "--sel": "selector", "--max": "max_chars",
        "--offset": "offset", "--xy": "xy", "--to": "to", "--answer": "answer", "--as": "as", "--text": "text", "--timeout": "timeout",
        "--region": "region", "--width": "max_width", "-p": "pattern", "--pattern": "pattern",
        "--id": "id", "--limit": "limit", "-o": "out", "--rows": "rows", "--next": "next", "--pages": "pages",
        "--delay": "delay", "--for": "secs", "--status": "status", "--body": "body", "--type": "ctype", "--redirect": "to", "--header": "hq", "--resp-header": "hs", "--delete": "del", "--domain": "domain",
    ]
    private static let flags: [String: String] = [
        "--all": "all", "--popups": "popups", "--full": "full", "--diff": "diff", "--os": "os", "--background": "background", "--ax": "ax", "--gone": "gone",
        "--private": "private", "--net": "net", "--errors": "errors", "--warn": "warn",
        "--new": "new", "--clear": "clear", "--right": "right", "--id-only": "idonly", "--wait": "wait",
        "--load": "load", "--window": "window", "--agents": "agents", "--hide": "hide", "--submit": "submit", "--block": "block", "--doc": "doc", "--global": "global", "--list": "list", "--stop": "stop",
    ]
    /// Options each verb takes.
    private static let allowed: [String: Set<String>] = {
        let page: Set = ["query", "ref", "selector", "max_chars", "offset", "diff"]
        let el: Set = ["ref", "selector", "xy", "os"]
        var options: [String: Set<String>] = [
            "tabs": [], "open": ["private", "window", "idonly", "delay"], "downloads": ["wait", "timeout"], "status": [], "stop": [], "show": [], "close": ["agents"], "resize": [], "route": ["status", "body", "ctype", "block", "list", "to", "hq", "hs", "delay", "doc", "global"], "unroute": [], "storage": ["del", "clear", "max_chars"], "cookies": ["del", "clear", "max_chars", "domain"], "state": [], "pdf": ["out"], "drop": ["ref", "selector", "xy", "text"], "record": ["stop", "as"], "video": ["out"], "emulate": [], "network": [], "locator": ["ref", "selector", "xy"], "highlight": ["ref", "selector", "xy", "secs", "hide"], "go": ["delay"],
            "read": page.union(["all", "full", "out"]), "text": page.union(["out"]), "links": page.union(["out"]),
            "table": ["ref", "selector", "rows", "max_chars", "offset", "out"],
            "crawl": ["selector", "rows", "next", "pages", "delay", "out"], "rate": [],
            "click": el.union(["answer", "right", "popups"]), "drag": ["ref", "selector", "xy", "to"], "dblclick": el.union(["answer", "popups"]), "hover": el,
            "fill": el.union(["submit"]), "check": ["ref", "selector", "xy"], "uncheck": ["ref", "selector", "xy"], "type": el.union(["submit"]), "select": el.subtracting(["os"]), "key": el.union(["popups"]), "scroll": el,
            "wait": ["ref", "selector", "gone", "timeout", "load"], "upload": el.subtracting(["os"]), "dialog": [],
            "js": ["ref", "selector", "xy", "max_chars", "out"], "shot": ["ref", "selector", "region", "max_width", "out", "full"],
            "logs": ["net", "errors", "warn", "new", "pattern", "id", "limit", "clear"],
        ]
        for verb in ["click", "dblclick", "hover", "drag", "fill", "type", "key", "scroll", "check", "uncheck", "select", "upload", "drop", "dialog", "shot"] {
            options[verb]?.insert("background")
        }
        options["click"]?.insert("ax")
        options["fill"]?.insert("ax")
        return options
    }()
    private static let global: Set = ["tabs", "open", "status", "stop", "help", "downloads", "rate"]

    static func isRef(_ s: String) -> Bool { s.wholeMatch(of: #/(f\d+)?e\d+/#) != nil }
    static func isTab(_ s: String) -> Bool { s.wholeMatch(of: #/t\d+/#) != nil }

    /// `--json` anywhere before `--`: every verb takes it (`Out.envelope`).
    static func wantsJSON(_ argv: [String]) -> Bool { argv.prefix { $0 != "--" }.contains("--json") }

    /// Returns the tool and its arguments; `help` comes back as tool "help" with the text.
    static func parse(_ argv: [String]) throws -> (tool: String, args: [String: Any], out: String?) {
        guard wantsJSON(argv) else { return try parseVerb(argv) }
        let cut = argv.firstIndex(of: "--") ?? argv.endIndex
        var (tool, args, out) = try parseVerb(argv[..<cut].filter { $0 != "--json" } + argv[cut...])
        if tool != "help" { args["json"] = true }
        if tool == "table" {
            guard args["offset"] as? Int ?? 0 == 0 else { throw Usage(msg: "table --json cannot start at a character --offset") }
            let cap = args["max_chars"] as? Int ?? 0
            guard cap == 0 || cap >= 2 else { throw Usage(msg: "table --json needs --max 0 or at least 2 characters") }
            args["max_chars"] = cap
        }
        return (tool, args, out)
    }

    private static func parseVerb(_ argv: [String]) throws -> (tool: String, args: [String: Any], out: String?) {
        var rest = argv
        var tab: String?
        if let f = rest.first, isTab(f) { tab = f; rest.removeFirst() }
        guard let verb = rest.first else { throw Usage(msg: tab == nil ? help : "missing verb after \(tab!)\n\n" + help) }
        rest.removeFirst()
        // SAFARI_TAB=t5 makes t5 the tab for commands that name none (one per agent).
        if tab == nil, !(verb == "video" && rest.first == "stop"), !global.contains(verb), !["help", "-h", "--help"].contains(verb), !(verb == "close" && rest.contains("--agents")),
           let e = ProcessInfo.processInfo.environment["SAFARI_TAB"], !e.isEmpty {
            guard isTab(e) else { throw Usage(msg: "SAFARI_TAB must be a tab id like t3, not \(e)") }
            tab = e
        }

        if ["help", "-h", "--help"].contains(verb) {
            if let v = rest.first, let u = verbs.first(where: { $0.name == v }) { return ("help", ["text": "safari " + u.usage], nil) }
            return ("help", ["text": help], nil)
        }
        guard let keys = allowed[verb] else { throw Usage(msg: "unknown verb \(verb); `safari help` lists them") }
        let usage = "usage: safari " + (verbs.first { $0.name == verb }?.usage ?? verb)
        func bad(_ m: String) -> Usage { Usage(msg: m + "\n" + usage) }
        if tab != nil, global.contains(verb) { throw bad("\(verb) takes no tab id") }
        if tab == nil, verb == "crawl" || verb == "record" || (verb == "close" && !rest.contains("--agents")) { throw bad("\(verb) needs a tab id") }
        if tab != nil, verb == "close", rest.contains("--agents") { throw bad("close --agents takes no tab id") }

        // Options anywhere; "--" ends them; negative numbers are values (scroll -400).
        var pos: [String] = []
        var o: [String: String] = [:]
        var f = Set<String>()
        var i = 0
        var done = false
        while i < rest.count {
            var a = rest[i]
            i += 1
            if done || !a.hasPrefix("-") || a == "-" || Double(a) != nil { pos.append(a); continue }
            if a == "--" { done = true; continue }
            var inline: String?
            if a.hasPrefix("--"), let eq = a.firstIndex(of: "=") {
                inline = String(a[a.index(after: eq)...])
                a = String(a[..<eq])
            }
            if let k = valued[a] {
                guard keys.contains(k) else { throw bad("\(verb) does not take \(a)") }
                guard inline != nil || i < rest.count else { throw bad("\(a) needs a value") }
                let v = inline ?? rest[i]
                if inline == nil { i += 1 }
                if ["ref", "selector", "xy", "region"].contains(k), o[k] != nil { throw bad("give \(a) only once") }
                // --header and --resp-header may repeat (kept apart by NUL, which no value contains).
                if k == "hq" || k == "hs" {
                    guard !v.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else { throw bad("header values cannot contain line breaks") }
                    o[k] = o[k].map { $0 + "\0" + v } ?? v
                } else { o[k] = v }
            } else if let k = flags[a], inline == nil {
                guard keys.contains(k) else { throw bad("\(verb) does not take \(a)") }
                f.insert(k)
            } else {
                throw bad("unknown option \(a)")
            }
        }

        if ["ref", "selector", "xy", "region"].filter({ o[$0] != nil }).count > 1 {
            throw bad("give only one target")
        }
        var args: [String: Any] = [:]
        if let tab { args["tab"] = tab }
        func int(_ k: String) throws {
            guard let v = o[k] else { return }
            guard let n = Int(v) else { throw bad("\(k) must be a whole number") }
            args[k] = n
        }
        func nums(_ s: String, _ n: Int, _ what: String) throws -> [Double] {
            let parts = s.split(separator: ",", omittingEmptySubsequences: false)
            let message = "\(what) must be \(n) comma-separated finite numbers"
            guard parts.count == n else { throw bad(message) }
            return try parts.map {
                guard let value = Double($0.trimmingCharacters(in: .whitespaces)), value.isFinite else { throw bad(message) }
                return value
            }
        }
        /// Element: a leading positional ref, --ref, --sel or --xy.
        func target(required: Bool, positional: Bool = true) throws {
            if positional, let p = pos.first, isRef(p) { args["ref"] = p; pos.removeFirst() }
            if args["ref"] != nil, o["ref"] != nil || o["region"] != nil { throw bad("give only one target") }
            if let r = o["ref"] { args["ref"] = r }
            if let s = o["selector"] { args["selector"] = s }
            if [args["ref"], args["selector"], o["xy"]].compactMap({ $0 }).count > 1 { throw bad("give one element: a ref, --sel or --xy") }
            if let xy = o["xy"] {
                let v = try nums(xy, 2, "--xy")
                args["x"] = v[0]
                args["y"] = v[1]
            }
            if required, args["ref"] == nil, args["selector"] == nil, args["x"] == nil {
                throw bad("\(verb) needs an element: a ref (e12), --sel CSS or --xy X,Y")
            }
        }
        func noMore() throws { if !pos.isEmpty { throw bad("unexpected \(pos.joined(separator: " "))") } }
        func one(_ what: String) throws -> String {
            guard pos.count == 1 else { throw bad(pos.isEmpty ? "\(verb) needs \(what)" : "unexpected \(pos.dropFirst().joined(separator: " ")) (quote text with spaces)") }
            return pos.removeFirst()
        }
        if f.contains("background") {
            guard !f.contains("os") else { throw bad("--background and --os are mutually exclusive") }
            args["background"] = true
        }
        if f.contains("ax") {
            guard f.contains("background"), !f.contains("right"), !f.contains("submit"), o["answer"] == nil, o["xy"] == nil else {
                throw bad("--ax requires --background and a single click or fill with a ref or --sel")
            }
            args["ax"] = true
        }
        if f.contains("os") { args["os"] = true }
        if f.contains("popups") {
            guard !f.contains("background") else { throw bad("--popups opens tabs: not with --background") }
            args["popups"] = true
        }
        /// Seconds between page loads: "10" or "8-14".
        func delay() throws {
            guard let v = o["delay"] else { return }
            guard let r = Rate.Rule(v) else { throw bad("--delay is seconds, e.g. 10 or 8-14") }
            args["delay"] = [r.lo, r.hi]
        }
        /// -o FILE gets the whole result unless --max says otherwise.
        func outAll() { if o["out"] != nil, o["max_chars"] == nil { args["max_chars"] = 0 } }

        switch verb {
        case "tabs", "status", "stop":
            try noMore()
            return (verb, args, nil)
        case "downloads":
            try noMore()
            if f.contains("wait") { args["wait"] = true }
            if let t = o["timeout"] {
                guard let s = Double(t) else { throw bad("--timeout is in seconds") }
                args["timeout"] = s
            }
            return (verb, args, nil)
        case "open":
            guard pos.count <= 1 else { throw bad("open takes one URL") }
            args["action"] = "new"
            if let u = pos.first { args["url"] = u }
            if f.contains("private") { args["private"] = true }
            if f.contains("window") { args["window"] = true }
            if f.contains("idonly") { args["idonly"] = true }
            try delay()
            return ("tabs", args, nil)
        case "show", "close":
            try noMore()
            args["action"] = verb == "show" ? "select" : f.contains("agents") ? "closeagents" : "close"
            return ("tabs", args, nil)
        case "route":
            if f.contains("list") {
                try noMore()
                if !o.isEmpty || f.count > 1 { throw bad("--list takes nothing else") }
                args["action"] = "list"
                return ("route", args, nil)
            }
            let pat = try one("a URL pattern (glob like '*/api/*', a substring, or re:REGEX)")
            guard !pat.isEmpty, pat != "re:" else { throw bad("the pattern is empty; it would match every request") }
            if f.contains("global"), pat.allSatisfy({ $0 == "*" }) || ["re:.*", "re:^.*$", "re:.", "re:^"].contains(pat) {
                throw bad("--global with a pattern that matches everything would change every request in every Safari tab; name the URLs")
            }
            args["pattern"] = pat
            args["action"] = "add"
            let mockOpts = o["status"] != nil || o["body"] != nil || o["ctype"] != nil || o["delay"] != nil
            if f.contains("block") {
                if mockOpts || o["to"] != nil || o["hq"] != nil || o["hs"] != nil { throw bad("--block takes no other route options") }
                args["block"] = true
            }
            if let to = o["to"] {
                if mockOpts || o["hq"] != nil || o["hs"] != nil { throw bad("--redirect takes no --status, --body, --type, --delay or headers") }
                guard let u = URL(string: to), ["http", "https"].contains(u.scheme ?? "") else { throw bad("--redirect needs an http(s) URL") }
                args["to"] = to
            }
            if mockOpts, o["hq"] != nil { throw bad("--header changes requests that go out; a mocked answer takes --resp-header") }
            if f.contains("global") { args["global"] = true }
            if f.contains("doc") {
                guard f.contains("global") else { throw bad("--doc needs --global: only network rules reach the page itself, and in Safari they apply to every tab") }
                args["doc"] = true
            }
            for k in ["hq", "hs"] {
                guard let v = o[k] else { continue }
                var list: [[String]] = []
                for line in v.split(separator: "\0") {
                    guard let c = line.firstIndex(of: ":") else { throw bad("headers are 'Name: value' ('Name:' removes one)") }
                    let n = line[..<c].trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty, n.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { throw bad("bad header name \(n)") }
                    list.append([n, line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)])
                }
                args[k] = list
            }
            if let v = o["status"] {
                guard let n = Int(v), (200...599).contains(n) else { throw bad("--status must be an HTTP status, 200-599") }
                args["status"] = n
            }
            if let v = o["delay"] {
                guard let d = Double(v), d >= 0, d <= 60_000 else { throw bad("--delay is milliseconds, 0-60000") }
                args["latency"] = d / 1000
            }
            if let b = o["body"] {
                if b.hasPrefix("@") {
                    let path = (String(b.dropFirst()) as NSString).expandingTildeInPath
                    guard let d = FileManager.default.contents(atPath: path) else { throw bad("cannot read \(b.dropFirst())") }
                    guard d.count <= 20_000_000 else { throw bad("--body is limited to 20 MB") }
                    if let t = String(data: d, encoding: .utf8) { args["body"] = t } else { args["body64"] = d.base64EncodedString() }
                    if o["ctype"] == nil, let ext = path.split(separator: ".").last.map({ String($0).lowercased() }), let ct = Tools.contentTypes[ext] { args["ctype"] = ct }
                } else {
                    args["body"] = b
                }
            }
            if let t = o["ctype"] {
                guard Tools.contentTypes[t.lowercased()] != nil || t.contains("/") else { throw bad("--type is a short name (json, js, css, html, text, png…) or a content type like text/csv") }
                args["ctype"] = t
            }
            if let p = args["pattern"] as? String, p.hasPrefix("re:"), (try? NSRegularExpression(pattern: String(p.dropFirst(3)))) == nil { throw bad("bad regular expression after re:") }
            return ("route", args, nil)
        case "storage":
            if let p = pos.first, p == "local" || p == "session" { args["area"] = p; pos.removeFirst() }
            if f.contains("clear") || o["del"] != nil {
                try noMore()
                if f.contains("clear") && o["del"] != nil { throw bad("give --delete KEY or --clear, not both") }
                if f.contains("clear") { args["clear"] = true } else { args["del"] = o["del"] }
                return ("storage", args, nil)
            }
            guard pos.count <= 2 else { throw bad("storage takes a key and a value (quote values with spaces)") }
            if let k = pos.first { args["key"] = k }
            if pos.count == 2 { args["value"] = pos[1] }
            try int("max_chars")
            return ("storage", args, nil)
        case "cookies":
            if let d = o["domain"] { args["domain"] = d }
            if f.contains("clear") || o["del"] != nil {
                try noMore()
                if f.contains("clear") && o["del"] != nil { throw bad("give --delete NAME or --clear, not both") }
                args["act"] = f.contains("clear") ? "clear" : "del"
                if let d = o["del"] { args["name"] = d }
                return ("cookies", args, nil)
            }
            guard pos.count <= 2 else { throw bad("cookies takes a name and a value (quote values with spaces)") }
            if pos.count == 2, args["domain"] != nil { throw bad("--domain only filters the list; set a cookie from a tab on its site") }
            if let n = pos.first { args["name"] = n }
            if pos.count == 2 { args["value"] = pos[1] }
            args["act"] = pos.count == 2 ? "set" : "list"
            try int("max_chars")
            return ("cookies", args, nil)
        case "pdf":
            try noMore()
            return ("pdf", args, o["out"])
        case "state":
            guard pos.count == 2, ["save", "load"].contains(pos[0]) else { throw bad("state needs save or load and a file") }
            args["act"] = pos[0]
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            args["file"] = URL(fileURLWithPath: (pos[1] as NSString).expandingTildeInPath, relativeTo: cwd).standardizedFileURL.path
            return ("state", args, nil)
        case "drop":
            try target(required: true)
            if let t = o["text"] { args["dtext"] = t }
            guard !pos.isEmpty || args["dtext"] != nil else { throw bad("drop needs file paths or --text") }
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            if !pos.isEmpty { args["text"] = pos.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: cwd).standardizedFileURL.path }.joined(separator: ",") }
            args["action"] = "drop"
            return ("act", args, nil)
        case "network":
            switch (pos.first?.lowercased(), pos.count) {
            case ("offline", 1): args["net"] = "offline"
            case ("online", 1): args["net"] = "offline"; args["undo"] = true
            case ("fast", 1): args["net"] = "slow"; args["undo"] = true
            case ("slow", 2):
                guard let ms = Int(pos[1]), ms > 0, ms <= 60000 else { throw bad("network slow takes milliseconds, 1-60000") }
                args["net"] = "slow"; args["ms"] = ms
            default: throw bad("network offline, online, slow MS or fast")
            }
            return ("network", args, nil)
        case "video":
            switch pos.first {
            case "start" where pos.count == 1:
                args["action"] = "start"
                let file: String
                if let o = o["out"] {
                    file = URL(fileURLWithPath: (o as NSString).expandingTildeInPath).path
                } else {
                    let key = UUID().uuidString
                    file = FileManager.default.temporaryDirectory.appendingPathComponent("safari-cli/video-\(key).mp4").path
                }
                guard file.lowercased().hasSuffix(".mp4") else { throw bad("video -o needs a .mp4 file") }
                args["file"] = file
            case "stop" where pos.count == 1 && o["out"] == nil:
                args["action"] = "stop"
            default: throw bad("video start [-o FILE.mp4] or video stop")
            }
            return ("video", args, nil)
        case "emulate":
            guard !pos.isEmpty else { throw bad("emulate needs dark, light, reduced-motion, motion, print, screen or off") }
            var f: [String: String] = [:]
            for p in pos {
                switch p.lowercased() {
                case "dark", "light": f["scheme"] = p.lowercased()
                case "reduced-motion", "reduce": f["motion"] = "reduce"
                case "motion", "no-preference": f["motion"] = "no-preference"
                case "print", "screen": f["media"] = p.lowercased()
                case "off" where pos.count == 1: args["off"] = true
                default: throw bad("emulate takes dark, light, reduced-motion, motion, print, screen, or off alone")
                }
            }
            if !f.isEmpty { args["features"] = f }
            return ("emulate", args, nil)
        case "record":
            try noMore()
            if f.contains("stop") { args["stop"] = true }
            if let v = o["as"] {
                guard v == "playwright", args["stop"] != nil else { throw bad("--as playwright goes with --stop") }
                args["as"] = v
            }
            return ("record", args, nil)
        case "unroute":
            guard pos.count <= 1 else { throw bad("unroute takes one pattern, or none for all") }
            if let p = pos.first { args["pattern"] = p }
            args["action"] = "remove"
            return ("route", args, nil)
        case "locator":
            try target(required: true)
            try noMore()
            return ("locator", args, nil)
        case "highlight":
            if f.contains("hide") {
                try noMore()
                if o["ref"] != nil || o["selector"] != nil || o["xy"] != nil || o["secs"] != nil { throw bad("--hide takes nothing else") }
                args["hide"] = true
                return ("highlight", args, nil)
            }
            try target(required: true)
            try noMore()
            if let v = o["secs"] {
                guard let n = Double(v), n >= 0, n <= 600 else { throw bad("--for is seconds, 0-600") }
                args["secs"] = n
            }
            return ("highlight", args, nil)
        case "resize":
            guard pos.count == 2, let w = Int(pos[0]), let h = Int(pos[1]), (200...8000).contains(w), (200...8000).contains(h) else {
                throw bad("resize needs the viewport width and height in px (200-8000), e.g. resize 390 844")
            }
            args["action"] = "resize"
            args["width"] = w
            args["height"] = h
            return ("tabs", args, nil)
        case "go":
            args["url"] = try one("a URL, back, forward or reload")
            try delay()
            return ("navigate", args, nil)
        case "read", "text", "links":
            try noMore()
            args["mode"] = verb == "read" ? (f.contains("all") ? "all" : "interactive") : verb
            for k in ["query", "ref", "selector"] { if let v = o[k] { args[k] = v } }
            for k in ["full", "diff"] where f.contains(k) { args[k] = true }
            try int("max_chars")
            try int("offset")
            outAll()
            return ("read", args, o["out"])
        case "table":
            try noMore()
            for k in ["ref", "selector", "rows"] { if let v = o[k] { args[k] = v } }
            try int("max_chars")
            try int("offset")
            outAll()
            return ("table", args, o["out"])
        case "crawl":
            try noMore()
            for k in ["selector", "rows", "next"] { if let v = o[k] { args[k] = v } }
            try int("pages")
            if let p = args["pages"] as? Int, p < 1 || p > 100 { throw bad("--pages must be 1-100") }
            try delay()
            return ("crawl", args, o["out"])
        case "rate":
            guard pos.count <= 2 else { throw bad("rate takes a site and seconds") }
            if let s = pos.first { args["site"] = s }
            if pos.count == 2 {
                guard pos[1] == "off" || pos[1] == "reset" || Rate.Rule(pos[1]) != nil else { throw bad("give seconds, e.g. 10 or 8-14, off or reset") }
                args["range"] = pos[1]
            }
            return ("rate", args, nil)
        case "click", "dblclick", "hover":
            try target(required: true)
            try noMore()
            args["action"] = f.contains("right") ? "rclick" : verb
            if let a = o["answer"] { args["text"] = a }
            return ("act", args, nil)
        case "drag":
            try target(required: true)
            try noMore()
            guard let to = o["to"], !to.isEmpty else { throw bad("drag needs --to: a ref (e12) or a CSS selector to drop on") }
            if isRef(to) { args["to"] = to } else { args["to_sel"] = to }
            args["action"] = "drag"
            return ("act", args, nil)
        case "fill" where !pos.isEmpty && pos.allSatisfy({ s in s.firstIndex(of: "=").map { isRef(String(s[..<$0])) } ?? false }):
            guard !f.contains("ax"), o["ref"] == nil, o["selector"] == nil, o["xy"] == nil else { throw bad("field assignments already specify their targets") }
            var fields: [String: String] = [:]
            for p in pos {
                let eq = p.firstIndex(of: "=")!
                fields[String(p[..<eq])] = String(p[p.index(after: eq)...])
            }
            args["action"] = "fill"
            args["fields"] = fields
            // Enter goes to the last field given (the dictionary loses the order).
            if f.contains("submit"), let l = pos.last, let eq = l.firstIndex(of: "=") { args["submit"] = String(l[..<eq]) }
            return ("act", args, nil)
        case "check", "uncheck":
            try target(required: true)
            try noMore()
            args["action"] = "check"
            args["text"] = verb == "check" ? "true" : "false"
            return ("act", args, nil)
        case "fill", "type", "select":
            // type without an element appends to the focused field (after fill or click).
            try target(required: verb != "type")
            if f.contains("submit") { args["submit"] = true }
            args["text"] = try one(verb == "select" ? "an option or text" : "the text")
            args["action"] = verb
            return ("act", args, nil)
        case "key":
            guard !pos.isEmpty else { throw bad("key needs a key name") }
            args["key"] = pos.removeFirst()
            try target(required: false)
            try noMore()
            args["action"] = "key"
            return ("act", args, nil)
        case "scroll":
            if let p = pos.first, let dy = Double(p) { args["dy"] = dy; pos.removeFirst() }
            try target(required: false)
            if args["dy"] == nil, let p = pos.first, let dy = Double(p) { args["dy"] = dy; pos.removeFirst() }
            try noMore()
            args["action"] = "scroll"
            return ("act", args, nil)
        case "wait":
            if let r = o["ref"] { args["ref"] = r }
            if let s = o["selector"] { args["selector"] = s }
            if !pos.isEmpty { args["text"] = try one("text") }
            if f.contains("load") {
                if args["text"] != nil || args["ref"] != nil || args["selector"] != nil || f.contains("gone") { throw bad("--load waits for the page alone") }
                args["load"] = true
            } else if args["text"] == nil, args["ref"] == nil, args["selector"] == nil { throw bad("wait needs text, --ref, --sel or --load") }
            if f.contains("gone") { args["gone"] = true }
            if let t = o["timeout"] {
                guard let s = Double(t) else { throw bad("--timeout is in seconds") }
                args["timeout"] = s
            }
            args["action"] = "wait"
            return ("act", args, nil)
        case "upload":
            try target(required: true)
            guard !pos.isEmpty else { throw bad("upload needs file paths") }
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            args["text"] = pos.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: cwd).standardizedFileURL.path }.joined(separator: ",")
            args["action"] = "upload"
            return ("act", args, nil)
        case "dialog":
            args["text"] = try one("accept, dismiss or a prompt reply")
            args["action"] = "dialog"
            return ("act", args, nil)
        case "js":
            // An element after the code (a ref, --sel or --xy) is `el` in the code.
            if pos.count >= 2, let last = pos.last, isRef(last) { args["ref"] = last; pos.removeLast() }
            try target(required: false, positional: false)
            if let r = args["ref"] as? String, r.hasPrefix("f") { throw bad("js runs in the top frame; a ref inside a frame cannot be `el`") }
            var code = pos.joined(separator: " ")
            if pos.isEmpty || pos == ["-"] {
                code = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            }
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw bad("js needs code (or - to read it from stdin)") }
            args["code"] = code
            try int("max_chars")
            outAll()
            return ("js", args, o["out"])
        case "shot":
            try target(required: false)
            if let r = args["ref"] as? String, r.hasPrefix("f") { throw bad("shot cannot crop to a ref inside a frame; crop to the frame with --sel iframe, or use --region") }
            try noMore()
            if let r = o["region"] { args["region"] = try nums(r, 4, "--region") }
            if f.contains("full") {
                if args["ref"] != nil || args["selector"] != nil || args["region"] != nil { throw bad("--full takes the whole page; no element or --region") }
                args["full"] = true
            }
            try int("max_width")
            return ("screenshot", args, o["out"])
        case "logs":
            try noMore()
            if f.contains("net") || o["id"] != nil { args["kind"] = "network" }
            if f.contains("errors") { args["level"] = "error" } else if f.contains("warn") { args["level"] = "warn" }
            for k in ["new", "clear"] where f.contains(k) { args[k] = true }
            for k in ["pattern", "id"] { if let v = o[k] { args[k] = v } }
            try int("limit")
            return ("logs", args, nil)
        default:
            throw bad("unknown verb \(verb)")
        }
    }
}
