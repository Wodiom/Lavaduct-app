import XCTest
@testable import Lavaduct

/// The store listing's icon a store link shows before it's downloaded.
final class StoreIconTests: XCTestCase {
    private let base = "https://lh3.googleusercontent.com/T66wTLk-gpBBGsMm0SDJJ3VaI8YM0Utr8NaGCSANmXOfb84K"

    func test_readsTheListingsOgImageAt128WithoutTheJpegSuffix() {
        let html = """
        <head><meta property="og:title" content="Dark Reader">\
        <meta property="og:image" content="\(base)=s128-rj-sc0x00ffffff">\
        <meta property="og:image:width" content="128"></head>
        """
        XCTAssertEqual(StoreIcon.url(inListing: html)?.absoluteString, "\(base)=s128")
    }

    func test_takesTheContentWhereverItSitsInTheTag() {
        let html = "<meta content='\(base)=w64' data-x=\"1\" property='og:image' />"
        XCTAssertEqual(StoreIcon.url(inListing: html)?.absoluteString, "\(base)=s128")
    }

    func test_addsASizeWhenTheImageHasNone() {
        XCTAssertEqual(StoreIcon.url(inListing: "<meta property=\"og:image\" content=\"\(base)\">")?.absoluteString,
                       "\(base)=s128")
    }

    func test_leavesOtherHostsAsTheyAre() {
        let html = "<meta property=\"og:image\" content=\"https://example.com/icon.png?a=1&amp;b=2\">"
        XCTAssertEqual(StoreIcon.url(inListing: html)?.absoluteString, "https://example.com/icon.png?a=1&b=2")
    }

    func test_nilWithoutAnOgImage() {
        XCTAssertNil(StoreIcon.url(inListing: "<meta property=\"og:image:width\" content=\"128\">"))
        XCTAssertNil(StoreIcon.url(inListing: "<html><body>Not found</body></html>"))
        XCTAssertNil(StoreIcon.url(inListing: "<meta property=\"og:image\" content=\"http://insecure.example/x.png\">"))
    }
}
