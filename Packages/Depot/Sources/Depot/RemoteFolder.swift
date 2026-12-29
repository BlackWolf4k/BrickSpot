#if os(macOS) && !WITHOUT_STORAGE
import Foundation

/// A folder on another computer. Files go straight from memory to it and back, so nothing of them touches a disk of this Mac.
public actor RemoteFolder {
    public struct File: Sendable, Equatable {
        public let name: String, size: Int64, modified: Date, isFolder: Bool
    }

    public enum Problem: LocalizedError, Equatable {
        /// There is no connection, and this is what `ssh` says about it.
        case unreachable(String)
        /// The other computer does not want to.
        case refused(String)

        public var errorDescription: String? { switch self { case .unreachable(let why), .refused(let why): why } }
    }

    private let command: [String], path: String
    private var connection: Connection?
    /// Somebody else may already be connecting.
    private var opening: Task<Connection, any Error>?

    /// `host` as `ssh` knows it, which may be a name from the user's own settings.
    public init(host: String, path: String) {
        self.init(command: ["/usr/bin/ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=10", "-s", host, "sftp"], path: path)
    }

    init(command: [String], path: String) { self.command = command; self.path = path }

    // MARK: Files

    /// Writes a file. It only gets its name when it is complete, so nobody ever finds half of one.
    public func write(_ data: Data, to name: String) async throws {
        let c = try await connected(), part = full(name) + ".part"
        try await put(data, into: part, flags: Flags.write | Flags.create | Flags.empty, in: c)
        // This takes the place of an older file in one go, so there always is a whole one. Servers that cannot do it need two steps.
        do { try await tell(c, .more, "posix-rename@openssh.com", part, full(name)) } catch Problem.refused {
            _ = try? await tell(c, .remove, full(name))
            try await tell(c, .rename, part, full(name))
        }
    }

    /// Writes into a file from a place on, such as its end. If there is no such file, it is made.
    public func write(_ data: Data, to name: String, at start: Int64) async throws {
        try await put(data, into: full(name), flags: Flags.write | Flags.create, at: start, in: try await connected())
    }

    /// The length of a file; 0 if there is none.
    public func size(of name: String) async throws -> Int64 {
        let c = try await connected()
        var m = Message()
        m.add(full(name))
        var answer = try await ask(c, .look, m)
        return answer.kind == 105 ? answer.rest.attributes()?.size ?? 0 : 0
    }

    public func read(_ name: String) async throws -> Data {
        let c = try await connected(), handle = try await open(full(name), Flags.read, in: c)
        var all: Data
        do {
            let size = Int(try await state(handle, in: c).size)
            all = Data(count: size)
            var next = 0, running = 0
            try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                while next < size || running > 0 {
                    if next < size, running < Self.inFlight {
                        let start = next, count = min(Self.piece, size - next)
                        group.addTask { (start, try await Self.fetch(count, at: start, handle, c)) }
                        next += count
                        running += 1
                    } else if let (start, part) = try await group.next() {
                        all.replaceSubrange(start..<start + part.count, with: part)
                        running -= 1
                    }
                }
            }
        } catch { _ = try? await tell(c, .close, handle); throw error }
        try await tell(c, .close, handle)
        return all
    }

    public func remove(_ name: String) async throws { try await tell(try await connected(), .remove, full(name)) }

    public func rename(_ name: String, to new: String) async throws { try await tell(try await connected(), .rename, full(name), full(new)) }

    /// Makes a folder unless it is there already.
    public func makeFolder(_ name: String) async throws {
        if (try? await files(in: name)) != nil { return }
        var m = Message()
        m.add(full(name))
        m.add(0 as UInt32)
        try Self.check(try await connected().ask(.makeFolder, m))
    }

    public func files(in folder: String = "") async throws -> [File] {
        let c = try await connected()
        var m = Message(), all: [File] = []
        m.add(folder.isEmpty ? path : full(folder))
        var answer = try await c.ask(.openFolder, m)
        guard answer.kind == 102, let handle = answer.rest.text() else { throw Self.refusal(answer) }
        var question = Message()
        question.add(handle)
        while true {
            var some = try await c.ask(.readFolder, question)
            guard some.kind == 104, let count = some.rest.number() else { break }
            for _ in 0..<count {
                guard let name = some.rest.text(), some.rest.text() != nil, let a = some.rest.attributes() else { break }
                let n = String(decoding: name, as: UTF8.self)
                if n != ".", n != ".." { all.append(File(name: n, size: a.size, modified: a.modified, isFolder: a.isFolder)) }
            }
        }
        try await tell(c, .close, handle)
        return all
    }

    /// Lets go of the connection, so that the other computer may sleep. The next one who needs it opens a new one.
    public func disconnect() {
        connection?.end()
        connection = nil
    }

    // MARK: Details

    private enum Flags { static let read: UInt32 = 1, write: UInt32 = 2, create: UInt32 = 8, empty: UInt32 = 16 }
    /// Servers answer at most so much at once; several questions on the way make up for the time each of them takes.
    private static let piece = 32_768, inFlight = 32

    private func full(_ name: String) -> String { path + "/" + name }

    private func connected() async throws -> Connection {
        if let connection { return connection }
        if let opening { return try await opening.value }
        let command = command
        let task = Task {
            let c = try Connection(command)
            try await c.greet()
            return c
        }
        opening = task
        defer { opening = nil }
        let c = try await task.value
        connection = c
        return c
    }

    private func put(_ data: Data, into file: String, flags: UInt32, at start: Int64 = 0, in c: Connection) async throws {
        let handle = try await open(file, flags, in: c)
        do {
            var next = data.startIndex, running = 0
            try await withThrowingTaskGroup(of: Void.self) { group in
                while next < data.endIndex || running > 0 {
                    if next < data.endIndex, running < Self.inFlight {
                        let part = data[next..<min(next + Self.piece, data.endIndex)]
                        var m = Message()
                        m.add(handle)
                        m.add(UInt64(start) + UInt64(next - data.startIndex))
                        m.add(Data(part))
                        let question = m
                        group.addTask { try Self.check(try await c.ask(.write, question)) }
                        next = part.endIndex
                        running += 1
                    } else { try await group.next(); running -= 1 }
                }
            }
        } catch { _ = try? await tell(c, .close, handle); throw error }
        try await tell(c, .close, handle)
    }

    private func open(_ file: String, _ flags: UInt32, in c: Connection) async throws -> Data {
        var m = Message()
        m.add(file)
        m.add(flags)
        m.add(0 as UInt32)
        var answer = try await ask(c, .open, m)
        guard answer.kind == 102, let handle = answer.rest.text() else { throw Self.refusal(answer) }
        return handle
    }

    private func state(_ handle: Data, in c: Connection) async throws -> (size: Int64, modified: Date, isFolder: Bool) {
        var m = Message()
        m.add(handle)
        var answer = try await ask(c, .state, m)
        guard answer.kind == 105, let a = answer.rest.attributes() else { throw Self.refusal(answer) }
        return a
    }

    /// Servers may send less than was asked for.
    private static func fetch(_ count: Int, at start: Int, _ handle: Data, _ c: Connection) async throws -> Data {
        var all = Data()
        while all.count < count {
            var m = Message()
            m.add(handle)
            m.add(UInt64(start + all.count))
            m.add(UInt32(count - all.count))
            var answer = try await c.ask(.read, m)
            guard answer.kind == 103, let part = answer.rest.text(), !part.isEmpty else { throw refusal(answer) }
            all.append(part)
        }
        return all
    }

    private func tell(_ c: Connection, _ question: Connection.Question, _ texts: String...) async throws { try await tell(c, question, texts.map { Data($0.utf8) }) }
    private func tell(_ c: Connection, _ question: Connection.Question, _ handle: Data) async throws { try await tell(c, question, [handle]) }
    private func tell(_ c: Connection, _ question: Connection.Question, _ texts: [Data]) async throws {
        var m = Message()
        for t in texts { m.add(t) }
        try Self.check(try await ask(c, question, m))
    }

    /// A connection that broke is no good for the next question either.
    private func ask(_ c: Connection, _ question: Connection.Question, _ m: Message) async throws -> Connection.Answer {
        do { return try await c.ask(question, m) } catch {
            if connection === c { disconnect() }
            throw error
        }
    }

    private static func check(_ answer: Connection.Answer) throws {
        var a = answer
        guard a.kind == 101, a.rest.number() == 0 else { throw refusal(answer) }
    }

    private static func refusal(_ answer: Connection.Answer) -> Problem {
        var a = answer
        guard a.kind == 101, let code = a.rest.number() else { return .refused("The server gave an answer that makes no sense here.") }
        let said = a.rest.text().map { String(decoding: $0, as: UTF8.self) } ?? ""
        return .refused(said.isEmpty ? "The server refused, with number \(code)." : said)
    }
}
#endif
