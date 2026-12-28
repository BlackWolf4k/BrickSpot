import Depot
import Foundation

// Looks after the folder where BrickSpot keeps what it collects. Nothing touches the disk of this Mac: files come from the standard input and go
// to the standard output.
let args = Array(CommandLine.arguments.dropFirst())

func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

guard args.count >= 2, let place = Depot.Place(contentsOf: URL(fileURLWithPath: args[0])) else {
    say("""
    usage: depottool <storage.json> <command> …
      list [gold|reports|recordings] what is there, oldest first
      get <shelf> <file>             to the standard output
      put <shelf> <file>             from the standard input
      send <shelf> [-dated] <file>…  copies local files, and reads each one back to compare it; their dates may go in front of their names
      remove <shelf> <file>…
    """)
    exit(2)
}

let depot = Depot(place)

func shelf(_ i: Int) -> Depot.Shelf {
    guard args.count > i, let s = Depot.Shelf(rawValue: args[i]) else { say("no such shelf"); exit(2) }
    return s
}

do {
    switch args[1] {
    case "list":
        for s in args.count > 2 ? [shelf(2)] : Depot.Shelf.allCases {
            let files = try await depot.files(on: s)
            print("\(s.rawValue): \(files.count) files, \(files.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)))")
            for f in files { print("  \(f.modified.formatted(.iso8601)) \(f.size) \(f.name)") }
        }
    case "get": FileHandle.standardOutput.write(try await depot.read(args[3], on: shelf(2)))
    case "put":
        await depot.keep(FileHandle.standardInput.readDataToEndOfFile(), as: args[3], on: shelf(2))
        guard await depot.finish(within: .seconds(120)) else { say(await depot.state.problem ?? "not finished"); exit(1) }
    case "send":
        let s = shelf(2), isDated = args.contains("-dated"), files = args[3...].filter { $0 != "-dated" }
        for f in files {
            let url = URL(fileURLWithPath: f), data = try Data(contentsOf: url), date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date ?? .now
            let name = (isDated ? date.formatted(.iso8601.year().month().day().dateSeparator(.dash)) + "_" : "") + url.lastPathComponent
            await depot.keep(data, as: name, on: s)
            guard await depot.finish(within: .seconds(120)) else { say("\(name): \(await depot.state.problem ?? "not finished")"); exit(1) }
            guard try await depot.read(name, on: s) == data else { say("\(name) came back changed"); exit(1) }
            print("same \(f)")
        }
        print("\(files.count) files are there, and came back unchanged")
    case "remove": for f in args[3...] { try await depot.remove(f, on: shelf(2)) }
    default: say("no such command"); exit(2)
    }
    await depot.disconnect()
} catch { say(error.localizedDescription); exit(1) }
