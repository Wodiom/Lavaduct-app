import Foundation

/// A Chrome Web Store extension's icon, from its listing page, so a pasted
/// link or a store click shows the real icon before anything downloads.
enum StoreIcon {
    /// The icon the listing names in `<meta property="og:image">`, asked for at
    /// 128 px without the listing's JPEG-on-white suffix, so it keeps its
    /// transparency. Nil when the page has none.
    static func url(inListing html: String) -> URL? {
        guard let tag = html.range(of: #"<meta[^>]*property\s*=\s*["']og:image["'][^>]*>"#, options: .regularExpression),
              let content = html[tag].range(of: #"content\s*=\s*["'][^"']+["']"#, options: .regularExpression) else { return nil }
        var value = String(html[content].drop { $0 != "\"" && $0 != "'" }.dropFirst().dropLast())
        value = value.replacingOccurrences(of: "&amp;", with: "&")
        guard var components = URLComponents(string: value), components.scheme == "https" else { return nil }
        if components.host?.hasSuffix("googleusercontent.com") == true {
            // lh3 sizes ride after the last "=" in the path: "=s128-rj-sc0x00ffffff".
            let path = components.path
            if let equals = path.lastIndex(of: "=") {
                components.path = String(path[..<equals]) + "=s128"
            } else {
                components.path = path + "=s128"
            }
        }
        return components.url
    }

    /// Downloads the listing and then its icon; nil on any failure, and the
    /// card keeps its puzzle tile.
    static func fetch(id: String, session: URLSession = .shared) async -> Data? {
        guard let listing = URL(string: "https://chromewebstore.google.com/detail/\(id)") else { return nil }
        var request = URLRequest(url: listing, timeoutInterval: 15)
        // The store serves its full page, og tags included, to a browser.
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        guard let (page, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: page, encoding: .utf8),
              let icon = url(inListing: html),
              let (image, imageResponse) = try? await session.data(for: URLRequest(url: icon, timeoutInterval: 15)),
              (imageResponse as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return imageIcon(image)
    }
}
