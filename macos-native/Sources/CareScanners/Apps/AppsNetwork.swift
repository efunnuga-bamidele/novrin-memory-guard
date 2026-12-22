import Foundation
import os

/// Makes one web request, without following redirects.
public struct AppsFetcher: Sendable {
    public struct Answer: Sendable {
        public let status: Int
        /// The `Location` header.
        public let location: String?
        /// The `Content-Length` header.
        public let length: Int?
        public let body: AsyncThrowingStream<Data, any Error>
        /// The address that answered, once the body has ended; nil when it came through a proxy or is not known.
        public let address: @Sendable () -> String?
        /// Ends the transfer, also when the body was not read to its end.
        public let stop: @Sendable () -> Void

        public init(status: Int, location: String? = nil, length: Int? = nil, body: AsyncThrowingStream<Data, any Error>,
                    address: @escaping @Sendable () -> String? = { nil }, stop: @escaping @Sendable () -> Void = {}) {
            self.status = status
            self.location = location
            self.length = length
            self.body = body
            self.address = address
            self.stop = stop
        }
    }

    private let body: @Sendable (URLRequest) async throws -> Answer

    /// `body` must return soon after its task is cancelled.
    public init(_ body: @escaping @Sendable (URLRequest) async throws -> Answer) { self.body = body }
    public func callAsFunction(_ request: URLRequest) async throws -> Answer { try await body(request) }

    /// The real network, without cookies, stored passwords or a cache.
    public static let live = AppsFetcher(configuration: .ephemeral)

    init(configuration: URLSessionConfiguration) {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["Accept-Language": "*"] // not the person's languages
        let session = URLSession(configuration: configuration)
        self.init { request in
            let task = session.dataTask(with: request), exchange = Exchange()
            task.delegate = exchange
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { answer in
                    exchange.answer.withLock { $0 = answer }
                    task.resume()
                }
            } onCancel: { task.cancel() }
        }
    }

    /// Passes one request's answer on as it arrives.
    private final class Exchange: NSObject, URLSessionDataDelegate, Sendable {
        let answer = OSAllocatedUnfairLock<CheckedContinuation<Answer, any Error>?>(initialState: nil)
        private let body = AsyncThrowingStream.makeStream(of: Data.self)
        private let address = OSAllocatedUnfairLock<String?>(initialState: nil)

        private func take() -> CheckedContinuation<Answer, any Error>? { answer.withLock { defer { $0 = nil }; return $0 } }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let response = response as? HTTPURLResponse else { return completionHandler(.cancel) }
            take()?.resume(returning: Answer(status: response.statusCode, location: response.value(forHTTPHeaderField: "Location"),
                                             length: response.value(forHTTPHeaderField: "Content-Length").flatMap { Int($0) },
                                             body: body.stream, address: { [address] in address.withLock { $0 } }, stop: { dataTask.cancel() }))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { body.continuation.yield(data) }

        /// Comes before `didCompleteWithError`, so the address is known when the body ends.
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let last = metrics.transactionMetrics.last, !last.isProxyConnection else { return }
            address.withLock { $0 = last.remoteAddress }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            take()?.resume(throwing: error ?? URLError(.badServerResponse))
            body.continuation.finish(throwing: error)
        }
    }
}

/// Finds the addresses of a host, written as numbers; none when it has none or could not be asked.
public struct AppsResolver: Sendable {
    private let body: @Sendable (String) async -> [String]

    /// `body` must return soon after its task is cancelled.
    public init(_ body: @escaping @Sendable (String) async -> [String]) { self.body = body }
    public func callAsFunction(_ host: String) async -> [String] { await body(host) }

    /// Asks macOS. The question itself cannot be stopped, so a cancelled task leaves without its answer.
    public static let live = AppsResolver { host in
        let waiting = OSAllocatedUnfairLock<CheckedContinuation<[String], Never>?>(initialState: nil)
        let finish: @Sendable ([String]) -> Void = { found in waiting.withLock { defer { $0 = nil }; return $0 }?.resume(returning: found) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                waiting.withLock { $0 = answer }
                if Task.isCancelled { return finish([]) }
                DispatchQueue.global(qos: .utility).async { finish(addresses(of: host)) }
            }
        } onCancel: { finish([]) }
    }

    private static func addresses(of host: String) -> [String] {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        return sequence(first: list, next: { $0?.pointee.ai_next }).prefix { $0 != nil }.compactMap { info in
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard let info, getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return text.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
    }
}

/// Which web addresses may be asked, and asking them.
struct AppsWeb: Sendable {
    let fetch: AppsFetcher
    let resolve: AppsResolver
    static let cap = 2 << 20, redirects = 5

    /// The URL when it is https to a named public host; else nil. Addresses written as numbers are refused.
    static func safeURL(_ text: String?, from base: URL? = nil) -> URL? {
        guard let text, let url = URL(string: AppsText.trimmed(text), relativeTo: base)?.absoluteURL, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, var host = url.host(percentEncoded: true)?.lowercased() else { return nil }
        if host.utf8.last == UInt8(ascii: ".") { host.removeLast() }
        // In every way of writing a number address the last part is a number: 127.0.0.1, 2130706433, 0x7f.1.
        return hostName.matches(host) && !number.matches(host) && !local.matches(host) ? url : nil
    }

    private static let hostName = AppsPattern(#"^[a-z0-9_-]+(\.[a-z0-9_-]+)+\z"#)
    private static let number = AppsPattern(#"(^|\.)([0-9]+|0x[0-9a-f]*)\z"#)
    private static let local = AppsPattern(#"\.(localhost|local|internal|lan|home\.arpa)\z"#)

    /// The text at an https address, or nil: 10 seconds and 2 MB at most, every redirect checked like the first address.
    func text(at address: String?, wait: Duration = .seconds(10)) async -> String? {
        guard let url = Self.safeURL(address) else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { try? await load(url) }
            group.addTask { try? await Task.sleep(for: wait); return nil }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private func load(_ first: URL) async throws -> String? {
        var url = first
        for _ in 0...Self.redirects {
            // A public name can lead to this Mac or its own network. When the name cannot be looked up here, a proxy may still know it.
            if let host = url.host(), await resolve(host).contains(where: Self.isPrivate) { return nil }
            var request = URLRequest(url: url)
            request.setValue("AppUpdateCheck/1.0", forHTTPHeaderField: "User-Agent")
            request.httpShouldHandleCookies = false
            let answer = try await fetch(request)
            defer { answer.stop() }
            let isRedirect = (300..<400).contains(answer.status)
            guard isRedirect || answer.status == 200, answer.length ?? 0 <= Self.cap else { return nil }
            var data = Data()
            for try await chunk in answer.body {
                data.append(chunk)
                if data.count > Self.cap { return nil }
            }
            try Task.checkCancellation() // a stream ends quietly when its task is cancelled
            // The name may have led elsewhere this time than when it was looked up above.
            if let address = answer.address(), Self.isPrivate(address) { return nil }
            if isRedirect {
                guard let next = Self.safeURL(answer.location, from: url) else { return nil }
                url = next
                continue
            }
            return String(decoding: data, as: UTF8.self)
        }
        return nil
    }

    /// Whether an address leads to this Mac or its own network. 198.18.0.0/15 is let through: proxies hand it out for public names.
    static func isPrivate(_ address: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, address, &four) == 1 { return isPrivate(withUnsafeBytes(of: four) { Array($0) }) }
        let plain = address.prefix { $0 != "%" } // fe80::1%en0
        guard inet_pton(AF_INET6, String(plain), &six) == 1 else { return false }
        let bytes = withUnsafeBytes(of: six) { Array($0) }
        if bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10...11] == [255, 255] || bytes[10...11] == [0, 0] { return isPrivate(Array(bytes[12...])) }
        return bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) || bytes[0] == 0xFF
    }

    private static func isPrivate(_ four: [UInt8]) -> Bool {
        switch (four[0], four[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168), (100, 64...127), (224..., _): true
        default: false
        }
    }
}
