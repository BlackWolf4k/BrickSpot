import CoreGraphics
import Foundation
import ManualKit
import PDFKit

setlinebuf(stdout)
let args = CommandLine.arguments
/// Name, arguments, how many of them are needed, and what it does.
let commands: [(name: String, arguments: String, needed: Int, meaning: String)] = [
    ("import", "<pdf>", 1, "reads the manual the way the app does and saves the index next to it"),
    ("index", "<pdf> <folder> [page…]", 2, "recognises all drawings, prints how certain that was, and draws the given pages"),
    ("outlines", "<pdf> <page> <zoom> <png>", 4, "a page with every piece lit up as in the app (needs a saved index)"),
    ("steps", "<pdf> [examples]", 1, "whether the pieces found in every step add up to its parts box"),
    ("scene", "<pdf> <folder> <page.step.part>…", 3, "what the solver sees in a drawing and what it makes of it"),
    ("blind", "<pdf> [examples]", 1, "how often a part is recognised by its outline alone"),
    ("lines", "<pdf>", 1, "which lines of the exact shapes the pictures in the parts boxes show (needs LIBRARY)"),
    ("poses", "<pdf> [step or page.step.part…]", 1, "where the exact shapes of the parts lie in the drawings (needs LIBRARY)"),
    ("cameras", "<pdf>", 1, "the perspective of every drawing"),
    ("enclosed", "<pdf>", 1, "whether what red outlines enclose is what was found to be new"),
    ("late", "<pdf>", 1, "how often the second fit finds a known place"),
    ("sizes", "<pdf>", 1, "how large every drawing is"),
    ("pages", "<pdf> <width> <folder>", 3, "whole pages as grey pictures"),
    ("lit", "<pdf> <page>", 2, "outlines of everything that lights up on a page (needs a saved index)"),
    ("solids", "<pdf> <folder>", 2, "the bodies read from the parts pictures, and the names of all parts"),
    ("shapes", "<pdf> <library> <folder>", 3, "how well the shapes in the part library match the pictures in the manual"),
    ("catalog", "<pdf> [png]", 1, "the parts list, and what the steps call for"),
    ("rects", "<pdf> [page…]", 1, "building pages, steps and drawings"),
    ("groups", "<pdf> <folder> <page>…", 3, "how drawings are split into faces and pieces"),
    ("text", "<pdf> <page>…", 2, "words on a page with their places"),
    ("dump", "<pdf> <folder> <page>…", 3, "pictures and lines on a page"),
    ("paint", "<pdf> <page>…", 2, "the order in which a page is painted"),
]
guard args.count > 1, let command = commands.first(where: { $0.name == args[1] }), args.count - 2 >= command.needed else {
    print("usage: manualtool <command> …\n")
    for c in commands { print("  \(c.name) \(c.arguments)\n      \(c.meaning)") }
    exit(2)
}
switch args[1] {
case "text":
    let source = try ManualSource(url: URL(fileURLWithPath: args[2]))
    for n in args[3...].compactMap({ Int($0) }) {
        print("page \(n)")
        for t in source.tokens(onPage: n) {
            print(String(format: "  %7.2f %7.2f %6.2f %6.2f  %4.1f  ", t.rect.minX, t.rect.minY, t.rect.width, t.rect.height, t.fontSize) + t.text)
        }
    }
case "catalog":
    Diagnostics.catalog(try ManualSource(url: URL(fileURLWithPath: args[2])), sheet: args.count > 3 ? URL(fileURLWithPath: args[3]) : nil)
case "dump":
    Diagnostics.dump(try ManualSource(url: URL(fileURLWithPath: args[2])), to: URL(fileURLWithPath: args[3]), pages: args[4...].compactMap { Int($0) })
case "groups":
    Diagnostics.groups(try ManualSource(url: URL(fileURLWithPath: args[2])), to: URL(fileURLWithPath: args[3]), pages: args[4...].compactMap { Int($0) })
case "paint":
    Diagnostics.paint(try ManualSource(url: URL(fileURLWithPath: args[2])), pages: args[3...].compactMap { Int($0) })
case "rects":
    Diagnostics.rects(try ManualSource(url: URL(fileURLWithPath: args[2])), pages: args[3...].compactMap { Int($0) })
case "index":
    Diagnostics.index(try ManualSource(url: URL(fileURLWithPath: args[2])), to: URL(fileURLWithPath: args[3]), pages: Set(args[4...].compactMap { Int($0) }))
case "import":
    try Diagnostics.importManual(URL(fileURLWithPath: args[2]))
case "outlines":
    try Diagnostics.outlines(URL(fileURLWithPath: args[2]), page: Int(args[3]) ?? 1, zoom: Double(args[4]) ?? 2, to: URL(fileURLWithPath: args[5]))
case "enclosed":
    Diagnostics.enclosed(try ManualSource(url: URL(fileURLWithPath: args[2])))
case "late":
    Diagnostics.late(try ManualSource(url: URL(fileURLWithPath: args[2])))
case "sizes":
    Diagnostics.sizes(try ManualSource(url: URL(fileURLWithPath: args[2])))
case "pages":
    Diagnostics.pages(URL(fileURLWithPath: args[2]), width: Int(args[3]) ?? 800, to: URL(fileURLWithPath: args[4]))
case "lit":
    Diagnostics.shapesOnPage(URL(fileURLWithPath: args[2]), page: Int(args[3]) ?? 1)
case "solids":
    Diagnostics.solids(try ManualSource(url: URL(fileURLWithPath: args[2])), to: URL(fileURLWithPath: args[3]))
case "lines":
    Diagnostics.lines(try ManualSource(url: URL(fileURLWithPath: args[2])))
case "poses":
    Diagnostics.poses(try ManualSource(url: URL(fileURLWithPath: args[2])), only: Set(args[3...]))
case "cameras":
    Diagnostics.cameras(try ManualSource(url: URL(fileURLWithPath: args[2])))
case "steps":
    Diagnostics.steps(try ManualSource(url: URL(fileURLWithPath: args[2])), examples: args.count > 3 ? Int(args[3]) ?? 20 : 20)
case "scene":
    Diagnostics.scene(try ManualSource(url: URL(fileURLWithPath: args[2])), to: URL(fileURLWithPath: args[3]), only: Set(args[4...]))
case "shapes":
    Diagnostics.shapes(try ManualSource(url: URL(fileURLWithPath: args[2])), library: URL(fileURLWithPath: args[3]), to: URL(fileURLWithPath: args[4]))
case "blind":
    Diagnostics.blind(try ManualSource(url: URL(fileURLWithPath: args[2])), examples: args.count > 3 ? Int(args[3]) ?? 20 : 20, only: args.count > 4 ? args[4] : nil, folder: args.count > 5 ? URL(fileURLWithPath: args[5]) : nil)
default: break
}
