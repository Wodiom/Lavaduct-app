import CryptoKit
import Foundation

// Conversion steps and sources: what the engine is asked to convert, where
// its output goes, and what a source's manifest says about it.

// MARK: - Conversion steps

/// One folder per extension name, made safe to use as a single path
/// component on every platform.
func outputDir(appName: String, root: URL) -> URL {
    let unsafe: Set<Unicode.Scalar> = ["/", ":", "\\", "*", "?", "\"", "<", ">", "|"]
    var cleaned = String.UnicodeScalarView()
    for scalar in appName.unicodeScalars {
        cleaned.append(unsafe.contains(scalar) || scalar.properties.generalCategory == .control ? "-" : scalar)
    }
    // Windows drops trailing dots and spaces from a name, so they go here too.
    var name = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
    while name.hasSuffix(".") { name.removeLast() }
    name = trimEnd(name)
    let folder = name.isEmpty || name == "." || name == ".." ? "extension" : name
    return root.appendingPathComponent(folder, isDirectory: true)
}

private func trimEnd(_ s: String) -> String {
    var s = s
    while let last = s.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
        s.unicodeScalars.removeLast()
    }
    return s
}

func convertArgs(input: URL, outputDir: URL) -> [String] {
    [input.path, "-o", outputDir.path, "--native-hosts", "--force"]
}

/// The converted extension, or nil when the run didn't leave a manifest.
func stagedExtension(outputDir: URL) -> URL? {
    let staged = outputDir.appendingPathComponent("staged_extension", isDirectory: true)
    var isDir: ObjCBool = false
    let manifest = staged.appendingPathComponent("manifest.json").path
    guard FileManager.default.fileExists(atPath: manifest, isDirectory: &isDir), !isDir.boolValue else { return nil }
    return staged
}

/// Clears a previous run's output so a stale manifest can't pass for a new one.
func clearOutput(_ outputDir: URL) {
    try? FileManager.default.removeItem(at: outputDir)
}

// MARK: - Sources

/// The Chrome Web Store id in a store link or a bare id.
func storeId(_ source: String) -> String? {
    let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
    if isChromeId(source) { return source }
    let rest: Substring
    if source.hasPrefix("https://") {
        rest = source.dropFirst("https://".count)
    } else if source.hasPrefix("http://") {
        rest = source.dropFirst("http://".count)
    } else {
        return nil
    }
    guard let slash = rest.firstIndex(of: "/") else { return nil }
    let host = rest[..<slash]
    let path = rest[rest.index(after: slash)...]
    let store = host == "chromewebstore.google.com" || (host == "chrome.google.com" && path.hasPrefix("webstore/"))
    guard store else { return nil }
    let bare = path.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "?" || $0 == "#" }).first ?? ""
    return bare.split(separator: "/", omittingEmptySubsequences: false).map(String.init).first(where: isChromeId)
}

func isChromeId(_ s: String) -> Bool {
    let bytes = s.utf8
    return bytes.count == 32 && bytes.allSatisfy { (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) }
}

/// Chrome's id is the first 128 bits of SHA-256 over the public key, written
/// with the letters a–p standing in for hex digits 0–f.
func chromeIdFromKey(_ base64Key: String) -> String? {
    let cleaned = String(base64Key.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    guard let der = Data(base64Encoded: cleaned) else { return nil }
    let hash = SHA256.hash(data: der)
    let a = UInt8(ascii: "a")
    var id = ""
    for byte in hash.prefix(16) {
        id.unicodeScalars.append(Unicode.Scalar(a + (byte >> 4)))
        id.unicodeScalars.append(Unicode.Scalar(a + (byte & 0xF)))
    }
    return id
}

/// The Chrome id from a path that carries one (a browser profile's
/// Extensions/<id>/<version>, a store download named <id>.crx), else from
/// the manifest's key.
func chromeIdForSource(_ path: URL, manifest: ManifestInfo?) -> String? {
    let components = Array(path.pathComponents.reversed().prefix(3))
    let stem = path.deletingPathExtension().lastPathComponent
    if let id = (components + [stem]).first(where: isChromeId) { return id }
    return manifest?.key.flatMap(chromeIdFromKey)
}

/// What a source's manifest says about it.
struct ManifestInfo: Equatable {
    var name: String?
    var version: String?
    var key: String?
    /// The largest icon the manifest declares that reads as an image.
    var icon: Data?

    init(name: String? = nil, version: String? = nil, key: String? = nil, icon: Data? = nil) {
        self.name = name
        self.version = version
        self.key = key
        self.icon = icon
    }
}

/// The zip inside a .crx: CRX3 puts a header of `header_size` bytes after
/// its 12-byte preamble, CRX2 a public key and a signature after 16.
func crxZip(_ bytes: Data) -> Data {
    guard bytes.starts(with: Array("Cr24".utf8)) else { return bytes }
    let base = bytes.startIndex
    func u32(_ at: Int) -> Int? {
        guard at + 4 <= bytes.count else { return nil }
        let i = base + at
        return Int(UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24)
    }
    var start: Int?
    switch u32(4) {
    case 3: start = u32(8).map { 12 + $0 }
    case 2: if let key = u32(8), let sig = u32(12) { start = 16 + key + sig }
    default: break
    }
    guard let start, start <= bytes.count else { return bytes }
    return bytes.subdata(in: base + start..<bytes.endIndex)
}

/// An extension folder, or the zip inside a .zip or .crx, opened once for
/// reading several of its files.
private enum SourceFiles {
    case folder(URL)
    case zip(SourceZip)

    init?(_ source: URL) {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue {
            self = .folder(source)
            return
        }
        guard let bytes = try? Data(contentsOf: source), let zip = SourceZip(crxZip(bytes)) else { return nil }
        self = .zip(zip)
    }

    /// A file by its path from the extension's root. Paths that climb out
    /// of it read as missing.
    func read(_ name: String) -> Data? {
        var name = Substring(name)
        while name.hasPrefix("./") { name = name.dropFirst(2) }
        while name.hasPrefix("/") { name = name.dropFirst() }
        if name.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") {
            return nil
        }
        switch self {
        case .folder(let root):
            return try? Data(contentsOf: root.appendingPathComponent(String(name)))
        case .zip(let archive):
            return archive.read(String(name))
        }
    }
}

/// The image type of an icon's bytes; nil for anything a web view can't show.
func imageMime(_ bytes: Data) -> String? {
    let b = [UInt8](bytes.prefix(12))
    if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
    if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
    if b.starts(with: Array("GIF8".utf8)) { return "image/gif" }
    if b.count >= 12 && b.starts(with: Array("RIFF".utf8)) && Array(b[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
    if b.starts(with: Array("BM".utf8)) { return "image/bmp" }
    if b.starts(with: [0, 0, 1, 0]) { return "image/x-icon" }
    return nil
}

/// An icon as a data: URL, as the Tauri UI and headless mode show it.
func iconURL(_ bytes: Data) -> String? {
    guard let mime = imageMime(bytes) else { return nil }
    return "data:\(mime);base64,\(bytes.base64EncodedString())"
}

/// Icon bytes only when they read as an image, as `icon_url` filtered them.
func imageIcon(_ bytes: Data?) -> Data? {
    guard let bytes, imageMime(bytes) != nil else { return nil }
    return bytes
}

/// Where a manifest's icons are, best first: `icons` largest first, then the
/// toolbar button's `default_icon` (a path or a map of sizes).
private func iconPaths(_ manifest: [String: Any]) -> [String] {
    func bySize(_ value: Any?, _ out: inout [String]) {
        if let path = value as? String {
            out.append(path)
        } else if let sizes = value as? [String: Any] {
            // Ties keep key order, as the Rust map's sorted keys did.
            let sized = sizes.compactMap { size, path -> (UInt32, String, String)? in
                guard let path = path as? String else { return nil }
                return (UInt32(size) ?? 0, size, path)
            }
            .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
            out.append(contentsOf: sized.map { $0.2 })
        }
    }
    var paths: [String] = []
    bySize(manifest["icons"], &paths)
    for button in ["action", "browser_action", "page_action"] {
        bySize((manifest[button] as? [String: Any])?["default_icon"], &paths)
    }
    return paths
}

private func parseJSON(_ bytes: Data) -> Any? {
    var bytes = bytes
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
    return try? JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
}

/// The manifest's name, version, key and icon, with a `__MSG_name__` name
/// read from the default locale's messages.
func inspect(_ source: URL) -> ManifestInfo? {
    guard let files = SourceFiles(source),
          let raw = files.read("manifest.json"),
          let parsed = parseJSON(raw) else { return nil }
    let manifest = parsed as? [String: Any] ?? [:]
    func text(_ key: String) -> String? { manifest[key] as? String }
    var name = text("name")
    if let n = name, n.hasPrefix("__MSG_") {
        let afterPrefix = n.dropFirst("__MSG_".count)
        if afterPrefix.hasSuffix("__") {
            let key = String(afterPrefix.dropLast(2))
            let locale = text("default_locale") ?? "en"
            name = files.read("_locales/\(locale)/messages.json")
                .flatMap(parseJSON)
                .flatMap { $0 as? [String: Any] }
                .flatMap { messages in
                    messages.first(where: { $0.key.caseInsensitiveASCIIEquals(key) })?.value as? [String: Any]
                }
                .flatMap { $0["message"] as? String }
        }
    }
    let icon = iconPaths(manifest).lazy.compactMap { files.read($0) }.first { imageMime($0) != nil }
    let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
    return ManifestInfo(name: trimmed?.isEmpty == false ? trimmed : nil,
                        version: text("version"),
                        key: text("key"),
                        icon: icon)
}

private extension String {
    func caseInsensitiveASCIIEquals(_ other: String) -> Bool {
        let a = Array(utf8), b = Array(other.utf8)
        guard a.count == b.count else { return false }
        func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
        return zip(a, b).allSatisfy { lower($0) == lower($1) }
    }
}

// MARK: - Download

/// The endpoint gates on prodversion: an extension whose
/// minimum_chrome_version is newer than the version claimed comes back 204
/// with an empty body. Ask as current-ish stable first, then as a version
/// nothing can gate past.
private let prodVersions = ["138.0", "9999.0"]

func downloadError(status: Int) -> String {
    "Couldn't download that extension from the Chrome Web Store (status \(status)). It may be delisted, region-blocked, or restricted to managed installs."
}

/// Fetch the .crx for a store id into `dir`. Checks the "Cr24" magic: a
/// failed lookup follows the redirect to a 404 page, so the status alone
/// isn't enough.
func downloadCrx(id: String, dir: URL) async throws -> URL {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 120
    config.timeoutIntervalForResource = 120
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    var lastStatus = 0
    for prod in prodVersions {
        let link = "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=\(prod)&acceptformat=crx2,crx3&x=id%3D\(id)%26installsource%3Dondemand%26uc"
        guard let url = URL(string: link) else { throw UserError(downloadError(status: 0)) }
        let body: Data
        let response: URLResponse
        do {
            (body, response) = try await session.data(from: url)
        } catch {
            throw UserError(CoreText.storeUnreachable)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 || !body.starts(with: Array("Cr24".utf8)) {
            lastStatus = status
            continue
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("\(id).crx")
            try body.write(to: dest)
            return dest
        } catch {
            throw UserError(error.localizedDescription)
        }
    }
    throw UserError(downloadError(status: lastStatus))
}

// MARK: - Archive

/// Copy `source` into the archive, one slot per app name; a re-convert
/// overwrites it. Firefox's copies go in a folder of their own, as on the
/// Mac. Returns the archived path, or nil when the copy failed.
func archiveSource(_ source: URL, appName: String, root: URL) -> URL? {
    guard FileManager.default.fileExists(atPath: source.path), !appName.isEmpty else { return nil }
    let dir = root.appendingPathComponent("firefox", isDirectory: true)
    guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
    let ext = source.pathExtension
    let slot = outputDir(appName: appName, root: dir)
    let dest = dir.appendingPathComponent("\(slot.lastPathComponent).\(ext.isEmpty ? "src" : ext)")
    // Convert Again converts the archived copy itself; deleting the
    // destination first would leave nothing to copy.
    if CoreFiles.same(source, dest) { return dest }
    CoreFiles.remove(dest)
    guard (try? CoreFiles.copy(source, to: dest)) != nil else { return nil }
    return dest
}

/// File helpers the history and the archive share.
enum CoreFiles {
    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func same(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: a.path), fm.fileExists(atPath: b.path) else { return false }
        return a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// A file, or a folder and everything in it; links are followed.
    static func copy(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        guard isDirectory(from) else {
            try fm.copyItem(at: from.resolvingSymlinksInPath(), to: to)
            return
        }
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: from.path) {
            try copy(from.appendingPathComponent(name), to: to.appendingPathComponent(name))
        }
    }
}
