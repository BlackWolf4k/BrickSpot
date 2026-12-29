#if os(macOS) && !RELEASE
import Foundation
import Network
import os

/// As much of a web server as one page for the own home needs: short questions and answers, over a few connections that stay open.
nonisolated final class WebServer: Sendable {
    struct Question: Sendable {
        var method = "", path = ""
        var query: [String: String] = [:]
        /// With names in lower case.
        var headers: [String: String] = [:]
        var body = Data()

        func number(_ name: String) -> Double? { query[name].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
        /// The value of a cookie that the browser sent along.
        func cookie(_ name: String) -> String? {
            headers["cookie"]?.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
    }

    struct Answer: Sendable {
        var status = 200
        var type = "text/plain; charset=utf-8"
        var headers: [String: String] = [:]
        var body = Data()

        static func problem(_ status: Int) -> Answer { Answer(status: status, body: Data((names[status] ?? "").utf8)) }
        fileprivate static let names = [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 413: "Content Too Large", 431: "Request Header Fields Too Large"]
    }

    enum State: Sendable { case waiting, ready, failed(String) }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "brickspot.web", qos: .userInitiated)
    private let answer: @Sendable (Question) async -> Answer
    private let connections = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: NWConnection]())

    /// More are never needed, not even by several iPads.
    private static let mostConnections = 48, longestHead = 16_384, longestBody = 65_536
    /// Seconds after which a connection is closed that nobody uses.
    private static let patience = 90.0

    /// Listens to the network at home, or only to this Mac.
    init(port: UInt16, onlyThisMac: Bool, answer: @escaping @Sendable (Question) async -> Answer) throws {
        let way = NWParameters.tcp
        way.allowLocalEndpointReuse = true
        (way.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
        let door = NWEndpoint.Port(rawValue: port)!
        if onlyThisMac { way.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: door) } else { way.acceptLocalOnly = true }
        listener = try onlyThisMac ? NWListener(using: way) : NWListener(using: way, on: door)
        self.answer = answer
    }

    func start(_ report: @escaping @Sendable (State) -> Void) {
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: report(.ready)
            case .waiting(let problem), .failed(let problem): report(.failed(problem.localizedDescription))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in self?.welcome(c) }
        listener.start(queue: queue)
    }

    func stop() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
        for c in connections.withLock({ all in defer { all = [:] }; return Array(all.values) }) { c.cancel() }
    }

    // MARK: Connections

    private func welcome(_ c: NWConnection) {
        let hasRoom = connections.withLock { all in
            if all.count < Self.mostConnections { all[ObjectIdentifier(c)] = c; return true }
            return false
        }
        guard hasRoom else { return c.cancel() }
        c.start(queue: queue)
        Task { [weak self] in
            await self?.serve(c)
            c.cancel()
            self?.connections.withLock { $0[ObjectIdentifier(c)] = nil }
        }
    }

    private func serve(_ c: NWConnection) async {
        var rest = Data()
        while let (question, isLast) = await question(from: c, &rest) {
            guard let question else { _ = await send(.problem(400), isLast: true, to: c); return }
            guard await send(await answer(question), isLast: isLast, isShort: question.method == "HEAD", to: c), !isLast else { return }
        }
    }

    /// The next thing that a browser wants to know, and whether it is the last. No question at all means that it cannot be understood; nothing
    /// means that nobody is there any more. `rest` is what has come in beyond that.
    private func question(from c: NWConnection, _ rest: inout Data) async -> (Question?, Bool)? {
        let end = Data("\r\n\r\n".utf8)
        var head = rest.range(of: end)
        while head == nil {
            // Browsers first try whether there is an encrypted way. There is none, and the sooner they know, the better.
            if rest.first == 0x16 { return nil }
            guard rest.count < Self.longestHead else { return (nil, true) }
            guard let more = await receive(c) else { return nil }
            rest.append(more)
            head = rest.range(of: end)
        }
        guard let head, let text = String(data: rest[rest.startIndex..<head.lowerBound], encoding: .utf8), var q = Self.question(text) else { return (nil, true) }
        rest = Data(rest[head.upperBound...])
        let length = q.headers["content-length"].map { Int($0) ?? -1 } ?? 0
        guard length >= 0, length <= Self.longestBody, q.headers["transfer-encoding"] == nil else { return (nil, true) }
        while rest.count < length {
            guard let more = await receive(c) else { return nil }
            rest.append(more)
        }
        q.body = Data(rest.prefix(length))
        rest = Data(rest.dropFirst(length))
        return (q, q.headers["connection"]?.lowercased() == "close")
    }

    private static func question(_ head: String) -> Question? {
        let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), let address = URLComponents(string: String(first[1])), address.path.hasPrefix("/") else { return nil }
        var q = Question(method: String(first[0]), path: address.path)
        for item in address.queryItems ?? [] { q.query[item.name] = item.value ?? "" }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            q.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return q
    }

    private func receive(_ c: NWConnection) async -> Data? {
        // Closing the connection also ends the waiting.
        let end = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + Self.patience, execute: end)
        defer { end.cancel() }
        return await withCheckedContinuation { done in
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in done.resume(returning: data?.isEmpty == false ? data : nil) }
        }
    }

    /// Returns whether it was sent.
    private func send(_ a: Answer, isLast: Bool, isShort: Bool = false, to c: NWConnection) async -> Bool {
        var head = "HTTP/1.1 \(a.status) \(Answer.names[a.status] ?? "")\r\n"
        var headers = ["Connection": isLast ? "close" : "keep-alive", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "Cache-Control": "no-store"]
        if a.status != 204 {
            headers["Content-Type"] = a.type
            headers["Content-Length"] = "\(a.body.count)"
        }
        for (name, value) in headers.merging(a.headers, uniquingKeysWith: { $1 }) { head += "\(name): \(value)\r\n" }
        let data = Data((head + "\r\n").utf8) + (isShort || a.status == 204 ? Data() : a.body)
        return await withCheckedContinuation { done in c.send(content: data, completion: .contentProcessed { done.resume(returning: $0 == nil) }) }
    }
}
#endif
