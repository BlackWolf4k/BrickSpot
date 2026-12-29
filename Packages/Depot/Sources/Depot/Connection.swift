#if os(macOS) && !WITHOUT_STORAGE
import Foundation
import os

/// A connection to an SFTP server: questions go out in order, and every answer finds whoever waits for it.
///
/// SFTP is the file protocol of SSH, spoken here in version 3, which every server knows. The `ssh` that comes with macOS carries it. That program
/// uses the keys and settings of whoever is logged in, and nothing of them is ever seen here.
final class Connection: @unchecked Sendable {
    enum Question: UInt8 { case open = 3, close, read, write, state = 8, openFolder = 11, readFolder, remove, makeFolder, look = 17, rename, more = 200 }

    /// What the server says: a number for the kind of answer, and the rest of the message after the number of the question.
    struct Answer: Sendable {
        let kind: UInt8
        var rest: Message
    }

    private let process = Process(), questions = Pipe(), answers = Pipe(), complaints = Pipe()
    private let lock = NSLock(), out = DispatchQueue(label: "brickspot.depot.out", qos: .utility)
    private var waiting: [UInt32: CheckedContinuation<Answer, any Error>] = [:], number: UInt32 = 0
    private var greeting: CheckedContinuation<Void, any Error>?
    private var words = Data(), isOver = false
    /// The programs of all connections. `ssh` does not end with the app that has started it: if the server no longer answers, it holds on for half a
    /// minute, and as long as that, macOS counts the app as running.
    private static let running = OSAllocatedUnfairLock<[Process]>(uncheckedState: [])

    /// `command` starts the program that leads to the server.
    init(_ command: [String]) throws {
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.standardInput = questions
        process.standardOutput = answers
        process.standardError = complaints
        // When the connection breaks, that has to be an error, not a signal that ends the app.
        _ = fcntl(questions.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        Self.running.withLockUnchecked { $0.append(process) }
        for end in [questions.fileHandleForReading, answers.fileHandleForWriting, complaints.fileHandleForWriting] { try? end.close() }
        Thread.detachNewThread { [self] in
            while let part = try? complaints.fileHandleForReading.read(upToCount: 4096), !part.isEmpty { lock.withLock { words = (words + part).suffix(2000) } }
        }
        Thread.detachNewThread { [self] in listen() }
    }

    deinit { end() }

    /// Has to come first: both sides say which version they speak.
    func greet() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            guard lock.withLock({ if isOver { return false }; greeting = c; return true }) else { return c.resume(throwing: problem) }
            var hello = Message()
            hello.add(3 as UInt32)
            send(1, hello)
        }
    }

    func ask(_ question: Question, _ fields: Message) async throws -> Answer {
        try await withCheckedThrowingContinuation { c in
            let id: UInt32? = lock.withLock {
                guard !isOver else { return nil }
                number &+= 1
                waiting[number] = c
                return number
            }
            guard let id else { return c.resume(throwing: problem) }
            var m = Message()
            m.add(id)
            m.data.append(fields.data)
            send(question.rawValue, m)
        }
    }

    func end() {
        lock.withLock { isOver = true }
        try? questions.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        forget()
    }

    /// Ends all connections there are, at once.
    static func endAll() {
        for process in running.withLockUnchecked({ defer { $0 = [] }; return $0 }) where process.isRunning { process.terminate() }
    }

    // MARK: Details

    private func forget() { Self.running.withLockUnchecked { $0.removeAll { $0 === process } } }

    private var problem: RemoteFolder.Problem {
        // The last thing `ssh` said is what went wrong.
        let said = String(decoding: lock.withLock { words }, as: UTF8.self).split(whereSeparator: \.isNewline).last.map(String.init)
        return .unreachable(said ?? "The connection was closed.")
    }

    private func send(_ kind: UInt8, _ m: Message) {
        var packet = Message()
        packet.add(UInt32(m.data.count + 1))
        packet.data.append(kind)
        packet.data.append(m.data)
        let bytes = packet.data
        out.async { [self] in do { try questions.fileHandleForWriting.write(contentsOf: bytes) } catch { fail() } }
    }

    private func listen() {
        let from = answers.fileHandleForReading
        func read(_ count: Int) -> Data? {
            var all = Data()
            while all.count < count { guard let part = try? from.read(upToCount: count - all.count), !part.isEmpty else { return nil }; all.append(part) }
            return all
        }
        while let head = read(4) {
            var h = Message(head)
            // No honest message is larger than this.
            guard let length = h.number(), length > 0, length < 1 << 20, let body = read(Int(length)) else { break }
            var rest = Message(body.dropFirst())
            if body.first == 2 { lock.withLock { defer { greeting = nil }; return greeting }?.resume(); continue }
            guard let id = rest.number() else { break }
            lock.withLock { waiting.removeValue(forKey: id) }?.resume(returning: Answer(kind: body.first!, rest: rest))
        }
        fail()
    }

    private func fail() {
        // `ssh` may still be saying why.
        Thread.sleep(forTimeInterval: 0.05)
        let (all, first) = lock.withLock { defer { waiting = [:]; greeting = nil; isOver = true }; return (Array(waiting.values), greeting) }
        let why = problem
        for c in all { c.resume(throwing: why) }
        first?.resume(throwing: why)
    }
}

/// Numbers and texts, one after the other, the way SFTP wants them: large ends first, and every text with its length in front.
struct Message: Sendable {
    private(set) var position = 0
    var data = Data()

    init(_ data: some DataProtocol = Data()) { self.data = Data(data) }

    mutating func add(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func add(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func add(_ v: Data) { add(UInt32(v.count)); data.append(v) }
    mutating func add(_ v: String) { add(Data(v.utf8)) }

    mutating func number() -> UInt32? { take(4).map { $0.reduce(0) { $0 << 8 | UInt32($1) } } }
    mutating func long() -> UInt64? { take(8).map { $0.reduce(0) { $0 << 8 | UInt64($1) } } }
    mutating func text() -> Data? { number().flatMap { take(Int($0)) } }

    /// Size, date and whether it is a folder, of the file a message tells about.
    mutating func attributes() -> (size: Int64, modified: Date, isFolder: Bool)? {
        guard let flags = number() else { return nil }
        var size: UInt64 = 0, mode: UInt32 = 0, date: UInt32 = 0
        if flags & 1 != 0 { guard let v = long() else { return nil }; size = v }
        if flags & 2 != 0 { guard long() != nil else { return nil } }
        if flags & 4 != 0 { guard let v = number() else { return nil }; mode = v }
        if flags & 8 != 0 { guard number() != nil, let v = number() else { return nil }; date = v }
        if flags & 0x8000_0000 != 0 { guard let n = number() else { return nil }; for _ in 0..<n { guard text() != nil, text() != nil else { return nil } } }
        return (Int64(clamping: size), Date(timeIntervalSince1970: TimeInterval(date)), mode & 0o170000 == 0o040000)
    }

    private mutating func take(_ count: Int) -> Data? {
        guard count >= 0, data.count - position >= count else { return nil }
        defer { position += count }
        return data.subdata(in: position..<position + count)
    }
}
#endif
