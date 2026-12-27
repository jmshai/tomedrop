import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

let bookTypes = ["epub": "application/epub+zip", "pdf": "application/pdf"]
let imageTypes = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp"]
private let metadataLimit = 20 << 20
private let notDownloaded = BadBook("not downloaded from iCloud yet; open it in Books once")

struct BookInfo { var title = "", author = "", cover: String?, opf = "" }

func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }
func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

func lstatOf(_ path: String) -> stat? {
    var s = stat()
    return lstat(path, &s) == 0 ? s : nil
}
extension stat {
    var isFile: Bool { st_mode & S_IFMT == S_IFREG }
    var isFolder: Bool { st_mode & S_IFMT == S_IFDIR }
    /// The file exists in iCloud but its contents are not on this Mac.
    var isCloudOnly: Bool { st_flags & 0x4000_0000 != 0 }
    var modified: Int { st_mtimespec.tv_sec * 1_000_000_000 + st_mtimespec.tv_nsec }
    var created: Double { Double(st_birthtimespec.tv_sec) + Double(st_birthtimespec.tv_nsec) / 1e9 }
}

func normalize(_ path: String) -> String {
    var out: [Substring] = []
    for c in path.split(separator: "/") where c != "." {
        if c == "..", let last = out.last, last != ".." { out.removeLast() } else { out.append(c) }
    }
    return (path.hasPrefix("/") ? "/" : "") + out.joined(separator: "/")
}

/// Uniform access to a zipped EPUB and to the unpacked EPUB folders Apple Books keeps.
enum Source {
    case zip(ZipReader), folder(URL)

    init(_ url: URL) throws {
        self = lstatOf(url.path)?.isFolder == true ? .folder(url) : .zip(try ZipReader(url))
    }

    func read(_ path: String) throws -> Data? {
        let name = normalize(path)
        if name.hasPrefix("/") || name.hasPrefix("..") { throw BadBook("unsafe path in EPUB") }
        switch self {
        case .zip(let z):
            return try z.entry(name).map { try z.extract($0, limit: metadataLimit) }
        case .folder(let dir):
            let file = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let real = file.resolvingSymlinksInPath()
            guard real.path.hasPrefix(dir.resolvingSymlinksInPath().path + "/"), let s = lstatOf(real.path), s.isFile else {
                throw BadBook("unsafe path in EPUB")
            }
            if s.isCloudOnly { throw notDownloaded }
            if s.st_size > metadataLimit { throw BadBook("oversized file in EPUB") }
            return try Data(contentsOf: real)
        }
    }
}

private final class XML: NSObject, XMLParserDelegate {
    struct Element { let name: String, attrs: [String: String]; var text = "" }
    private(set) var all: [Element] = []
    private var open: Int?  // the element whose leading text is being collected

    static func parse(_ data: Data?) throws -> [Element] {
        guard let data else { throw BadBook("EPUB is missing required files") }
        if data.range(of: Data("<!ENTITY".utf8)) != nil { throw BadBook("EPUB contains unsupported XML") }
        let x = XML(), p = XMLParser(data: data)
        p.shouldResolveExternalEntities = false
        p.delegate = x
        guard p.parse() else { throw BadBook("EPUB metadata is damaged") }
        return x.all
    }
    func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        open = all.count
        all.append(Element(name: n.split(separator: ":").last.map(String.init) ?? n, attrs: a))
    }
    func parser(_ p: XMLParser, didEndElement n: String, namespaceURI: String?, qualifiedName: String?) { open = nil }
    func parser(_ p: XMLParser, foundCharacters s: String) { if let open { all[open].text += s } }
    func parser(_ p: XMLParser, foundCDATA d: Data) { if let open { all[open].text += String(decoding: d, as: UTF8.self) } }
}

func epubInfo(_ url: URL) throws -> BookInfo {
    let src = try Source(url)
    if try src.read("META-INF/sinf.xml") != nil { throw BadBook("copy-protected by Apple, only opens in Apple Books") }
    if let enc = try src.read("META-INF/encryption.xml") {
        let fontsOnly = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
        let used = try XML.parse(enc).filter { $0.name == "EncryptionMethod" }.map { $0.attrs["Algorithm"] ?? "" }
        if used.contains(where: { !fontsOnly.contains($0) }) { throw BadBook("copy-protected (DRM)") }
    }
    guard let opf = try XML.parse(src.read("META-INF/container.xml")).first(where: { $0.name == "rootfile" })?.attrs["full-path"],
          !opf.isEmpty else { throw BadBook("EPUB has no package file") }
    let all = try XML.parse(src.read(opf))
    let text = { (e: XML.Element) in e.text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var info = BookInfo(opf: opf)
    info.title = all.lazy.filter { $0.name == "title" }.map(text).first { !$0.isEmpty }
        ?? url.deletingPathExtension().lastPathComponent
    info.author = all.filter { $0.name == "creator" }.map(text).filter { !$0.isEmpty }.joined(separator: ", ")
    let items = all.filter { $0.name == "item" }
    let coverID = all.last { $0.name == "meta" && $0.attrs["name"] == "cover" }?.attrs["content"]
    let cover = items.first { ($0.attrs["properties"] ?? "").split(separator: " ").contains("cover-image") }
        ?? (coverID ?? "").nonEmpty.flatMap { id in items.first { $0.attrs["id"] == id } }
    if let href = cover?.attrs["href"]?.nonEmpty {
        let path = normalize((opf as NSString).deletingLastPathComponent + "/" + (href.removingPercentEncoding ?? href))
        let clean = opf.contains("/") ? path : normalize(href.removingPercentEncoding ?? href)
        if imageTypes[ext(clean)] != nil { info.cover = clean }
    }
    return info
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

func bookInfo(_ url: URL) throws -> BookInfo {
    guard ext(url.path) == "pdf" else { return try epubInfo(url) }
    let f = try FileHandle(forReadingFrom: url)
    defer { try? f.close() }
    guard try (f.read(upToCount: 1024) ?? Data()).range(of: Data("%PDF-".utf8)) != nil else { throw BadBook("not a readable PDF") }
    return BookInfo(title: url.deletingPathExtension().lastPathComponent)
}

/// The same title, author and type is the same book, wherever the copy lives.
func bookID(_ info: BookInfo, _ ext: String) -> String {
    func plain(_ s: String) -> String {
        s.lowercased().unicodeScalars.split { c in
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: return false
            default: return true
            }
        }.map { String($0) }.joined(separator: " ")
    }
    return String(sha("\(plain(info.title).nonEmpty ?? info.title)|\(plain(info.author))|.\(ext)").prefix(16))
}

func files(in folder: URL) throws -> [(name: String, info: stat)] {
    try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted().compactMap { name in
        let last = (name as NSString).lastPathComponent
        guard last != ".DS_Store", !last.hasPrefix("iTunesMetadata"),
              let s = lstatOf(folder.appendingPathComponent(name).path), s.isFile else { return nil }
        return (name, s)
    }
}

/// Changes whenever the book's files do.
func fingerprint(_ url: URL, _ s: stat) throws -> String {
    let list = s.isFolder ? try files(in: url) : [("", s)]
    return String(sha(list.map { "\($0.0)|\($0.1.st_size)|\($0.1.modified)" }.joined(separator: "\n")).prefix(12))
}

/// EPUB requires `mimetype` to come first, uncompressed.
private func startEpub(_ url: URL) throws -> ZipWriter {
    let z = try ZipWriter(url)
    try z.add("mimetype", Data("application/epub+zip".utf8), store: true)
    return z
}

func packEpub(_ folder: URL, to dest: URL) throws {
    let tmp = dest.appendingPathExtension("tmp")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let z = try startEpub(tmp)
    for f in try files(in: folder) where f.name != "mimetype" {
        if f.info.isCloudOnly { throw notDownloaded }
        try autoreleasepool {
            try z.add(f.name, Data(contentsOf: folder.appendingPathComponent(f.name)), store: imageTypes[ext(f.name)] != nil)
        }
    }
    try z.finish()
    try replace(dest, with: tmp)
}

func replace(_ dest: URL, with tmp: URL) throws {
    guard rename(tmp.path, dest.path) == 0 else { throw BadBook("Could not save the book: \(String(cString: strerror(errno)))") }
}

// MARK: Covers

private func encodeCover(_ image: URL, png: Bool) throws -> Data {
    let bad = BadBook("That image could not be read")
    guard let src = CGImageSourceCreateWithURL(image as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
          var pic = CGImageSourceCreateThumbnailAtIndex(src, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: min(2400, max(w, h))] as CFDictionary) else { throw bad }
    if !png {  // JPEG has no transparency, so put the image on white
        let box = CGRect(x: 0, y: 0, width: pic.width, height: pic.height)
        guard let c = CGContext(data: nil, width: pic.width, height: pic.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw bad }
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(box)
        c.draw(pic, in: box)
        guard let flat = c.makeImage() else { throw bad }
        pic = flat
    }
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out, (png ? UTType.png : .jpeg).identifier as CFString, 1, nil) else { throw bad }
    CGImageDestinationAddImage(d, pic, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(d) else { throw bad }
    return out as Data
}

/// Writes a copy of `epub` to `dest` with `image` as its cover.
func writeEpub(_ epub: URL, _ info: BookInfo, cover image: URL, to dest: URL) throws {
    let old = info.cover ?? ""
    let keep = ["jpg", "jpeg", "png"].contains(ext(old))
    let dir = (info.opf as NSString).deletingLastPathComponent
    let name = keep ? old : (dir.isEmpty ? "" : dir + "/") + "tomedrop-cover.jpg"
    let art = try encodeCover(image, png: ext(name) == "png")
    let src = try ZipReader(epub), out = try startEpub(dest)
    var done: Set = ["mimetype", name]
    for e in src.entries where !e.name.hasSuffix("/") && done.insert(e.name).inserted {
        if e.name == info.opf && !keep {
            try out.add(e.name, addCoverEntry(src.extract(e, limit: metadataLimit)))
        } else {
            try out.copy(e, from: src)
        }
    }
    try out.add(name, art, store: true)
    try out.finish()
    if try epubInfo(dest).cover != name { throw BadBook("This book's layout does not allow a new cover") }
}

private func addCoverEntry(_ opf: Data) throws -> Data {
    guard var s = String(data: opf, encoding: .utf8) else { throw BadBook("This book's text encoding is not supported") }
    func sub(_ pattern: String, _ with: String) {
        s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }
    func insert(before tag: String, _ make: (String) -> String) throws {
        guard let r = s.range(of: "</(\\w+:)?\(tag)>", options: .regularExpression) else {
            throw BadBook("This book's layout does not allow a new cover")
        }
        let prefix = s[r].dropFirst(2).dropLast(tag.count + 1)
        s.insert(contentsOf: make(String(prefix)), at: r.lowerBound)
    }
    sub(#"<(?:\w+:)?meta\b[^>]*\bname=["']cover["'][^>]*?(?:/>|>\s*</(?:\w+:)?meta>)"#, "")
    sub(#"(\bproperties=["'][^"']*)\bcover-image\b"#, "$1")
    let v3 = s.range(of: #"<(?:\w+:)?package\b[^>]*\bversion=["']3"#, options: .regularExpression) != nil
    try insert(before: "metadata") { "<\($0)meta name=\"cover\" content=\"tomedrop-cover\"/>" }
    try insert(before: "manifest") {
        "<\($0)item id=\"tomedrop-cover\" href=\"tomedrop-cover.jpg\" media-type=\"image/jpeg\"\(v3 ? " properties=\"cover-image\"" : "")/>"
    }
    return Data(s.utf8)
}
