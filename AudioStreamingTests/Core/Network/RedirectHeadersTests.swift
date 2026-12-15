import Foundation
import Network
import XCTest
@testable import AudioStreaming

/// A server's own headers, such as an access token, reach only that server: a redirect to another
/// one gets the request without them.
final class RedirectHeadersTests: XCTestCase {
    private var first: RecordingServer!
    private var second: RecordingServer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        first = try RecordingServer()
        second = try RecordingServer()
    }

    override func tearDown() {
        first.stop()
        second.stop()
        super.tearDown()
    }

    private let secrets = ["CF-Access-Client-Secret": "s3cret", "Authorization": "Bearer t0ken"]

    /// Requests `path` on the first server with the secrets and a range, and returns what reached `server`.
    private func headers(at server: RecordingServer, after path: String) throws -> [String: String] {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(first.port)\(path)")!)
        for (name, value) in secrets { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=100-", forHTTPHeaderField: "Range")
        request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        let done = expectation(description: "request done")
        let client = NetworkingClient()
        client.stream(request: request).responseStream { event in
            if case .complete = event { done.fulfill() }
        }.resume()
        wait(for: [done], timeout: 10)
        return try XCTUnwrap(server.lastHeaders, "nothing reached the server")
    }

    func testAnotherServerGetsNoSecrets() throws {
        first.redirect = "http://localhost:\(second.port)/song"
        let seen = try headers(at: second, after: "/stream")
        XCTAssertNil(seen["cf-access-client-secret"])
        XCTAssertNil(seen["authorization"])
        XCTAssertEqual(seen["range"], "bytes=100-")
        XCTAssertEqual(seen["icy-metadata"], "1")
    }

    func testAnotherPortOfTheSameHostGetsNoSecrets() throws {
        first.redirect = "http://127.0.0.1:\(second.port)/song"
        let seen = try headers(at: second, after: "/stream")
        XCTAssertNil(seen["cf-access-client-secret"])
        XCTAssertNil(seen["authorization"])
    }

    func testTheSameServerKeepsThem() throws {
        first.redirect = "/song"
        let seen = try headers(at: first, after: "/stream")
        XCTAssertEqual(seen["cf-access-client-secret"], "s3cret")
        XCTAssertEqual(seen["authorization"], "Bearer t0ken")
        XCTAssertEqual(seen["range"], "bytes=100-")
    }

    /// The source opens its stored address, and so does every seek and reconnection: each goes through the
    /// redirect again, with the same request.
    func testARedirectedSongSendsNoSecrets() throws {
        first.redirect = "http://localhost:\(second.port)/song"
        let source = RemoteAudioSource(networking: NetworkingClient(), url: URL(string: "http://127.0.0.1:\(first.port)/stream")!,
                                       httpMethod: nil, httpBody: nil, underlyingQueue: DispatchQueue(label: "redirect.tests"),
                                       httpHeaders: secrets)
        source.seek(at: 0)
        let reached = expectation(description: "the second server was asked")
        second.onRequest = { reached.fulfill() }
        wait(for: [reached], timeout: 10)
        source.close()
        let seen = try XCTUnwrap(second.lastHeaders)
        XCTAssertNil(seen["cf-access-client-secret"])
        XCTAssertNil(seen["authorization"])
        XCTAssertNotNil(seen["range"])
    }

    /// Without a network: what the rule makes of a redirected request.
    func testTheRedirectedRequest() {
        var previous = URLRequest(url: URL(string: "https://music.example/stream")!)
        previous.setValue("s3cret", forHTTPHeaderField: "CF-Access-Client-Secret")
        previous.setValue("Bearer t0ken", forHTTPHeaderField: "Authorization")
        previous.setValue("bytes=7-", forHTTPHeaderField: "Range")
        var copied = previous
        copied.url = URL(string: "https://cdn.example/song")
        copied.setValue(nil, forHTTPHeaderField: "Authorization")
        let away = RedirectHeaders.request(for: copied, after: previous)
        XCTAssertEqual(away.allHTTPHeaderFields, ["Range": "bytes=7-"])
        copied.url = URL(string: "https://music.example/song")
        let home = RedirectHeaders.request(for: copied, after: previous)
        XCTAssertEqual(home.value(forHTTPHeaderField: "Authorization"), "Bearer t0ken")
        XCTAssertEqual(home.value(forHTTPHeaderField: "CF-Access-Client-Secret"), "s3cret")
    }

    // MARK: The rule

    func testTheRule() {
        func same(_ from: String, _ to: String) -> Bool {
            RedirectHeaders.isSameServer(URL(string: from)!, URL(string: to)!)
        }
        XCTAssertTrue(same("https://music.example/a", "https://music.example/b"))
        XCTAssertTrue(same("http://music.example/a", "https://music.example/b"))
        XCTAssertTrue(same("http://music.example:4533/a", "https://music.example:4533/b"))
        XCTAssertTrue(same("https://MUSIC.example/a", "https://music.example:443/b"))
        XCTAssertFalse(same("https://music.example/a", "http://music.example/b"))
        XCTAssertFalse(same("https://music.example/a", "https://cdn.example/b"))
        XCTAssertFalse(same("https://music.example/a", "https://music.example:8443/b"))
        XCTAssertTrue(same("http://music.example:4533/a", "https://music.example/b"))
        XCTAssertFalse(same("http://music.example:4533/a", "https://music.example:8443/b"))
    }
}

/// Answers every request with a redirect to `redirect` when set, and otherwise with a few bytes, and keeps
/// the headers of the last request, names in lower case.
private final class RecordingServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "redirect.tests.server")
    private let lock = NSLock()
    private var headers: [String: String]?
    private(set) var port: UInt16 = 0
    var redirect: String?
    var onRequest: (() -> Void)?

    var lastHeaders: [String: String]? { lock.withLock { headers } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.handle($0) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else { return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let lines = text.components(separatedBy: "\r\n").dropFirst().prefix { !$0.isEmpty }
            var seen: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                seen[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let isFirstLeg = text.hasPrefix("GET /stream")
            let reply: String
            if let redirect, isFirstLeg {
                reply = "HTTP/1.1 302 Found\r\nLocation: \(redirect)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            } else {
                self.lock.withLock { self.headers = seen }
                reply = "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 4\r\nConnection: close\r\n\r\nabcd"
                self.onRequest?()
            }
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
