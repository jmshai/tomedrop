import Foundation

/// Translates reading positions between Apple Books (EPUB CFI) and KOReader (XPointer).
/// Both name a chapter file, a path of elements and a character; they only count differently.
final class Positions {
    struct Spot { let chapter: Int, path: [Int], text: Int?, offset: Int }  // path: element numbers from <html>, from 0

    private struct Chapter { let id: String, href: String, fragment: Int? }  // fragment: KOReader's number, from 1
    private let src: Source, spineStep: Int
    private var chapters: [Chapter] = [], fragments = 0
    private var roots: [Int: XMLElement] = [:]
    private lazy var lengths: [Int] = chapters.indices.map { i in
        autoreleasepool { (try? parse(i)).map { Self.length($0) } ?? 0 }
    }

    init(_ url: URL) throws {
        src = try Source(url)
        let opf = try epubInfo(url).opf
        let pkg = try Self.document(src.read(opf))
        let kids = Self.elements(pkg)
        guard let spine = kids.firstIndex(where: { $0.localName == "spine" }),
              let manifest = kids.first(where: { $0.localName == "manifest" }) else { throw BadBook("EPUB has no reading order") }
        spineStep = 2 * (spine + 1)
        var items: [String: XMLElement] = [:]
        for i in Self.elements(manifest) { if let id = Self.attr(i, "id") { items[id] = i } }
        let dir = (opf as NSString).deletingLastPathComponent
        for ref in Self.elements(kids[spine]) {
            let id = Self.attr(ref, "idref") ?? "", item = items[id], href = item.flatMap { Self.attr($0, "href") } ?? ""
            let isPage = item.flatMap { Self.attr($0, "media-type") } == "application/xhtml+xml"
            if isPage { fragments += 1 }
            chapters.append(Chapter(id: id, href: normalize((dir.isEmpty ? "" : dir + "/") + (href.removingPercentEncoding ?? href)),
                                    fragment: isPage ? fragments : nil))
        }
    }

    // MARK: Reading the book

    private static let marker = "\u{E000}"
    private static func document(_ data: Data?) throws -> XMLElement {
        guard let data, var s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw BadBook("a chapter could not be read")
        }
        if s.contains("<!ENTITY") { throw BadBook("EPUB contains unsupported XML") }
        // Named entities need a DTD that is not here. Each stands for one character, which is all that counting needs.
        // Foundation also loses a zero-width U+FEFF that opens a piece of text, so swap in another invisible character.
        s = s.replacingOccurrences(of: "\u{FEFF}", with: "\u{2060}", options: .literal).replacingOccurrences(of: "&nbsp;", with: "&#160;")
            .replacingOccurrences(of: "&(?!(?:amp|lt|gt|quot|apos);)[A-Za-z][A-Za-z0-9]*;", with: "\u{FFFD}", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*<\?xml[^>]*\?>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<!DOCTYPE[^>\[]*>"#, with: "", options: .regularExpression)
        // XMLDocument discards text that is only spaces, whatever its options say, so hold each one open with a marker.
        if let a = s.range(of: "<body"), let b = s.range(of: "</body", options: .backwards), a.lowerBound < b.lowerBound {
            let r = a.lowerBound..<b.upperBound
            s.replaceSubrange(r, with: s[r].replacingOccurrences(of: marker, with: "\u{FFFD}")
                .replacingOccurrences(of: #">([ \t\r\n]+)<"#, with: ">\(marker)$1<", options: .regularExpression))
        }
        let d = try XMLDocument(xmlString: s, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever])
        guard let root = d.rootElement() else { throw BadBook("a chapter could not be read") }
        root.detach()
        return root
    }
    private func parse(_ i: Int) throws -> XMLElement { try roots[i] ?? Self.document(src.read(chapters[i].href)) }
    private func root(_ i: Int) throws -> XMLElement {
        let r = try parse(i)
        roots = [i: r]  // positions stay in one chapter for a while
        return r
    }

    private static func attr(_ e: XMLElement, _ name: String) -> String? { e.attribute(forName: name)?.stringValue }
    private static func elements(_ e: XMLElement) -> [XMLElement] { (e.children ?? []).compactMap { $0 as? XMLElement } }
    /// Text before, between and after the child elements, always one more piece than there are elements.
    private static func texts(_ e: XMLElement) -> [String] {
        var out = [""]
        for n in e.children ?? [] {
            if n is XMLElement { out.append("") } else if n.kind == .text { out[out.count - 1] += (n.stringValue ?? "").replacingOccurrences(of: marker, with: "") }
        }
        return out
    }
    private static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\t" || c == "\r" }
    private static func isBlank(_ s: String) -> Bool { s.unicodeScalars.allSatisfy(isSpace) }
    private static func length(_ e: XMLElement) -> Int {
        if ["head", "script", "style"].contains(e.localName ?? "") { return 0 }
        return texts(e).reduce(0) { $0 + (isBlank($1) ? 0 : $1.unicodeScalars.count) } + elements(e).reduce(0) { $0 + length($1) }
    }

    private func element(_ s: Spot) throws -> XMLElement {
        try s.path.reduce(try root(s.chapter)) { e, i in
            let kids = Self.elements(e)
            guard kids.indices.contains(i) else { throw BadBook("position is not in this copy of the book") }
            return kids[i]
        }
    }
    func start(of chapter: Int) throws -> Spot {
        let body = Self.elements(try root(chapter)).firstIndex { $0.localName == "body" } ?? 0
        return Spot(chapter: chapter, path: [body], text: nil, offset: 0)
    }

    /// How many characters of the book come before a position, and how many there are.
    func measure(_ s: Spot) throws -> (at: Int, of: Int) {
        var at = lengths[..<s.chapter].reduce(0, +), e = try root(s.chapter)
        for i in s.path {
            let kids = Self.elements(e)
            guard kids.indices.contains(i) else { break }
            at += kids[..<i].reduce(0) { $0 + Self.length($1) }
            at += Self.texts(e)[...i].reduce(0) { $0 + (Self.isBlank($1) ? 0 : $1.unicodeScalars.count) }
            e = kids[i]
        }
        if let t = s.text {
            at += Self.elements(e).prefix(t).reduce(0) { $0 + Self.length($1) }
            at += Self.texts(e).prefix(t).reduce(0) { $0 + (Self.isBlank($1) ? 0 : $1.unicodeScalars.count) } + s.offset
        }
        return (at, max(1, lengths.reduce(0, +)))
    }

    /// A little before a position, like an audiobook picking up: the start of a sentence or paragraph
    /// at least `characters` back, or of a word if no sentence starts near there. Never in an earlier chapter.
    func recap(_ s: Spot, _ characters: Int) throws -> Spot {
        let goal = try measure(s).at - lengths[..<s.chapter].reduce(0, +) - characters
        let blocks: Set = ["p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "section", "td", "dd", "dt", "pre", "body"]
        var at = 0, best: Spot?, bestAt = 0, word: Spot?, gap = true, fresh = true  // fresh: the next letter opens a sentence
        func walk(_ e: XMLElement, _ path: [Int]) {
            let name = e.localName ?? "", kids = Self.elements(e)
            if ["head", "script", "style"].contains(name) { return }
            if blocks.contains(name) { fresh = true }
            for (t, piece) in Self.texts(e).enumerated() {
                if !Self.isBlank(piece) {
                    var ended = false
                    for (i, c) in piece.unicodeScalars.enumerated() {
                        if Self.isSpace(c) { gap = true; if ended { fresh = true } } else {
                            let here = Spot(chapter: s.chapter, path: path, text: t, offset: i)
                            if gap && at + i <= goal { word = here }
                            gap = false
                            if fresh && (best == nil || at + i <= goal) { (best, bestAt) = (here, at + i) }
                            fresh = false
                            ended = ".!?…".unicodeScalars.contains(c) || ended && "\"'”’)".unicodeScalars.contains(c)
                        }
                    }
                    if ended { fresh = true }
                    at += piece.unicodeScalars.count
                }
                if t < kids.count, at <= max(goal, 0) || best == nil { walk(kids[t], path + [t]) }
            }
            if blocks.contains(name) { fresh = true }
        }
        walk(try root(s.chapter), [])
        guard let best, try measure(best).at <= measure(s).at else { return s }
        return goal - bestAt > 700 ? word ?? best : best
    }

    /// A few words at a position, for tests.
    func words(_ s: Spot) throws -> String {
        guard let t = s.text else { return "" }
        let all = Self.texts(try element(s))
        return all.indices.contains(t) ? String(String.UnicodeScalarView(all[t].unicodeScalars.dropFirst(s.offset).prefix(24))) : ""
    }

    // MARK: Apple Books

    func fromApple(_ cfi: String) throws -> Spot {
        let bad = BadBook("unfamiliar Apple Books position")
        guard cfi.hasPrefix("epubcfi("), cfi.hasSuffix(")") else { throw bad }
        var plain = "", depth = 0, escaped = false
        for c in cfi.dropFirst(8).dropLast() {  // [ids] are only hints
            if escaped { escaped = false; continue }
            if c == "^" { escaped = true } else if c == "[" { depth += 1 } else if c == "]" { depth -= 1 } else if depth == 0 { plain.append(c) }
        }
        let range = plain.split(separator: ",", omittingEmptySubsequences: false)
        let halves = (range[0] + (range.count > 1 ? range[1] : "")).split(separator: "!", maxSplits: 1)
        func steps(_ s: Substring) throws -> [Int] {
            try s.split(separator: "/").map { guard let n = Int($0), n >= 0 else { throw bad }; return n }
        }
        guard let pkg = try halves.first.map(steps), pkg.count >= 2, pkg[1] % 2 == 0, chapters.indices.contains(pkg[1] / 2 - 1) else { throw bad }
        let chapter = pkg[1] / 2 - 1
        guard halves.count == 2 else { return try start(of: chapter) }
        let parts = halves[1].split(separator: ":", maxSplits: 1)
        guard let first = parts.first else { return try start(of: chapter) }
        var inside = try steps(first), text: Int?
        if let last = inside.last, last % 2 == 1 { text = last / 2; inside.removeLast() }
        guard inside.allSatisfy({ $0 % 2 == 0 && $0 > 0 }) else { throw bad }
        var spot = Spot(chapter: chapter, path: inside.map { $0 / 2 - 1 }, text: text, offset: 0)
        let all = Self.texts(try element(spot))
        if let t = text {
            guard all.indices.contains(t) else { throw bad }
            let units = min(parts.count > 1 ? Int(parts[1].prefix { $0.isNumber }) ?? 0 : 0, all[t].utf16.count)
            let upto = String(decoding: Array(all[t].utf16.prefix(units)), as: UTF16.self)
            spot = Spot(chapter: chapter, path: spot.path, text: t, offset: upto.unicodeScalars.count)
        }
        return spot
    }

    func toApple(_ s: Spot) throws -> String {
        func hint(_ id: String?) -> String {
            guard let id, !id.isEmpty else { return "" }
            return "[" + id.map { "^[](),;=".contains($0) ? "^\($0)" : "\($0)" }.joined() + "]"
        }
        var out = "epubcfi(/6/\(2 * (s.chapter + 1))\(hint(chapters[s.chapter].id))!".replacingOccurrences(of: "(/6/", with: "(/\(spineStep)/")
        var e = try root(s.chapter)
        for i in s.path {
            let kids = Self.elements(e)
            guard kids.indices.contains(i) else { throw BadBook("position is not in this copy of the book") }
            e = kids[i]
            out += "/\(2 * (i + 1))\(hint(Self.attr(e, "id")))"
        }
        if let t = s.text {
            let units = String(String.UnicodeScalarView(Self.texts(e)[t].unicodeScalars.prefix(s.offset))).utf16.count
            out += "/\(2 * t + 1):\(units)"
        }
        return out + ")"
    }

    // MARK: KOReader

    /// KOReader drops blank text between blocks, so it does not count towards text()[n].
    private static func counted(_ e: XMLElement) -> [Int] {
        let all = texts(e), mixed = all.contains { !isBlank($0) }
        return all.indices.filter { !isBlank(all[$0]) || (mixed && !all[$0].isEmpty && $0 > 0 && $0 < all.count - 1) }
    }
    /// KOReader squeezes each run of spaces and line breaks into one, and drops those that open a paragraph.
    private static func squeezed(_ s: String, first: Bool) -> [Int] {  // the original index of every character kept
        var out: [Int] = [], gap = first
        for (i, c) in s.unicodeScalars.enumerated() {
            if isSpace(c) { if !gap { out.append(i) }; gap = true } else { out.append(i); gap = false }
        }
        return out
    }

    func toKOReader(_ s: Spot) throws -> String {
        guard let n = chapters[s.chapter].fragment else { throw BadBook("position is not on a page KOReader shows") }
        var out = "/body/DocFragment" + (fragments > 1 ? "[\(n)]" : ""), e = try root(s.chapter)
        for i in s.path {
            let kids = Self.elements(e)
            guard kids.indices.contains(i) else { throw BadBook("position is not in this copy of the book") }
            let name = kids[i].localName, same = kids.indices.filter { kids[$0].localName == name }
            out += "/\(name ?? "")" + (same.count > 1 ? "[\(same.firstIndex(of: i)! + 1)]" : "")
            e = kids[i]
        }
        let slots = Self.counted(e)
        guard let t = s.text, let k = slots.firstIndex(of: t) else { return out + ".0" }
        let kept = Self.squeezed(Self.texts(e)[t], first: t == 0)
        return out + "/text()" + (slots.count > 1 ? "[\(k + 1)]" : "") + ".\(kept.firstIndex { $0 >= s.offset } ?? kept.count)"
    }

    func fromKOReader(_ pointer: String) throws -> Spot {
        let bad = BadBook("unfamiliar KOReader position")
        var steps = pointer.split(separator: "/").map(String.init), offset = 0
        guard let last = steps.last, steps.count >= 2, steps[0] == "body" else { throw bad }
        if let dot = last.lastIndex(of: "."), let n = Int(last[last.index(after: dot)...]) {
            offset = max(0, n)
            steps[steps.count - 1] = String(last[..<dot])
        }
        func split(_ s: String) throws -> (name: String, n: Int) {
            guard s.hasSuffix("]"), let b = s.lastIndex(of: "[") else { return (s, 1) }
            guard let n = Int(s[s.index(after: b)...].dropLast()), n > 0 else { throw bad }
            return (String(s[..<b]), n)
        }
        let frag = try split(steps[1])
        guard frag.name == "DocFragment", let chapter = chapters.firstIndex(where: { $0.fragment == frag.n }) else { throw bad }
        var e = try root(chapter), path: [Int] = []
        for raw in steps.dropFirst(2) {
            let s = try split(raw)
            if s.name == "text()" {
                let slots = Self.counted(e)
                guard slots.indices.contains(s.n - 1) else { break }
                let t = slots[s.n - 1], all = Self.texts(e)[t], kept = Self.squeezed(all, first: t == 0)
                return Spot(chapter: chapter, path: path, text: t,
                            offset: kept.indices.contains(offset) ? kept[offset] : all.unicodeScalars.count)
            }
            let kids = Self.elements(e), same = kids.indices.filter { kids[$0].localName == s.name }
            // KOReader adds wrappers of its own to some layouts; the nearest element still gives the right page.
            guard same.indices.contains(s.n - 1) else { break }
            path.append(same[s.n - 1])
            e = kids[same[s.n - 1]]
        }
        return path.isEmpty ? try start(of: chapter) : Spot(chapter: chapter, path: path, text: nil, offset: 0)
    }

    #if TESTING
    /// Converts sample positions there and back. Returns how many were tried and what went wrong.
    func selfCheck(every step: Int) -> (tried: Int, wrong: [String], unread: Int, samples: [String]) {
        var samples: [String] = [], tried = 0, wrong: [String] = [], unread = 0, n = 0
        for c in chapters.indices where chapters[c].fragment != nil { autoreleasepool {
            guard let r = try? root(c) else { unread += 1; return }
            func walk(_ e: XMLElement, _ path: [Int]) {
                for t in Self.counted(e) where !path.isEmpty {
                    let text = Self.texts(e)[t].unicodeScalars.map { $0 }
                    n += 1
                    guard n % step == 0, !Self.isBlank(Self.texts(e)[t]) else { continue }
                    let at = text.indices.filter { !Self.isSpace(text[$0]) }
                    let s = Spot(chapter: c, path: path, text: t, offset: at[at.count / 2])
                    tried += 1
                    do {
                        let a = try toApple(s), k = try toKOReader(s), back = try fromKOReader(k), again = try fromApple(a)
                        for x in [back, again] where x.path != s.path || x.text != t || x.offset != s.offset { wrong.append("\(a) \(k)") }
                        samples.append("\(a)\t\(k)\t\(try words(s).unicodeScalars.map { String($0.value) }.joined(separator: " "))")
                        let m = try measure(s)
                        if m.at < 0 || m.at > m.of { wrong.append("measure \(a)") }
                        if n % (step * 9) == 0 {
                            let e = try recap(s, 600), back = m.at - (try measure(e).at), first = try measure(start(of: c)).at
                            if back < 0 || back < 600 && m.at - first > 700 && back < m.at - first - 100 || back > 1450 { wrong.append("recap \(back) \(a)") }
                        }
                    } catch { wrong.append("\(c) \(path): \(error.localizedDescription)") }
                }
                for (i, k) in Self.elements(e).enumerated() where !["head", "script", "style"].contains(k.localName ?? "") { walk(k, path + [i]) }
            }
            walk(r, [])
        } }
        return (tried, wrong, unread, samples)
    }
    #endif
}
