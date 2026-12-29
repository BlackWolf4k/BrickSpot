import Foundation
import Testing
@testable import Depot

/// With the SFTP server that comes with macOS, on a folder of its own, instead of a computer far away. One after the other, because one of the tests
/// ends all connections there are.
@Suite(.serialized) struct DepotTests {
    private static let server = ["/usr/libexec/sftp-server"]

    /// Goes away with the test.
    private final class Room {
        let url = FileManager.default.temporaryDirectory.appending(path: "depot-\(UUID().uuidString)")
        var path: String { url.path }
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private static func noise(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }

    @Test(arguments: [0, 1, 32_768, 32_769, 3_000_000]) func whatGoesThereComesBack(size: Int) async throws {
        let room = try Room(), far = RemoteFolder(command: Self.server, path: room.path), data = Self.noise(size)
        try await far.write(data, to: "a.bin")
        #expect(try await far.read("a.bin") == data)
        #expect(try await far.files().map(\.name) == ["a.bin"], "nothing half finished is left")
        // Once more over the same name, and then some more at the end.
        try await far.write(data + data, to: "a.bin")
        #expect(try await far.size(of: "a.bin") == Int64(size * 2))
        #expect(try await far.size(of: "b.bin") == 0)
        try await far.write(Data("more".utf8), to: "a.bin", at: Int64(size * 2))
        #expect(try await far.read("a.bin") == data + data + Data("more".utf8))
        try await far.remove("a.bin")
        #expect(try await far.files().isEmpty)
        await #expect(throws: RemoteFolder.Problem.self) { try await far.read("a.bin") }
        withExtendedLifetime(room) {}
    }

    /// Whoever looks while a file is being replaced finds the old one or the new one, but never none.
    @Test func replacedInOneGo() async throws {
        let room = try Room(), far = RemoteFolder(command: Self.server, path: room.path), other = RemoteFolder(command: Self.server, path: room.path)
        try await far.write(Data("0".utf8), to: "a.json")
        async let writing: Void = { for k in 1...300 { try await far.write(Data("\(k)".utf8), to: "a.json") } }()
        var last = 0, looks = 0
        while last < 300 {
            let now = Int(String(decoding: try await other.read("a.json"), as: UTF8.self)) ?? -1
            #expect(now >= last)
            guard now >= last else { break }
            last = now
            looks += 1
        }
        try await writing
        #expect(looks > 50)
        // A server that cannot do it in one go still gets there.
        let old = RemoteFolder(command: Self.server + ["-P", "posix-rename"], path: room.path)
        try await old.write(Data("new".utf8), to: "a.json")
        #expect(try await old.read("a.json") == Data("new".utf8))
        #expect(try await old.files().map(\.name) == ["a.json"])
        withExtendedLifetime(room) {}
    }

    /// Several files at once share a connection.
    @Test func manyAtOnce() async throws {
        let room = try Room(), far = RemoteFolder(command: Self.server, path: room.path), files = (0..<12).map { ("\($0).bin", Self.noise(50_000 + $0)) }
        try await withThrowingTaskGroup(of: Void.self) { g in for (name, data) in files { g.addTask { try await far.write(data, to: name) } }; try await g.waitForAll() }
        for (name, data) in files { #expect(try await far.read(name) == data) }
        withExtendedLifetime(room) {}
    }

    @Test func oldestMakeRoom() async throws {
        let room = try Room(), place = Depot.Place(host: "", path: room.path, gigabytes: 0.000_010)
        let depot = Depot(place, folder: RemoteFolder(command: Self.server, path: room.path))
        // 10,000 bytes in all: 2,000 for reports, 8,000 for recordings.
        await depot.keep(Data("first\n".utf8), as: "reports.jsonl", on: .reports, isMore: true)
        for k in 0..<5 { await depot.keep(Self.noise(900), as: "r\(k)", on: .reports) }
        for k in 0..<6 { await depot.keep(Self.noise(2000), as: "c\(k)", on: .recordings) }
        await depot.keep(Data("second\n".utf8), as: "reports.jsonl", on: .reports, isMore: true)
        #expect(await depot.finish(within: .seconds(20)))
        #expect(try await Set(depot.files(on: .reports).map(\.name)) == ["reports.jsonl", "r3", "r4"])
        #expect(try await Set(depot.files(on: .recordings).map(\.name)) == ["c2", "c3", "c4", "c5"])
        #expect(try await depot.read("reports.jsonl", on: .reports) == Data("first\nsecond\n".utf8))
        // Somebody who comes later finds the same.
        let other = Depot(place, folder: RemoteFolder(command: Self.server, path: room.path))
        #expect(try await other.files(on: .reports).count == 3)
        withExtendedLifetime(room) {}
    }

    /// What the user has checked stays, however full it gets, and the other shelves have to do with less.
    @Test func goldStays() async throws {
        let room = try Room(), place = Depot.Place(host: "", path: room.path, gigabytes: 0.000_010)
        let depot = Depot(place, folder: RemoteFolder(command: Self.server, path: room.path))
        for k in 0..<5 { await depot.keep(Self.noise(1000), as: "g\(k)", on: .gold) }
        // 5,000 bytes are left: 4,000 of them for recordings.
        for k in 0..<3 { await depot.keep(Self.noise(2000), as: "c\(k)", on: .recordings) }
        for k in 5..<12 { await depot.keep(Self.noise(1000), as: "g\(k)", on: .gold) }
        // Now nothing is left for anything else but the newest.
        await depot.keep(Self.noise(10), as: "c3", on: .recordings)
        #expect(await depot.finish(within: .seconds(20)))
        #expect(try await depot.files(on: .gold).count == 12)
        #expect(try await depot.files(on: .recordings).map(\.name) == ["c3"])
        withExtendedLifetime(room) {}
    }

    /// A line that only got there in part before the connection broke is not there twice in the end.
    @Test func brokenLinesAreMended() async throws {
        let room = try Room(), script = room.url.appending(path: "server.sh"), once = room.url.appending(path: "once"), shelf = room.url.appending(path: "shelf")
        defer { withExtendedLifetime(room) {} }
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        // The first connection takes in 100,000 bytes and then breaks.
        try Data("#!/bin/sh\n[ -e '\(once.path)' ] && exec /usr/libexec/sftp-server\ntouch '\(once.path)'\ndd bs=1 count=100000 2>/dev/null | /usr/libexec/sftp-server\n".utf8).write(to: script)
        let depot = Depot(Depot.Place(host: "", path: shelf.path, gigabytes: 1), folder: RemoteFolder(command: ["/bin/sh", script.path], path: shelf.path)), line = Self.noise(300_000)
        await depot.keep(Data("first\n".utf8), as: "list.jsonl", on: .reports, isMore: true)
        await depot.keep(line, as: "list.jsonl", on: .reports, isMore: true)
        #expect(await depot.finish(within: .seconds(20)))
        #expect(try await depot.read("list.jsonl", on: .reports) == Data("first\n".utf8) + line)
    }

    /// As long as the other computer sleeps, everything waits.
    @Test func waitsForTheServer() async throws {
        let room = try Room(), script = room.url.appending(path: "server.sh"), door = room.url.appending(path: "awake"), shelf = room.url.appending(path: "shelf")
        defer { withExtendedLifetime(room) {} }
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n[ -e '\(door.path)' ] || { echo 'connect to host nas port 22: Connection refused' >&2; exit 255; }\nexec /usr/libexec/sftp-server\n".utf8).write(to: script)
        let depot = Depot(Depot.Place(host: "", path: shelf.path, gigabytes: 1), folder: RemoteFolder(command: ["/bin/sh", script.path], path: shelf.path))
        await depot.keep(Data("hello".utf8), as: "a.txt", on: .reports)
        #expect(await !depot.finish(within: .seconds(1)))
        #expect(await depot.state.problem?.contains("refused") == true)
        #expect(await depot.state.waiting == 1)
        try Data().write(to: door)
        #expect(await depot.finish(within: .seconds(15)))
        #expect(try await depot.read("a.txt", on: .reports) == Data("hello".utf8))
        #expect(await depot.state.problem == nil)
    }

    /// `ssh` does not notice that the app is gone while the other computer does not answer. It has to end with the app all the same.
    @Test func nothingStaysBehind() async throws {
        let silent = try Connection(["/bin/sleep", "60"]), start = ContinuousClock.now
        let greeting = Task { try await silent.greet() }
        try await Task.sleep(for: .milliseconds(200))
        Depot.hangUp()
        await #expect(throws: RemoteFolder.Problem.self) { try await greeting.value }
        #expect(start.duration(to: .now) < .seconds(5))
    }
}
