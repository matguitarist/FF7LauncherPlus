import Foundation
import Testing
@testable import FF7Mods

@Suite struct ModLinkTests {
    @Test func readsTheKindsOfLink() {
        #expect(ModLink.parse("iros://Url/https$host.test/Catalog 4.0/[4x]a b.7z") == .direct(URL(string: "https://host.test/Catalog%204.0/%5B4x%5Da%20b.7z")!))
        #expect(ModLink.parse("iros://Url/http$sega.test/x.7z") == .direct(URL(string: "http://sega.test/x.7z")!))
        #expect(ModLink.parse("iros://url/https://host.test/already%20escaped.iro") == .direct(URL(string: "https://host.test/already%20escaped.iro")!))
        #expect(ModLink.parse("iros://GDrive/1Z2daRnK59aNofxvIVv55Vw1MEexlCrmd") == .drive("1Z2daRnK59aNofxvIVv55Vw1MEexlCrmd"))
        #expect(ModLink.parse("iros://Mega/https$mega.nz/file/abc") == .browser(URL(string: "https://mega.nz/file/abc")!))
        #expect(ModLink.parse("iros://ExternalUrl/https$example.test/page") == .browser(URL(string: "https://example.test/page")!))
        #expect(ModLink.parse("https://example.test/mod-page") == .browser(URL(string: "https://example.test/mod-page")!))
    }

    @Test func onlyHttpAndHttpsAreEverUsed() {
        for bad in ["file:///etc/passwd", "iros://Url/file$/etc/passwd", "iros://Url/ftp$host.test/a.7z", "javascript:alert(1)", "iros://ExternalUrl/ssh$host.test/x",
                    "iros://GDrive/../../x", "iros://GDrive/", "iros://Url/", "iros://Unknown/https$a.test/x", "", "x-apple.systempreferences:", "iros://Url/https$"] {
            #expect(ModLink.parse(bad) == .unusable, "\(bad)")
        }
    }

    @Test func plansDownloadsInOrderPreferringHttps() {
        let plan = ModLink.plan(["iros://Url/http$a.test/1.7z", "iros://GDrive/abc", "iros://Url/https$b.test/2.7z", "iros://Mega/https$mega.nz/x", "iros://Url/file$/x"])
        #expect(plan.downloads == [.drive("abc"), .direct(URL(string: "https://b.test/2.7z")!), .direct(URL(string: "http://a.test/1.7z")!)])
        #expect(plan.browser == URL(string: "https://mega.nz/x"))
        #expect(ModLink.plan(["iros://ExternalUrl/https$a.test/p"]).downloads.isEmpty)
    }

    @Test func recognizesPagesInPlaceOfFiles() {
        #expect(ModLink.looksLikeHTML(Data("<!DOCTYPE html><html><body>Sign in</body></html>".utf8)))
        #expect(ModLink.looksLikeHTML(Data("\n  <html lang=en>".utf8)))
        #expect(!ModLink.looksLikeHTML(Data("IROS".utf8) + Data(count: 64)))
        #expect(!ModLink.looksLikeHTML(Data("7z".utf8)))
        #expect(!ModLink.looksLikeHTML(Data("<?xml version=\"1.0\"?><ModInfo/>".utf8)))
        #expect(ModLink.driveQuota(html: "<p>Sorry, you can't view or download this file at this time. Too many users have viewed or downloaded this file recently.</p>"))
        #expect(!ModLink.driveQuota(html: "<p>hello</p>"))
    }

    @Test func readsDrivesLargeFilePage() throws {
        let page = URL(string: "https://drive.usercontent.google.com/download?id=abc&export=download")!
        let html = """
        <html><body><p>Google Drive can't scan this file for viruses.</p>
        <form id="download-form" action="https://drive.usercontent.google.com/download" method="get">
        <input type="hidden" name="id" value="abc"><input type="hidden" name="export" value="download">
        <input type="hidden" name="confirm" value="t"><input type="hidden" name="uuid" value="1234-ab&amp;c">
        <input type="submit" value="Download anyway"></form></body></html>
        """
        let next = try #require(ModLink.driveConfirm(html: html, page: page))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: next, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(next.host == "drive.usercontent.google.com" && items["uuid"] == "1234-ab&c" && items["confirm"] == "t" && items["id"] == "abc")
        // a form that sends somewhere else is not followed
        #expect(ModLink.driveConfirm(html: html.replacingOccurrences(of: "https://drive.usercontent.google.com/download", with: "https://evil.test/x"), page: page) == nil)
        #expect(ModLink.driveConfirm(html: html.replacingOccurrences(of: "https://drive.usercontent.google.com/download\"", with: "file:///x\""), page: page) == nil)
        #expect(ModLink.driveConfirm(html: "<html>no form</html>", page: page) == nil)
    }
}
