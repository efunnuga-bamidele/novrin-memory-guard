import CareCore
import Foundation
import Testing
@testable import CareScanners

private func cast(_ items: String...) -> String {
    #"<?xml version="1.0"?><rss xmlns:sparkle="s"><channel><title>T &amp; U</title>\#(items.map { "<item>\($0)</item>" }.joined())</channel></rss>"#
}
private func release(_ build: String, _ short: String, _ more: String = "") -> String {
    #"<sparkle:version>\#(build)</sparkle:version><sparkle:shortVersionString>\#(short)</sparkle:shortVersionString>\#(more)<enclosure url="https://x.example/a.zip"/>"#
}

@Suite struct AppsUpdatesTests {
    @Test func versionsCompareNumberByNumber() {
        let cases: [(String?, String?, Int)] = [("1.10", "1.9", 1), ("2.0", "2.0.0", 0), ("1.2.3 (456)", "1.2.3", 0), ("1.2.3 (457)", "1.2.3 (456)", 1), ("1.2.4", "1.2.3 (456)", 1),
            ("2.0b1", "2.0", -1), ("2.0-beta.10", "2.0-beta.9", 1), ("2.0-rc.1", "2.0-beta.9", 1), ("v1.3", "1.2", 1), ("99999999999999999999", "99999999999999999998", 1),
            ("latest", "1.0", 0), ("", "1", 0), (nil, nil, 0), ("01.2", "1.2", 0)]
        for (a, b, want) in cases {
            #expect(AppsVersion.compare(a, b) == want, "\(a ?? "nil") vs \(b ?? "nil")")
            #expect(AppsVersion.compare(b, a) == -want, "\(b ?? "nil") vs \(a ?? "nil")")
        }
    }

    @Test func theNewestSuitableReleaseIsPickedAndABrokenAppcastGivesNothing() {
        let xml = cast(release("101", "1.1"), release("110", "1.10", "<description><![CDATA[<item><sparkle:version>999</sparkle:version>]]></description><!-- <x> -->"),
            #"<title>old style</title><enclosure url="u" sparkle:version="105" sparkle:shortVersionString="1.5"/>"#,
            release("200", "2.0", "<sparkle:minimumSystemVersion>16.0</sparkle:minimumSystemVersion>"), release("300", "3.0", "<sparkle:channel>beta</sparkle:channel>"),
            #"<enclosure sparkle:version="400" sparkle:os="windows"/>"#, release("<b>500</b>", "x"))
        #expect(AppsAppcast.newest(xml, macOS: "15.2") == .release(build: "110", short: "1.10"))
        #expect(AppsAppcast.newest(xml, macOS: "16.0") == .release(build: "200", short: "2.0"))
        #expect(AppsAppcast.newest(cast(#"<enclosure sparkle:version="&#49;0&#x35;"/>"#), macOS: "15.2") == .release(build: "105", short: nil))
        #expect(AppsAppcast.newest(cast(), macOS: "15.2") == .nothing)
        for bad in ["", "hello", "<html><body></html>", String(xml.dropLast(20)), xml.replacingOccurrences(of: "</item>", with: "", range: xml.range(of: "</item>")),
                    #"<!DOCTYPE rss [<!ENTITY a "9">]>"# + cast(release("&a;", "9")), String(repeating: "<!--", count: 500_000), String(repeating: "<a ", count: 500_000),
                    String(repeating: "<", count: 2_000_000), "<rss>" + String(repeating: " ", count: 2_000_000)] {
            #expect(AppsAppcast.newest(bad, macOS: "15.2") == nil, "\(bad.prefix(30))")
        }
    }

    @Test func onlyHttpsToNamedPublicHostsIsAsked() {
        for text in ["http://a.example/f", "https://localhost/f", "https://x.localhost/f", "https://127.0.0.1/", "https://2130706433/", "https://0x7f.1/", "https://1.0x7f/", "https://127.0.0.1./",
                     "https://１２７.0.0.1/", "https://10.0.0.8/", "https://192.168.1.1/", "https://[::1]/", "https://nas.local/", "https://router/", "https://u:p@a.example/", "file:///etc/passwd", "", nil] {
            #expect(AppsWeb.safeURL(text) == nil, "\(text ?? "nil")")
        }
        #expect(AppsWeb.safeURL("https://a.example/f") != nil)
    }

    private func web(_ resolve: @escaping @Sendable (String) -> [String] = { _ in [] }, _ fetch: @escaping @Sendable (URLRequest) async throws -> AppsFetcher.Answer) -> AppsWeb {
        AppsWeb(fetch: AppsFetcher(fetch), resolve: AppsResolver { resolve($0) })
    }

    @Test func redirectsAreCheckedLikeTheFirstAddress() async {
        let seen = Box<[URLRequest]>([])
        func hop(_ map: [String: String]) -> AppsWeb {
            seen.value = []
            return web { request in
                seen.update { $0.append(request) }
                let answer = map[request.url!.absoluteString] ?? ""
                return answer.contains("://") ? .redirect(answer) : .text(answer)
            }
        }
        let first = "https://a.example/1"
        #expect(await hop([first: "https://b.example/2", "https://b.example/2": "done"]).text(at: first) == "done")
        #expect(seen.value[0].allHTTPHeaderFields == ["User-Agent": "AppUpdateCheck/1.0"])
        #expect(await hop([:]).text(at: "http://a.example/1") == nil && seen.value.isEmpty)
        for to in ["http://b.example/2", "https://127.0.0.1/2"] { #expect(await hop([first: to, to: "leak"]).text(at: first) == nil && seen.value.count == 1) }
        #expect(await hop([first: first]).text(at: first) == nil && seen.value.count == 6)
    }

    @Test func aNameThatLeadsToAPrivateAddressIsNotAsked() async {
        let addresses = ["127.0.0.1", "10.1.2.3", "172.20.0.1", "192.168.0.9", "169.254.1.1", "::1", "::ffff:10.0.0.1", "fd00::1", "fe80::1%en0"]
        for address in addresses {
            let w = web({ $0 == "b.example" ? ["93.184.215.14", address] : [] }) { $0.url!.host() == "a.example" ? .redirect("https://b.example/2") : .text("leak") }
            #expect(await w.text(at: "https://a.example/1") == nil, "\(address)")
        }
        #expect(await web({ _ in ["93.184.215.14", "2606:2800:21f::1", "198.18.0.4"] }) { _ in .text("ok") }.text(at: "https://a.example/1") == "ok")
        #expect(await AppsResolver.live("localhost").contains("127.0.0.1"))
    }

    @Test func anAnswerFromAPrivateAddressIsNotUsed() async {
        @Sendable func from(_ address: String?, _ status: Int = 200) -> AppsFetcher.Answer {
            .init(status: status, location: "https://b.example/2", body: AsyncThrowingStream { $0.yield(Data("text".utf8)); $0.finish() }, address: { address })
        }
        for (address, text) in [("10.0.0.1", nil), ("93.184.215.14", "text"), (nil, "text")] as [(String?, String?)] {
            #expect(await web { _ in from(address) }.text(at: "https://a.example/1") == text)
        }
        #expect(await web { $0.url!.host() == "a.example" ? from("127.0.0.1", 302) : from(nil) }.text(at: "https://a.example/1") == nil)
    }

    @Test func sizeAndTimeAreLimited() async {
        func sized(_ count: Int) -> AppsWeb { web { _ in .chunks([Data(repeating: 65, count: 1 << 20), Data(repeating: 65, count: count - 1 << 20)]) } }
        let url = "https://a.example/1"
        #expect(await sized(2 << 20).text(at: url)?.utf8.count == 2 << 20)
        #expect(await sized((2 << 20) + 1).text(at: url) == nil)
        #expect(await web { _ in try await Task.sleep(for: .seconds(3600)); return .text("late") }.text(at: url, wait: .milliseconds(20)) == nil)
        #expect(await web { _ in throw URLError(.timedOut) }.text(at: url) == nil)
    }

    @Test func theRealFetcherHandsRedirectsBackAndStreamsTheBody() async throws {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AppsStubProtocol.self]
        let fetch = AppsFetcher(configuration: settings)
        let moved = try await fetch(URLRequest(url: URL(string: "https://a.example/moved")!))
        #expect(moved.status == 302 && moved.location == "https://b.example/2")
        let answer = try await fetch(URLRequest(url: URL(string: "https://a.example/ok")!))
        var text = ""
        for try await chunk in answer.body { text += String(decoding: chunk, as: UTF8.self) }
        #expect(answer.status == 200 && answer.length == 4 && text == "done")
        await #expect(throws: (any Error).self) { _ = try await fetch(URLRequest(url: URL(string: "https://a.example/down")!)) }
    }

    @Test func feedsTheAppStoreAndHomebrewEachReportAndWhatCouldNotBeCheckedIsCounted() async throws {
        let casks = #"{"casks":[{"name":"cask-app","installed_versions":"1.0","current_version":"1.4,77"},{"name":"feed","installed_versions":["0.1"],"current_version":"9"},{"name":"x; rm","installed_versions":"1","current_version":"2"}]}"#
        let r = try AppsRig(extra: { tool, _ in tool.hasSuffix("brew") ? .some(casks) : nil })
        r.app("Feed", "com.feed.app", ["SUFeedURL": "https://feed.example/a.xml"]); r.app("Plain", "com.plain.app", ["SUFeedURL": "http://plain.example/a.xml"])
        r.app("Bad", "com.bad.app", ["SUFeedURL": "https://bad.example/a.xml"]); r.app("Shop", "com.shop.app"); r.put("Applications/Shop.app/Contents/_MASReceipt/receipt")
        r.app("Cask App", "com.cask.app"); r.app("None", "com.none.app")
        let brew = r.put("bin/brew"), asked = Box<[String]>([]), got = Box<AppUpdateReport?>(nil)
        let updates = r.updates(brews: [brew]) { url in
            asked.update { $0.append(url) }
            if url.contains("feed.ex") { return cast(release("120", "1.2")) }
            return url.contains("itunes") ? #"{"results":[{"bundleId":"com.shop.app","kind":"mac-software","version":"1.0.1","minimumOsVersion":"12.0"}]}"# : "<rss>"
        }
        #expect(try await updates.actions["checkUpdates"]!(AppUpdateReceiver { got.value = $0 }, r.context) == .done(nil))
        #expect(got.value == AppUpdateReport(updates: [
            AppUpdate(name: "Cask App", appID: "com.cask.app", from: "1.0", to: "1.4", source: .homebrew(command: "brew upgrade --cask cask-app")),
            AppUpdate(name: "Feed", appID: "com.feed.app", from: "1.0", to: "1.2", source: .app),
            AppUpdate(name: "Shop", appID: "com.shop.app", from: "1.0", to: "1.0.1", source: .store),
        ], checked: 3, unchecked: 3))
        #expect(asked.value.count == 3 && asked.value.allSatisfy { $0.hasPrefix("https://") && !$0.contains("plain") })
        await #expect(throws: CareError.self) { _ = try await r.updates().check(home: r.home.path) }
    }

    @Test func onlyAnInstalledAppIsOpenedByItsId() async throws {
        let r = try AppsRig(); r.app("Foo", "com.foo.app"); r.app("Own", "org.novrin.memoryguard.mac")
        let actions = r.updates().actions
        for id in ["com.other.app", "-a", "org.novrin.memoryguard.mac", nil, ["com.foo.app"]] as [(any Sendable)?] {
            #expect(try await actions["openApp"]!(id, r.context) == .failed("That app is no longer installed."))
        }
        #expect(r.opened.value.isEmpty)
        #expect(try await actions["openApp"]!("com.foo.app", r.context) == .done(nil))
        #expect(try await actions["openStore"]!(nil, r.context) == .done(nil))
        #expect(r.opened.value.map(\.absoluteString) == ["file://\(r.home.path)/Applications/Foo.app/", "macappstore://showUpdatesPage"])
        #expect(actions.keys.sorted() == ["checkUpdates", "openApp", "openStore"])
    }
}

/// Answers in place of the network.
private final class AppsStubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        func answer(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse { HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)! }
        switch url.path {
        case "/moved":
            let response = answer(302, ["Location": "https://b.example/2"])
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "https://b.example/2")!), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        case "/ok":
            client?.urlProtocol(self, didReceive: answer(200, ["Content-Length": "4"]), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("do".utf8)); client?.urlProtocol(self, didLoad: Data("ne".utf8))
        default: client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
