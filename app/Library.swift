import AppKit

private let fm = FileManager.default
private let env = ProcessInfo.processInfo.environment

struct Config: Codable {
    var watch = NSHomeDirectory() + "/Downloads"
    var apple = true, auto = false, pdf = false
    var token = String((0..<10).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
    var seen: [String]?
    var hidden: [String: String] = [:]
    var synced: [String] = []

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        watch = try c.decodeIfPresent(String.self, forKey: .watch) ?? watch
        apple = try c.decodeIfPresent(Bool.self, forKey: .apple) ?? apple
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? auto
        pdf = try c.decodeIfPresent(Bool.self, forKey: .pdf) ?? pdf
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? token
        seen = try c.decodeIfPresent([String].self, forKey: .seen)
        hidden = try c.decodeIfPresent([String: String].self, forKey: .hidden) ?? hidden
        synced = try c.decodeIfPresent([String].self, forKey: .synced) ?? synced
    }
}

struct Book {
    let id, ext: String, info: BookInfo, path: URL, print: String, added: Double
    var apple: [URL] = [], own: [URL] = [], synced = false
}

final class Library {
    let home = env["TOMEDROP_HOME"].map { URL(fileURLWithPath: $0) }
        ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TomeDrop")
    private let booksDir, cacheDir, configFile: URL
    private let lock = NSRecursiveLock()      // guards everything below; never held while refreshing
    private let editLock = NSRecursiveLock()  // one import, sync, removal or cover change at a time
    private let refreshLock = NSLock(), packLock = NSLock()
    private var cfg = Config()
    private var books: [String: Book] = [:]
    private var skipped: [(name: String, why: String)] = []
    private var log: [(at: Double, text: String)] = []
    private var error = "", lastDevice: Double?
    private var memo: [String: Result<BookInfo, BadBook>] = [:]
    private var pending: Set<String> = []
    private var sent: [String: Date] = [:]    // when a book went to Apple Books, to avoid importing it twice
    private var watchAppleUntil = Date.distantPast
    private(set) lazy var progress = Progress(self)

    init() throws {
        booksDir = home.appendingPathComponent("books")
        cacheDir = home.appendingPathComponent("cache")
        configFile = home.appendingPathComponent("config.json")
        for d in [booksDir, cacheDir] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        chmod(home.path, 0o700)
        if let data = try? Data(contentsOf: configFile) {
            if let c = try? JSONDecoder().decode(Config.self, from: data) { cfg = c } else {
                try? fm.moveItem(at: configFile, to: home.appendingPathComponent("config-damaged-\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
        if cfg.seen == nil { baseline() }
        save()
        _ = progress
    }

    @discardableResult private func locked<T>(_ f: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try f()
    }
    private func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try e.encode(cfg).write(to: configFile, options: .atomic)
            chmod(configFile.path, 0o600)
        } catch { self.error = "Could not save settings: \(error.localizedDescription)" }
    }
    private func note(_ text: String) {
        locked { log = Array(([(Date().timeIntervalSince1970, text)] + log).prefix(50)) }
    }

    /// Apple Books keeps its library in iCloud Drive, or in its own container when iCloud is off.
    private var appleDir: URL {
        if let p = env["TOMEDROP_APPLE_DIR"] { return URL(fileURLWithPath: p) }
        let lib = URL(fileURLWithPath: NSHomeDirectory() + "/Library")
        let cloud = lib.appendingPathComponent("Mobile Documents/iCloud~com~apple~iBooks/Documents")
        return fm.fileExists(atPath: cloud.path) ? cloud
            : lib.appendingPathComponent("Containers/com.apple.BKAgentService/Data/Documents/iBooks/Books")
    }

    // MARK: Watched folder

    private func watched(_ types: [String]) throws -> [(url: URL, key: String)] {
        let dir = URL(fileURLWithPath: cfg.watch)
        return try fm.contentsOfDirectory(atPath: dir.path).compactMap { n in
            let u = dir.appendingPathComponent(n)
            guard types.contains(ext(n)), !n.hasPrefix("."), let s = lstatOf(u.path), s.isFile else { return nil }
            return (u, "\(u.path)|\(s.st_size)|\(s.modified)")
        }
    }

    /// Files already in the folder are left alone; only later arrivals are imported.
    private func baseline() { cfg.seen = try? watched(Array(bookTypes.keys)).map(\.key) }

    private func scanWatched() throws {
        let fresh: [(url: URL, key: String)] = try locked {
            if cfg.seen == nil { baseline(); save() }
            let seen = Set(cfg.seen ?? [])
            return try watched(cfg.pdf ? ["epub", "pdf"] : ["epub"]).filter { !seen.contains($0.key) }
        }
        for f in fresh where pending.contains(f.key) {  // wait one round so half-written downloads settle
            do { try ingest(f.url, name: f.url.lastPathComponent) } catch {
                note("Skipped \(f.url.lastPathComponent): \(error.localizedDescription)")
            }
            locked { cfg.seen?.append(f.key); save() }
        }
        pending = Set(fresh.map(\.key)).subtracting(locked { cfg.seen ?? [] })
    }

    func start() {
        refresh()
        progress.start()
        Thread.detachNewThread { [self] in
            var last = Date()
            while true {
                Thread.sleep(forTimeInterval: 4)
                autoreleasepool {
                    do {
                        try scanWatched()
                        if Date().timeIntervalSince(last) > 30 || Date() < locked({ watchAppleUntil }) { refresh(); last = Date() }
                    } catch { locked { self.error = "Cannot read the watched folder: \(error.localizedDescription)" } }
                }
            }
        }
    }

    func setOptions(_ o: [String: Any]) throws {
        try locked {
            if let w = o["watch"] as? String {
                let p = (w as NSString).expandingTildeInPath
                var dir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &dir), dir.boolValue else { throw BadBook("That folder does not exist") }
                if p != cfg.watch { cfg.watch = p; baseline() }
            }
            if let on = o["pdf"] as? Bool {
                if on && !cfg.pdf { baseline() }
                cfg.pdf = on
            }
            if let on = o["auto"] as? Bool { cfg.auto = on }
            if let on = o["apple"] as? Bool { cfg.apple = on }
            save()
        }
        refresh()
    }

    // MARK: Adding and listing

    func ingest(_ url: URL, name: String) throws {
        let type = ext(name)
        guard bookTypes[type] != nil else { throw BadBook("only EPUB and PDF files are supported") }
        editLock.lock(); defer { editLock.unlock() }
        var info = try bookInfo(url)
        if type == "pdf" { info.title = (name as NSString).deletingPathExtension }
        let id = bookID(info, type)
        if locked({ cfg.hidden.removeValue(forKey: id) }) != nil {  // adding it again brings it back
            locked { save() }
            refresh()
        }
        if book(id) != nil { return note("Already in your library: \(info.title)") }
        let clean = info.title.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: " ")
        let stem = String(clean.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: " .")).nonEmpty ?? "book"
        var dest = booksDir.appendingPathComponent("\(stem).\(type)")
        if fm.fileExists(atPath: dest.path) { dest = booksDir.appendingPathComponent("\(stem) \(id.prefix(6)).\(type)") }
        try fm.copyItem(at: url, to: dest)
        try fm.setAttributes([.creationDate: Date(), .modificationDate: Date()], ofItemAtPath: dest.path)
        note("Added \(info.title)")
        refresh()
        if locked({ cfg.auto }) { _ = try sync([id]) }
    }

    func refresh() {
        refreshLock.lock(); defer { refreshLock.unlock() }
        let (useApple, old) = locked { (cfg.apple, memo) }
        var found: [String: Book] = [:], skip: [(String, String)] = [], seen: [String: Result<BookInfo, BadBook>] = [:], problem = ""
        for (dir, isApple) in [(booksDir, false), (appleDir, true)] where !isApple || useApple {
            let names: [String]
            do { names = try fm.contentsOfDirectory(atPath: dir.path).sorted() } catch {
                if fm.fileExists(atPath: dir.path) {
                    problem = "TomeDrop cannot read \(isApple ? "your Apple Books library" : "its library"). \(error.localizedDescription)"
                }
                continue
            }
            for n in names where bookTypes[ext(n)] != nil && !n.hasPrefix(".") { autoreleasepool {
                let u = dir.appendingPathComponent(n)
                guard let s = lstatOf(u.path), let print = try? fingerprint(u, s) else { return }
                let key = u.path + "|" + print
                let r = old[key] ?? Result { try bookInfo(u) }.mapError { $0 as? BadBook ?? BadBook($0.localizedDescription) }
                seen[key] = r
                switch r {
                case .failure(let e): skip.append(((n as NSString).deletingPathExtension, e.text))
                case .success(let info):
                    let id = bookID(info, ext(n))
                    var b = found[id] ?? Book(id: id, ext: ext(n), info: info, path: u, print: print, added: s.created)
                    if isApple { b.apple.append(u) } else { b.own.append(u) }
                    found[id] = b
                }
            } }
        }
        locked {
            for id in cfg.hidden.keys { found[id] = nil }
            for id in found.keys { found[id]!.synced = !found[id]!.apple.isEmpty || cfg.synced.contains(id) }
            (books, skipped, memo, error) = (found, skip, seen, problem)
        }
    }

    private func ordered() -> [Book] { locked { Array(books.values) }.sorted { ($1.added, $0.info.title) < ($0.added, $1.info.title) } }
    func shared() -> [Book] { ordered().filter(\.synced) }
    func book(_ id: String) -> Book? { locked { books[id] } }
    var token: String { locked { cfg.token } }
    func deviceConnected() { locked { lastDevice = Date().timeIntervalSince1970 } }

    /// A single file for the book, packing Apple's unpacked folder when needed.
    func file(for b: Book) throws -> URL {
        guard lstatOf(b.path.path)?.isFolder == true else { return b.path }
        let dest = cacheDir.appendingPathComponent("\(b.id)-\(b.print).epub")
        packLock.lock(); defer { packLock.unlock() }
        if !fm.fileExists(atPath: dest.path) {
            clearCache(b.id)
            try packEpub(b.path, to: dest)
        }
        return dest
    }
    private func clearCache(_ id: String) {
        for n in (try? fm.contentsOfDirectory(atPath: cacheDir.path)) ?? [] where n.hasPrefix(id + "-") {
            try? fm.removeItem(at: cacheDir.appendingPathComponent(n))
        }
    }

    // MARK: Syncing, covers, removing

    private func pick(_ ids: [String]) throws -> [Book] {
        var once = Set<String>()
        let list = ids.filter { once.insert($0).inserted }.compactMap(book)
        if list.isEmpty { throw BadBook("Those books are no longer here") }
        return list
    }
    private func mark(_ id: String, _ on: Bool) {
        locked { cfg.synced.removeAll { $0 == id }; if on { cfg.synced.append(id) }; save() }
    }
    private func recentlySent(_ id: String) -> Bool { locked { sent[id].map { Date().timeIntervalSince($0) < 90 } ?? false } }
    private func called(_ b: [Book]) -> String { b.count == 1 ? "“\(b[0].info.title)”" : "\(b.count) books" }

    /// Shares books with e-readers and, if enabled, adds them to Apple Books.
    func sync(_ ids: [String]) throws -> String {
        editLock.lock(); defer { editLock.unlock() }
        let apple = locked { cfg.apple }
        let todo = try pick(ids).filter { apple ? $0.apple.isEmpty && !recentlySent($0.id) : !$0.synced }
        if todo.isEmpty { return "Already synced" }
        if apple {
            try openInBooks(todo.map(\.path))
            locked { watchAppleUntil = Date() + 90; for b in todo { sent[b.id] = Date() } }
        }
        for b in todo { mark(b.id, true); note("Synced \(b.info.title)") }
        refresh()
        return apple ? "Syncing \(called(todo)) to Apple Books and your e-reader" : "\(called(todo)) ready for your e-reader"
    }

    func setCover(_ id: String, image: URL) throws -> String {
        editLock.lock(); defer { editLock.unlock() }
        let b = try pick([id])[0]
        guard b.ext == "epub" else { throw BadBook("Only EPUB covers can be changed") }
        let tmp = home.appendingPathComponent("\(id).tmp")
        defer { try? fm.removeItem(at: tmp) }
        try writeEpub(file(for: b), b.info, cover: image, to: tmp)
        try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: b.added)], ofItemAtPath: tmp.path)  // keeps its place
        try replace(b.own.first ?? booksDir.appendingPathComponent("\(id).epub"), with: tmp)
        note("Changed the cover of \(b.info.title)")
        refresh()
        return b.apple.isEmpty ? "Cover changed" : "Cover changed in TomeDrop. Apple Books still has the old one. "
            + "To replace it, remove the book from Apple Books only, then sync it again."
    }

    enum Place: String { case tomedrop, apple, both }

    /// Every removed file goes to the Trash.
    func remove(_ ids: [String], from place: Place) throws -> String {
        editLock.lock(); defer { editLock.unlock() }
        let list = try pick(ids).filter { place != .apple || !$0.apple.isEmpty }
        if list.isEmpty { throw BadBook("Not in Apple Books") }
        var done: [Book] = [], failed: [String] = []
        for b in list {
            do { try removeOne(b, place); done.append(b) } catch { failed.append("\(b.info.title): \(error.localizedDescription)") }
        }
        refresh()
        var text = ""
        if !done.isEmpty {
            let what = called(done), copy = done.count == 1 ? "copy" : "copies"
            switch place {
            case .both: text = "\(what) moved to the Trash"
            case .apple: text = "Apple Books \(copy) of \(what) moved to the Trash. Still in TomeDrop."
            case .tomedrop where done.allSatisfy(\.own.isEmpty):
                text = "\(what) removed from TomeDrop. Nothing was deleted; still in Apple Books."
            case .tomedrop:
                text = "TomeDrop \(copy) of \(what) moved to the Trash."
                    + (done.allSatisfy(\.apple.isEmpty) ? "" : " Books in Apple Books are still there.")
            }
            note(text)
        }
        if !failed.isEmpty { throw BadBook((text.isEmpty ? "" : text + " ") + "Could not remove " + failed.joined(separator: "; ")) }
        return text
    }

    private func removeOne(_ b: Book, _ place: Place) throws {
        if place != .tomedrop && !b.apple.isEmpty {
            var kept: URL?
            if place == .apple && b.own.isEmpty {  // TomeDrop needs its own copy before Apple's goes
                kept = booksDir.appendingPathComponent("\(b.id).\(b.ext)")
                try fm.copyItem(at: file(for: b), to: kept!)
            }
            do { for u in b.apple { try trash(u) } } catch {
                if let kept, fm.fileExists(atPath: b.apple[0].path) { try? fm.removeItem(at: kept) }
                throw error
            }
        }
        locked { sent[b.id] = nil }
        if place == .apple { return mark(b.id, true) }  // still shared with e-readers
        for u in b.own { try trash(u) }
        clearCache(b.id)
        mark(b.id, false)
        if place == .tomedrop && !b.apple.isEmpty {  // still in Apple's folder, so remember to skip it
            locked { cfg.hidden[b.id] = b.info.title; save() }
        }
    }

    func unhide(_ id: String) {
        locked { cfg.hidden[id] = nil; save() }
        refresh()
    }

    private func trash(_ u: URL) throws {
        #if TESTING
        let bin = env["TOMEDROP_TEST_DIR"]!
        if fm.fileExists(atPath: bin + "/FAIL") { throw BadBook("test failure") }
        return try fm.moveItem(atPath: u.path, toPath: bin + "/" + UUID().uuidString + "-" + u.lastPathComponent)
        #else
        do { try fm.trashItem(at: u, resultingItemURL: nil) } catch {
            throw BadBook("Could not move it to the Trash. \(error.localizedDescription)")
        }
        #endif
    }

    private func openInBooks(_ urls: [URL]) throws {
        #if TESTING
        let f = env["TOMEDROP_TEST_DIR"]! + "/opened"
        let old = (try? String(contentsOfFile: f, encoding: .utf8)) ?? ""
        try (old + urls.map { $0.path + "\n" }.joined()).write(toFile: f, atomically: true, encoding: .utf8)
        #else
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iBooksX") else {
            throw BadBook("Apple Books is not installed")
        }
        let how = NSWorkspace.OpenConfiguration()
        how.activates = false
        let wait = DispatchSemaphore(value: 0)
        var failure: Error?
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: how) { _, e in failure = e; wait.signal() }
        if wait.wait(timeout: .now() + 45) == .timedOut { throw BadBook("Apple Books did not respond") }
        if let failure { throw BadBook("Apple Books did not accept the books. \(failure.localizedDescription)") }
        #endif
    }

    func state(address: String, base: String) -> [String: Any] {
        let list = ordered().map { b -> [String: Any] in
            ["id": b.id, "title": b.info.title, "author": b.info.author, "added": b.added, "ext": b.ext, "cover": b.info.cover != nil,
             "apple": !b.apple.isEmpty, "synced": b.synced, "v": b.print, "sending": b.apple.isEmpty && recentlySent(b.id),
             "place": progress.waiting(b.id) as Any? ?? NSNull()]
        }
        return locked {
            ["books": list, "hidden": cfg.hidden.sorted { $0.value < $1.value }.map { ["id": $0.key, "title": $0.value] },
             "skipped": skipped.map { ["name": $0.name, "why": $0.why] }, "log": log.prefix(12).map { ["at": $0.at, "text": $0.text] as [String: Any] },
             "error": error, "lastDevice": lastDevice as Any? ?? NSNull(), "watch": cfg.watch, "auto": cfg.auto, "pdf": cfg.pdf,
             "apple": cfg.apple, "base": base, "address": address, "progress": progress.state()]
        }
    }
}
