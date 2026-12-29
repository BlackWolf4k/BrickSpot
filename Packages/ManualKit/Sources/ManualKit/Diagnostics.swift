#if os(macOS) && !RELEASE
import AppKit
import BrickParts
import ImageIO
import simd

/// Developer checks behind `manualtool`; the app does not use these.
public enum Diagnostics {
    typealias Structure = ManualStructure
    static func structure(_ source: ManualSource) -> Structure { ManualStructure.read(source) }

    /// The part library named by LIBRARY in the environment.
    static var library: PartLibrary? { ProcessInfo.processInfo.environment["LIBRARY"].flatMap { PartLibrary(folder: URL(fileURLWithPath: $0)) } }

    /// All drawings, or those of some pages: FIRST=40 LAST=60 in the environment limits the test to these.
    static func drawings(_ s: Structure, _ source: ManualSource) -> [Drawing] {
        func number(_ key: String) -> Int? { ProcessInfo.processInfo.environment[key].flatMap { Int($0) } }
        let first = number("FIRST") ?? 0, last = number("LAST") ?? .max
        return s.drawings(source).filter { $0.page >= first && $0.page <= last }
    }

    public static func catalog(_ source: ManualSource, sheet sheetURL: URL? = nil) {
        let start = Date()
        let s = structure(source)
        print(String(format: "read in %.2f s", Date().timeIntervalSince(start)))
        let inventory = s.inventory
        print("inventory entries: \(inventory.count), pieces: \(inventory.map(\.quantity).reduce(0, +)), distinct numbers: \(Set(inventory.map(\.elementID)).count)")
        print("parts-box pictures: \(s.parts.count), pieces: \(s.parts.map(\.part.quantity).reduce(0, +)), step numbers \(s.steps.stepNumbers.count) up to \(s.steps.stepNumbers.max() ?? 0), font size \(s.steps.numberSize)")
        var used = [Int](repeating: 0, count: inventory.count)
        for p in s.parts { if let m = p.match { used[m.entry] += p.part.quantity } }
        let wrong = inventory.indices.filter { used[$0] != inventory[$0].quantity }
        print("entries whose step quantities equal the inventory: \(inventory.count - wrong.count) / \(inventory.count)")
        for i in wrong { print("  \(inventory[i].elementID!) inventory \(inventory[i].quantity) steps \(used[i])") }
        print("unmatched:", s.parts.filter { $0.match == nil }.map { "p\($0.part.page)" })
        print("steps with a gap:", zip(s.steps.stepNumbers, s.steps.stepNumbers.dropFirst()).filter { $1 != $0 + 1 })
        let doubtful = s.parts.filter { !($0.match?.isCertain ?? false) }
        print("not certain: \(doubtful.count)")
        for p in doubtful.prefix(25) { if let m = p.match { print(String(format: "  p%d step %d %dx -> %@ cost %.3f next %.3f", p.part.page, p.step, p.part.quantity, inventory[m.entry].elementID!, m.cost, m.runnerUp)) } }
        let margins = s.parts.compactMap { $0.match.map { $0.runnerUp - $0.cost } }.sorted(), costs = s.parts.compactMap { $0.match?.cost }.sorted()
        print(String(format: "cost median %.3f p95 %.3f max %.3f; margin p1 %.3f p5 %.3f median %.3f", costs[costs.count / 2], costs[costs.count * 95 / 100], costs.last!, margins[margins.count / 100], margins[margins.count / 20], margins[margins.count / 2]))

        // How often is a part's colour unique inside its step?
        var solo = 0, byColor = 0, ambiguous = 0
        for (_, group) in Dictionary(grouping: s.parts.filter { $0.match != nil }, by: \.step) {
            let entries = Array(Set(group.map { $0.match!.entry }))
            let colors = entries.map { inventory[$0].picture.mainColor }
            for i in entries.indices {
                if entries.count == 1 { solo += 1 }
                else if colors.indices.allSatisfy({ $0 == i || colors[$0].distance(to: colors[i]) > 45 }) { byColor += 1 } else { ambiguous += 1 }
            }
        }
        print("new parts per step: only part \(solo), unique colour \(byColor), shares its colour \(ambiguous)")
        if let sheetURL {
            let sheet = DebugSheet(cell: CGSize(width: 150, height: 110))
            var seen = Set<String>()
            for p in s.parts { if let m = p.match, m.cost > 0.08, seen.insert("\(m.entry) \(Int(m.cost * 40))").inserted {
                sheet.add([.init(image: p.part.picture.bitmap.cgImage(), caption: "p\(p.part.page) " + String(format: "%.3f/%.3f", m.cost, m.runnerUp)), .init(image: inventory[m.entry].picture.bitmap.cgImage(), caption: inventory[m.entry].elementID!)])
            } }
            sheet.write(to: sheetURL, columnsOfRows: 5)
        }
    }
}

extension Diagnostics {
    /// Writes every drawing of the given pages as a PNG named after its page, step and size.
    public static func dump(_ source: ManualSource, to folder: URL, pages: [Int]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (k, d) in structure(source).drawings(source, pages: pages).enumerated() {
            guard let image = d.bitmap.cgImage(), let out = CGImageDestinationCreateWithURL(folder.appendingPathComponent(String(format: "d%03d_s%03d_%02d.png", d.page, d.step, k)) as CFURL, "public.png" as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(out, image, nil)
            CGImageDestinationFinalize(out)
        }
    }
}

extension Diagnostics {
    /// Paints the pieces that faces were grouped into.
    public static func groups(_ source: ManualSource, to folder: URL, pages: [Int]) {
        let s = structure(source)
        let list = s.drawings(source, pages: pages)
        nonisolated(unsafe) var pictures = [CGImage?](repeating: nil, count: list.count)
        nonisolated(unsafe) var notes = [String](repeating: "", count: list.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            let d = list[i], start = Date()
            let faces = FaceSegmenter.segment(d.bitmap, background: d.background), map = InkMap(d.bitmap, faces: faces), graph = FaceGraph(faces: faces, map: map)
            let g = PieceGrouper.group(faces: faces, map: map, graph: graph, scale: 1.43)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            var out = Bitmap(width: map.width * 2 + 6, height: map.height, fill: RGB(255, 0, 255))
            for y in 0..<map.height { for x in 0..<map.width {
                let k = y * map.width + x, p = d.bitmap[x, y], f = Int(graph.nearest[k])
                out[x, y] = p
                guard f > 0 else { out[map.width + 6 + x, y] = p; continue }
                let v = UInt32(g.groupOfFace[f - 1] + 1) &* 2654435761
                let q = RGB(UInt8(70 + v % 180), UInt8(70 + (v >> 8) % 180), UInt8(70 + (v >> 16) % 180))
                let dim = map.ink[k] ? 2 : 1
                if faces.labels[k] > 0, g.surfaceOfFace[f - 1] == nil, faces.faces[f - 1].color.luma >= InkMap.inkLuma { out[map.width + 6 + x, y] = RGB(255, 255, 255); continue }
                out[map.width + 6 + x, y] = RGB(q.r / UInt8(dim), q.g / UInt8(dim), q.b / UInt8(dim))
            } }
            let note = "p\(d.page) step \(d.step) \(d.bitmap.width)x\(d.bitmap.height)\(g.camera.mirrored ? " mirrored" : "") faces \(faces.faces.count) studs \(g.surfaces.map(\.studs).reduce(0, +)) groups \(g.count) \(ms) ms"
            lock.withLock { pictures[i] = out.cgImage(); notes[i] = note }
        }
        for page in pages {
            let mine = list.indices.filter { list[$0].page == page && list[$0].bitmap.width > 60 }
            let sheet = DebugSheet(cell: CGSize(width: 760, height: 380))
            for k in mine { print(notes[k]); sheet.add([.init(image: pictures[k], caption: notes[k])]) }
            sheet.write(to: folder.appendingPathComponent("groups_p\(page).png"), columnsOfRows: 2)
        }
    }
}

extension Diagnostics {
    /// Which pages count as building steps, and the drawings found on them.
    public static func rects(_ source: ManualSource, pages: [Int]) {
        let s = structure(source), list = s.drawings(source, pages: pages.isEmpty ? nil : pages)
        let numbers = s.steps.stepNumbers
        print("building pages \(s.steps.buildPages.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "none"), steps \(numbers.count) up to \(numbers.max() ?? 0), gaps \(zip(numbers, numbers.dropFirst()).filter { $1 != $0 + 1 }), drawings \(list.count)")
        let empty = numbers.filter { n in !list.contains { $0.step == n } }
        if pages.isEmpty { print("steps without a drawing: \(empty)") }
        for d in list where !pages.isEmpty {
            print(String(format: "p%d step %d.%d at %.0f,%.0f size %.0f×%.0f %@", d.page, d.step, d.part, d.rect.minX, d.rect.minY, d.rect.width, d.rect.height, d.isCallout ? "callout" : ""))
        }
    }
}

extension Diagnostics {
    /// Lists everything painted on a page, with how many pages show the same picture.
    public static func paint(_ source: ManualSource, pages: [Int]) {
        let s = structure(source)
        var seen: [String: Set<Int>] = [:]
        for page in s.pages.values { for i in page.images { seen[i.hash, default: []].insert(page.number) } }
        for n in pages { if let page = s.pages[n] {
            print("page \(n)")
            for i in page.images { print(String(format: "  image %d %d×%d px at %.0f,%.0f %.0f×%.0f clip %.0f,%.0f %.0f×%.0f on %d pages %@", i.order, i.pixelWidth, i.pixelHeight, i.rect.minX, i.rect.minY, i.rect.width, i.rect.height, i.clip.minX, i.clip.minY, i.clip.width, i.clip.height, seen[i.hash]!.count, i.isUpright ? "" : "turned")) }
            for v in page.shapes where v.bounds.width > 60 && v.bounds.height > 60 { print(String(format: "  %@ %d at %.0f,%.0f %.0f×%.0f elements %d color %@", "\(v.kind)", v.order, v.bounds.minX, v.bounds.minY, v.bounds.width, v.bounds.height, v.elementCount, v.color.map { String(format: "%.2f", $0) }.joined(separator: " "))) }
        } }
    }

    /// Runs the whole recognition and paints the result for some pages.
    public static func index(_ source: ManualSource, to folder: URL, pages shown: Set<Int>) {
        var clock = Date()
        func lap(_ name: String) { print("\(name): \(Int(Date().timeIntervalSince(clock) * 1000)) ms, memory \(memory()) MB"); clock = Date() }
        let s = structure(source)
        lap("structure")
        let list = drawings(s, source)
        lap("\(list.count) drawings read")
        let recognizer = Recognizer(s, library: library), pictures = recognizer.pictures
        lap("models")
        var kept: [(Drawing, IndexedDrawing)] = [], tally = StepTally(needs: s.needs), samples = Samples()
        try? recognizer.indexer().run(list) { report in
            let i = report.number, r = report.indexed
            tally.add(report)
            if shown.contains(r.drawing.page) { kept.append((list[i], r)) }
            samples.add(list[i], r)
        }
        samples.write(to: folder, s, pictures)
        lap("recognition")
        tally.report()

        let palette = [RGB(255, 70, 70), RGB(60, 190, 80), RGB(70, 110, 255), RGB(255, 200, 30), RGB(200, 80, 255), RGB(30, 220, 220), RGB(255, 140, 40), RGB(170, 255, 120), RGB(255, 120, 200), RGB(120, 160, 160), RGB(150, 90, 40), RGB(0, 130, 130)]
        for page in shown.sorted() {
            let sheet = DebugSheet(cell: CGSize(width: 700, height: 360))
            for (d, r) in kept where r.drawing.page == page {
                var shownEntries: [Int] = []
                var out = Bitmap(width: d.bitmap.width * 2 + 6, height: d.bitmap.height, fill: RGB(255, 0, 255))
                for y in 0..<d.bitmap.height { for x in 0..<d.bitmap.width {
                    let p = d.bitmap[x, y], v = Int(r.pieceOfPixel[y * d.bitmap.width + x])
                    out[x, y] = p
                    var q = p
                    if v >= 0 {
                        let piece = r.pieces[v], e = piece.candidates[0]
                        let k = shownEntries.firstIndex(of: e) ?? { shownEntries.append(e); return shownEntries.count - 1 }()
                        let t = palette[k % palette.count]
                        // Uncertain pieces are striped.
                        let on = piece.isCertain || (x + y) % 6 < 3
                        q = on ? RGB(UInt8((Int(p.r) + 2 * Int(t.r)) / 3), UInt8((Int(p.g) + 2 * Int(t.g)) / 3), UInt8((Int(p.b) + 2 * Int(t.b)) / 3)) : p
                    }
                    out[d.bitmap.width + 6 + x, y] = q
                } }
                sheet.add([.init(image: out.cgImage(), caption: "p\(page) step \(d.step).\(d.part) " + shownEntries.prefix(8).enumerated().map { "\(["red", "green", "blue", "yellow", "violet", "cyan", "orange", "lime"][$0.offset])=\(s.inventory[$0.element].elementID!)" }.joined(separator: " ")),
                           .init(image: legend(shownEntries.prefix(12).map { e in (palette[shownEntries.firstIndex(of: e)! % palette.count], pictures[e]) }), caption: "")])
            }
            sheet.write(to: folder.appendingPathComponent(String(format: "index_p%03d.png", page)))
        }
        lap("report")
    }

    private static func legend(_ items: [(RGB, PartPicture)]) -> CGImage? {
        var out = Bitmap(width: 520, height: 268, fill: RGB(136, 144, 147))
        for (k, item) in items.enumerated() {
            let x0 = (k % 4) * 130, y0 = (k / 4) * 90
            for y in 0..<12 { for x in 0..<126 { out[x0 + x, y0 + y] = item.0 } }
            let b = item.1.bitmap
            let f = min(1, min(126.0 / Double(b.width), 74.0 / Double(b.height)))
            let small = b.resized(width: max(1, Int(Double(b.width) * f)), height: max(1, Int(Double(b.height) * f)))
            for y in 0..<small.height { for x in 0..<small.width { out[x0 + x, y0 + 13 + y] = small[x, y] } }
        }
        return out.cgImage()
    }
}

extension Diagnostics {
    /// Memory in use right now, as Activity Monitor would show it.
    static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return ok == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : 0
    }
}

extension Diagnostics {
    /// Runs the real import and reports size, time, and a few names.
    public static func importManual(_ url: URL) throws {
        let start = Date()
        let index = try ManualImporter.run(url, library: library)
        let seconds = Date().timeIntervalSince(start)
        let file = ManualIndex.fileURL(for: url), size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        let opening = Date()
        guard let again = ManualIndex.load(for: url) else { print("the saved index could not be read back"); return }
        print(String(format: "imported in %.1f s, file %.1f MB, opens in %.0f ms, peak memory now %d MB", seconds, Double(size) / 1_048_576, Date().timeIntervalSince(opening) * 1000, memory()))
        print("elements \(again.elements.count), pages \(again.pages.count), spots \(again.pages.values.map(\.spots.count).reduce(0, +)), drawings \(again.pages.values.map(\.drawings.count).reduce(0, +)), same content \(again.pages.count == index.pages.count)")
        for e in again.elements { print("\(e.number)\t\(e.quantity)\t\(e.name)\t\(e.steps.prefix(6))") }
    }
}

extension Diagnostics {
    /// A page with every piece lit up the way the app does it: bright for certain ones, pale for the others.
    @MainActor public static func outlines(_ manual: URL, page number: Int, zoom: CGFloat, to file: URL) throws {
        guard let index = ManualIndex.load(for: manual), let document = CGPDFDocument(manual as CFURL), let page = document.page(at: number) else { return print("no index or page") }
        let box = page.getBoxRect(.cropBox), pointer = PiecePointer(index: index)
        guard let c = CGContext(data: nil, width: Int(box.width * zoom), height: Int(box.height * zoom), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        c.scaleBy(x: zoom, y: zoom)
        c.translateBy(x: -box.minX, y: -box.minY)
        c.drawPDFPage(page)
        var seen: Set<PiecePointer.Hit> = []
        for y in stride(from: box.minY, to: box.maxY, by: 2) { for x in stride(from: box.minX, to: box.maxX, by: 2) {
            guard let hit = pointer.hit(at: CGPoint(x: x, y: y), page: number, slack: 0), seen.insert(hit).inserted else { continue }
            let hue = CGFloat(seen.count * 7 % 24) / 24, path = pointer.outline(of: hit)
            func color(_ alpha: CGFloat) -> CGColor { NSColor(hue: hue, saturation: hit.isCertain ? 0.9 : 0.35, brightness: 1, alpha: alpha).cgColor }
            c.addPath(path); c.setFillColor(color(0.45)); c.fillPath(using: .evenOdd)
            c.addPath(path); c.setStrokeColor(color(1)); c.setLineWidth(0.8); c.strokePath()
        } }
        guard let image = c.makeImage(), let out = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
        print("page \(number): \(seen.count) pieces and parts")
    }
}

extension Diagnostics {
    /// Every part next to the solid body read from its picture.
    public static func solids(_ source: ManualSource, to url: URL) {
        let s = structure(source), start = Date(), recognizer = Recognizer(s, library: library), models = recognizer.models, pictures = recognizer.pictures
        print("models in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        let colors = [RGB(136, 144, 147), RGB(250, 220, 90), RGB(90, 150, 250), RGB(80, 200, 110), RGB(200, 90, 220), RGB(255, 255, 255), RGB(20, 20, 20)]
        let camera = Camera(scale: 2, mirrored: false)
        let order = models.indices.sorted { (models[$0].solid?.misfit ?? 2) < (models[$1].solid?.misfit ?? 2) }
        for part in 0..<2 {
            let sheet = DebugSheet(cell: CGSize(width: 118, height: 84))
            for i in part == 0 ? order.filter({ (models[$0].solid?.misfit ?? 2) > 0.022 }).prefix(84) : order.filter({ (models[$0].solid?.misfit ?? 2) > 0.022 }).dropFirst(84) {
                let m = models[i]
                let p = pictures[i]
                var note = "\(i) –", image: CGImage?
                if let b = m.solid {
                    let v = PartView(b, Projection(camera), mirrored: false)
                    var out = Bitmap(width: v.width, height: v.height, fill: colors[0])
                    for k in v.kinds.indices { out.pixels[k] = colors[Int(v.kinds[k])] }
                    image = out.cgImage()
                    note = String(format: "%d %.1f%% %@ %.0f×%.0f×%.1f s%d", i, b.misfit * 100, ["x", "y", "z"][b.axis] + (b.isBox ? "" : "*"), b.size.x, b.size.y, b.size.z, b.studs.count)
                }
                sheet.add([.init(image: p.bitmap.cgImage(), caption: note), .init(image: image, caption: "")])
            }
            sheet.write(to: url.deletingPathExtension().appendingPathExtension("\(part).png"), columnsOfRows: 7)
        }
        let named = DebugSheet(cell: CGSize(width: 200, height: 84))
        for i in models.indices { named.add([.init(image: pictures[i].bitmap.cgImage(), caption: "\(i) " + PartName.describe(models[i], color: pictures[i].mainColor))]) }
        named.write(to: url.deletingPathExtension().appendingPathExtension("names.png"), columnsOfRows: 9)
        // Boxes that do not carry a stud on every 8 mm square.
        let odd = DebugSheet(cell: CGSize(width: 118, height: 84))
        var full = 0, bare = 0
        for (i, m) in models.enumerated() {
            guard let b = m.solid, b.isBox, b.misfit < 0.05 else { continue }
            let squares = Int((b.size.x / 8).rounded()) * Int((b.size.y / 8).rounded()), up = b.studs.filter { $0.axis == 2 }.count
            if up == squares { full += 1; continue }
            if up == 0 { bare += 1; continue }
            let v = PartView(b, Projection(camera), mirrored: false)
            var out = Bitmap(width: v.width, height: v.height, fill: colors[0])
            for k in v.kinds.indices { out.pixels[k] = colors[Int(v.kinds[k])] }
            odd.add([.init(image: pictures[i].bitmap.cgImage(), caption: "\(i) \(up) of \(squares)"), .init(image: out.cgImage(), caption: "")])
        }
        odd.write(to: url.deletingPathExtension().appendingPathExtension("studs.png"), columnsOfRows: 6)
        print("boxes with a stud on every square: \(full), without any: \(bare)")
        // Straight parts are whole multiples of 8 mm long and wide.
        var over: [[Float]] = [[], [], []]
        for case let b? in models.map(\.solid) where b.isBox && b.misfit < 0.02 { for k in 0..<2 where b.size[k] > 7 { over[b.axis == k ? 2 : k].append(b.size[k] - (b.size[k] / 8).rounded() * 8) } }
        for (k, name) in ["x", "y", "pushed length"].enumerated() { let v = over[k].sorted(); if !v.isEmpty { print(String(format: "%@: %d sizes, off by %.2f (from %.2f to %.2f)", name, v.count, v[v.count / 2], v[v.count / 10], v[v.count * 9 / 10])) } }
        let heights = models.compactMap(\.solid).filter { $0.isBox && $0.misfit < 0.02 && $0.studs.isEmpty }.map { $0.size.z }.sorted()
        print("heights of flat boxes:", heights.map { String(format: "%.1f", $0) }.joined(separator: " "))
        let misfits = models.compactMap { $0.solid?.misfit }.sorted()
        print("bodies \(misfits.count) of \(models.count); misfit below 3 %: \(misfits.filter { $0 < 0.03 }.count), below 6 %: \(misfits.filter { $0 < 0.06 }.count), below 10 %: \(misfits.filter { $0 < 0.1 }.count)")
    }
}

extension Diagnostics {
    private static func size(_ m: PartModel) -> String { m.solid.map { String(format: "[%.0f×%.0f×%.1f s%d%@]", $0.size.x, $0.size.y, $0.size.z, $0.studs.count, $0.misfit < 0.05 ? "" : "?") } ?? "[?]" }

    /// Paints a scene, what each part explains in it, and prints the best placements of every part.
    private static func show(_ scene: Scene, _ wanted: [SceneSolver.Wanted], _ solver: SceneSolver, _ store: StencilStore, _ models: [PartModel], truth: [Int: Int], name: String, to folder: URL) {
        let palette = [RGB(255, 70, 70), RGB(60, 190, 80), RGB(70, 110, 255), RGB(255, 200, 30), RGB(200, 80, 255), RGB(30, 220, 220), RGB(255, 140, 40), RGB(170, 255, 120), RGB(255, 120, 200), RGB(120, 160, 160), RGB(150, 90, 40), RGB(0, 130, 130)]
        func base() -> Bitmap {
            var b = Bitmap(width: scene.width, height: scene.height, fill: RGB(255, 255, 255))
            for i in b.pixels.indices {
                let v = scene.pixels[i]
                switch v >> 10 & 7 {
                case Scene.What.paper: break
                case Scene.What.overlay: b.pixels[i] = RGB(255, 180, 180)
                case Scene.What.covered: b.pixels[i] = RGB(200, 200, 200)
                case Scene.What.ink: b.pixels[i] = RGB(0, 0, 0)
                case Scene.What.cap: b.pixels[i] = RGB(255, 255, 0)
                default: let g = scene.faces[Int(v >> 13)].group; let q = palette[g % palette.count]; b.pixels[i] = RGB(q.r / 2 + 100, q.g / 2 + 100, q.b / 2 + 100)
                }
            }
            return b
        }
        let sheet = DebugSheet(cell: CGSize(width: 420, height: 330))
        sheet.add([.init(image: base().cgImage(), caption: "groups, \(scene.mirrored ? "mirrored" : "standard")")])
        for (k, w) in wanted.enumerated() { print("part \(k): \(w.quantity)× \(w.entry) \(size(models[w.entry])) body \(models[w.entry].solid.map { String(format: "%.0f×%.0f×%.1f s%d misfit %.1f%%", $0.size.x, $0.size.y, $0.size.z, $0.studs.count, $0.misfit * 100) } ?? "none") views \(store.stencils(of: w.entry, mirrored: scene.mirrored, zoom: scene.zoom).count) light \(Int(models[w.entry].light))") }
        for a in scene.anchors.prefix(8) { let f = scene.faces.first { $0.group == a.group }!; print("group \(a.group): area \(Int(a.area)) box \(a.bounds.x),\(a.bounds.y) \(a.bounds.width)×\(a.bounds.height) truth \(truth[f.face] ?? -1) sides \(a.sides.map { "\($0.kind):\($0.box.width)×\($0.box.height)" })") }
        let all = solver.placements(scene, wanted, at: scene.anchors)
        for o in all.sorted(by: { ($0.faces[0], -$0.score) < ($1.faces[0], -$1.score) }).prefix(60) {
            print(String(format: "  part %d view %d at %d,%d score %.1f visible %.2f faces %d area %.0f first group %d", o.part, o.view, o.x, o.y, o.score, o.visible, o.faces.count, o.faces.reduce(Float(0)) { $0 + scene.faces[$1].area }, scene.faces[o.faces[0]].group))
        }
        for k in wanted.indices { for o in all.filter({ $0.part == k && (truth.isEmpty || truth[scene.faces[$0.faces[0]].face] == wanted[k].entry) }).sorted(by: { $0.score > $1.score }).prefix(truth.isEmpty ? 4 : 2) {
            var b = base()
            let t = store.stencils(of: wanted[k].entry, mirrored: scene.mirrored, zoom: scene.zoom)[o.view]
            for y in 0..<t.height { for x in 0..<t.width where t.reach[y * t.width + x] {
                let edge = x == 0 || y == 0 || x == t.width - 1 || y == t.height - 1 || !t.reach[y * t.width + x - 1] || !t.reach[y * t.width + x + 1] || !t.reach[(y - 1) * t.width + x] || !t.reach[(y + 1) * t.width + x]
                let i = x + o.x, j = y + o.y
                if edge, i >= 0, j >= 0, i < b.width, j < b.height { b[i, j] = RGB(255, 0, 0) }
            } }
            for p in t.samples { let i = Int(p.x) + o.x, j = Int(p.y) + o.y; if i >= 0, j >= 0, i < b.width, j < b.height { b[i, j] = [RGB(0, 0, 0), RGB(255, 255, 255), RGB(0, 0, 255), RGB(0, 90, 0), RGB(255, 0, 255), RGB(255, 100, 0), RGB(90, 40, 0)][Int(p.kind)] } }
            sheet.add([.init(image: b.cgImage(), caption: String(format: "part %d view %d score %.1f vis %.2f", k, o.view, o.score, o.visible))])
        } }
        sheet.write(to: folder.appendingPathComponent("scene_\(name).png"), columnsOfRows: 4)
        for p in solver.solve(scene, parts: wanted) where p.area > 60 { print("piece area \(Int(p.area)) \(p.isExplained ? "explained" : "free") truth \(truth[p.faces[0]] ?? -1): " + p.ranking.prefix(4).map { "\(wanted[$0.part].entry) −\(String(format: "%.1f", $0.loss))" }.joined(separator: ", ")) }
    }

    /// Parts with the same outline in the parts box have the same shape, whatever their colour.
    static func isAlike(_ a: PartPicture, _ b: PartPicture) -> Bool {
        let w = a.bitmap.width, h = a.bitmap.height, v = b.bitmap.width, u = b.bitmap.height
        guard abs(w - v) <= 3 + w / 40, abs(h - u) <= 3 + h / 40 else { return false }
        var best: Float = 0
        for dy in -2...2 { for dx in -2...2 {
            var both = 0, any = 0
            for y in 0..<max(h, u) { for x in 0..<max(w, v) {
                let p = x < w && y < h && a.mask[y * w + x], i = x + dx, j = y + dy, q = i >= 0 && j >= 0 && i < v && j < u && b.mask[j * v + i]
                if p || q { any += 1; if p && q { both += 1 } }
            } }
            best = max(best, Float(both) / Float(max(1, any)))
        } }
        return best > 0.955
    }

    /// Hides the colours: where colour alone tells which part is which, shape and quantity must find the same answer.
    public static func blind(_ source: ManualSource, examples: Int, only: String? = nil, folder: URL? = nil) {
        let s = structure(source), recognizer = Recognizer(s, library: library), models = recognizer.models, pictures = recognizer.pictures, needs = s.needs, chooser = recognizer.chooser, solver = recognizer.solver
        struct Case: Sendable { var scene: Scene, wanted: [SceneSolver.Wanted], truth: [Int: Int], note: String }
        var cases: [Case] = []
        try? recognizer.indexer().run(drawings(s, source)) { report in
            let r = report.indexed, a = report.analysis
            guard let wanted = needs[r.drawing.step], wanted.count > 1 else { return }
            // Start again from the faces as grouped at first, not from what colour has found out since.
            let facts = PieceFacts.collect(a.faces, a.groups.groupOfFace, count: a.groups.count, isNew: [Bool](repeating: false, count: a.faces.faces.count))
            var newArea = [Int](repeating: 0, count: a.groups.count), all = newArea
            for (i, f) in a.graph.nearest.enumerated() where f > 0 { let g = a.groups.groupOfFace[Int(f) - 1]; all[g] += 1; if r.pieceOfPixel[i] >= 0, r.pieces[Int(r.pieceOfPixel[i])].isNew { newArea[g] += 1 } }
            var truth: [Int: Int] = [:]
            let isNew = facts.indices.map { newArea[$0] * 2 > all[$0] && facts[$0].area > 20 }
            var (candidates, lights, tints) = chooser.colors(a, facts, entries: wanted.map(\.entry)) { isNew[$0] }
            for g in facts.indices {
                // Pieces with look-alikes in the same colour stay out of the test, but still cover others.
                guard candidates[g].count == 1 else { candidates[g] = []; continue }
                truth.merge(a.groups.groupOfFace.indices.filter { a.groups.groupOfFace[$0] == g }.map { ($0, wanted[candidates[g][0]].entry) }) { $1 }
                candidates[g] = Array(wanted.indices)
            }
            guard !truth.isEmpty else { return }
            cases.append(Case(scene: Scene(a, candidates: candidates, lights: lights, tints: tints, partCount: wanted.count, scale: View.drawingScale, zoom: report.earlier.zoom), wanted: wanted.map { .init(entry: $0.entry, quantity: $0.quantity) }, truth: truth, note: "p\(r.drawing.page) step \(r.drawing.step).\(r.drawing.part)"))
        }
        if let only {
            for c in cases where only.split(separator: ",").contains(where: { c.note == $0 }) {
                print("==== \(c.note)")
                show(c.scene, c.wanted, solver, solver.store, models, truth: c.truth, name: c.note.replacingOccurrences(of: " ", with: "_"), to: folder!) }
            return
        }
        let list = cases, start = Date()
        let solved = Parallel.map(list.count) { solver.solve(list[$0].scene, parts: list[$0].wanted) }
        print("\(list.count) drawings solved in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        var rows: [Row] = []
        typealias Row = (right: Bool, margin: Float, area: Float, explained: Bool, fit: Float, text: String)
        for (c, pieces) in zip(list, solved) { for p in pieces where p.area >= 60 {
            guard let main = p.faces.first, let truth = c.truth[main], let first = p.ranking.first else { continue }
            // Parts of the same shape in different colours cannot be told apart here.
            let same = p.ranking.filter { r in c.wanted[r.part].entry == truth || isAlike(pictures[c.wanted[r.part].entry], pictures[truth]) }
            let margin = p.ranking.dropFirst().first { q in !(same.contains { $0.part == q.part } && same.contains { $0.part == first.part }) }?.loss ?? 99
            let right = same.contains { $0.part == first.part }
            rows.append((right, margin, p.area, p.isExplained, p.fit, "ROW \(right ? 1 : 0) \(min(99, margin)) \(p.area) \(p.isExplained ? p.fit : -99) \(p.ranking.dropFirst().filter { !solver.isKnown[c.wanted[$0.part].entry] }.map(\.loss).min() ?? 99) \(solver.isKnown[c.wanted[first.part].entry] ? 1 : 0) \(p.ranking.count) | \(c.note) truth \(truth)\(size(models[truth])) said \(c.wanted[first.part].entry)\(size(models[c.wanted[first.part].entry])) margin \(String(format: "%.1f", margin)) area \(Int(p.area)) \(p.isExplained ? String(format: "fit %.1f", p.fit) : "free") of \(c.wanted.count)"))
        } }
        func report(_ name: String, _ r: [Row]) {
            guard !r.isEmpty else { return }
            let line = [Float(0), 1, 2, 3, 4].map { t in let sure = r.filter { $0.margin >= t }; return String(format: "≥%.0f: %.0f%% sure, %.1f%% right", t, 100 * Double(sure.count) / Double(r.count), 100 * Double(sure.filter(\.right).count) / Double(max(1, sure.count))) }
            print("\(name) (\(r.count)): " + line.joined(separator: " | "))
        }
        report("all", rows)
        report("explained", rows.filter(\.explained)); report("free", rows.filter { !$0.explained })
        for (a, b) in [(Float(-1), Float(1)), (-2, -1), (-3, -2), (-5, -3), (-99, -5)] { report("explained, fit \(Int(a)) to \(Int(b))", rows.filter { $0.explained && $0.fit >= a && $0.fit < b }) }
        for (a, b) in [(Float(60), Float(200)), (200, 600), (600, 2000), (2000, 1e9)] { report("explained, fit above -2.5, area \(Int(a))+", rows.filter { $0.explained && $0.fit > -2.5 && $0.area >= a && $0.area < b }) }
        for (a, b) in [(Float(60), Float(200)), (200, 600), (600, 2000), (2000, 1e9)] { report("area \(Int(a))+", rows.filter { $0.area >= a && $0.area < b }) }
        if ProcessInfo.processInfo.environment["ROWS"] != nil { for r in rows { print(r.text) } }
        let wrong = rows.filter { !$0.right }.sorted { min($0.margin, 9) * $0.area > min($1.margin, 9) * $1.area }
        for w in wrong.prefix(examples) { print("  ", w.text) }
    }
}

private struct Samples {
    private struct Item { var crop: Bitmap, marked: Bitmap, caption: String, candidates: [Int] }
    private var lists: [String: (seen: Int, items: [Item])] = [:]
    private var known = Set<Int>()
    private var random: UInt64 = 88172645463325252

    mutating func add(_ d: Drawing, _ r: IndexedDrawing) {
        let sizes = r.areas
        for (k, p) in r.pieces.enumerated() {
            guard sizes[k] >= 100, known.insert(p.origin).inserted else { continue }
            let name = "\(p.basis)_\(p.isCertain ? "certain" : "unsure")"
            random ^= random << 13; random ^= random >> 7; random ^= random << 17
            let seen = (lists[name]?.seen ?? 0) + 1, slot = seen <= 60 ? seen - 1 : Int(random % UInt64(seen))
            lists[name, default: (0, [])].seen = seen
            guard slot < 60 else { continue }
            let w = d.bitmap.width, h = d.bitmap.height
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            for y in 0..<h { for x in 0..<w where Int(r.pieceOfPixel[y * w + x]) == k { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            x0 = max(0, x0 - 22); y0 = max(0, y0 - 22); x1 = min(w - 1, x1 + 22); y1 = min(h - 1, y1 + 22)
            var crop = Bitmap(width: x1 - x0 + 1, height: y1 - y0 + 1, fill: d.background), marked = crop
            for y in y0...y1 { for x in x0...x1 {
                let q = d.bitmap[x, y], isMine = Int(r.pieceOfPixel[y * w + x]) == k
                crop[x - x0, y - y0] = q
                let isEdge = isMine && [(1, 0), (-1, 0), (0, 1), (0, -1)].contains { dx, dy in let a = x + dx, b = y + dy; return a < 0 || b < 0 || a >= w || b >= h || Int(r.pieceOfPixel[b * w + a]) != k }
                marked[x - x0, y - y0] = isEdge ? RGB(255, 0, 255) : isMine ? RGB(UInt8((Int(q.r) + 255) / 2), q.g, UInt8((Int(q.b) + 255) / 2)) : q
            } }
            let item = Item(crop: crop, marked: marked, caption: "p\(d.page) s\(d.step).\(d.part) \(sizes[k])", candidates: p.candidates)
            if slot < lists[name]!.items.count { lists[name]!.items[slot] = item } else { lists[name]!.items.append(item) }
        }
    }

    func write(to folder: URL, _ s: ManualStructure, _ pictures: [PartPicture]) {
        for (name, list) in lists {
            print("look_\(name): \(list.items.count) of \(list.seen)")
            let isCertain = name.hasSuffix("certain"), sheet = DebugSheet(cell: CGSize(width: isCertain ? 150 : 120, height: 116))
            for i in list.items {
                sheet.add([.init(image: i.crop.cgImage(), caption: i.caption), .init(image: i.marked.cgImage(), caption: "")] + (0..<(isCertain ? 1 : 4)).map { k in
                    k < i.candidates.count ? .init(image: pictures[i.candidates[k]].bitmap.cgImage(), caption: s.inventory[i.candidates[k]].elementID ?? "") : .init(image: nil, caption: "")
                })
            }
            sheet.write(to: folder.appendingPathComponent("look_\(name).png"), columnsOfRows: isCertain ? 4 : 3)
        }
    }
}

extension Diagnostics {
    /// Compares what the parts box of every step asks for with the pieces found in the drawings of that step.
    public static func steps(_ source: ManualSource, examples: Int) {
        let s = structure(source), recognizer = Recognizer(s, library: library), start = Date()
        var tally = StepTally(needs: s.needs)
        var reports: [DrawingReport] = []
        try? recognizer.indexer().run(drawings(s, source)) { tally.add($0); if examples > 0 { reports.append($0) } }
        print(String(format: "%.1f s", Date().timeIntervalSince(start)))
        gaps(reports, needs: s.needs, models: recognizer.models, limit: examples)
        tally.report(examples: examples) { "\(PartName.describe(recognizer.models[$0], color: recognizer.pictures[$0].mainColor)) #\($0)" }
    }
}

extension IndexedDrawing {
    /// Pixels of every piece.
    var areas: [Int] {
        var out = [Int](repeating: 0, count: pieces.count)
        for v in pieceOfPixel where v >= 0 { out[Int(v)] += 1 }
        return out
    }
}

/// How well the pieces found in the drawings add up to the parts boxes.
private struct StepTally {
    let needs: [Int: [(entry: Int, quantity: Int)]]
    /// Most pieces of each part that one drawing of a step shows.
    private var most: [Int: [Int: Int]] = [:], pages: [Int: Int] = [:]
    private var pieces = 0, certain = 0, area = 0, certainArea = 0, newArea = 0, basis: [Basis: Int] = [:]

    init(needs: [Int: [(entry: Int, quantity: Int)]]) { self.needs = needs }

    mutating func add(_ report: DrawingReport) {
        let r = report.indexed, sizes = r.areas, step = r.drawing.step
        pages[step] = pages[step] ?? r.drawing.page
        newArea += Int(report.facts.reduce(0) { $0 + ($1.isNew ? $1.area : 0) })
        var count: [Int: Int] = [:]
        // Slivers are pieces of pieces.
        for (k, p) in r.pieces.enumerated() where sizes[k] >= 40 {
            pieces += 1; area += sizes[k]; count[p.candidates[0], default: 0] += 1; basis[p.basis, default: 0] += sizes[k]
            if p.isCertain { certain += 1; certainArea += sizes[k] }
        }
        most[step, default: [:]].merge(count) { max($0, $1) }
    }

    func report(examples: Int = 0, name: (Int) -> String = { "#\($0)" }) {
        var wanted = 0, found = 0, surplus = 0, exact = 0, rows: [(off: Int, text: String)] = []
        for (step, list) in needs { if let page = pages[step] {
            var off = 0, note: [String] = []
            for n in list {
                let have = most[step]?[n.entry] ?? 0
                wanted += n.quantity; found += min(have, n.quantity); surplus += max(0, have - n.quantity)
                if have != n.quantity { off += abs(have - n.quantity); note.append("\(name(n.entry)) \(have) of \(n.quantity)") }
            }
            if off == 0 { exact += 1 } else { rows.append((off, "p\(page) step \(step): " + note.joined(separator: ", "))) }
        } }
        func share(_ a: Int, _ b: Int) -> String { String(format: "%.1f %%", 100 * Double(a) / Double(max(1, b))) }
        print("parts boxes ask for \(wanted) pieces; found \(found) (\(share(found, wanted))), too many \(surplus); steps that add up \(exact) of \(exact + rows.count)")
        print("pieces in drawings \(pieces), certain \(share(certain, pieces)), by area \(share(certainArea, area)); basis by area " + [Basis.color, .outline, .leftover].map { "\($0) \(share(basis[$0] ?? 0, area))" }.joined(separator: ", "))
        print("area of these pieces against newly added area: \(area / 1000)k of \(newArea / 1000)k pixels")
        for r in rows.sorted(by: { ($0.off, $1.text) > ($1.off, $0.text) }).prefix(examples) { print("  ", r.text) }
    }
}

extension Diagnostics {
    /// Shows what the solver sees in single drawings, given like "104.126.3" for page, step and part, and what it makes of them.
    public static func scene(_ source: ManualSource, to folder: URL, only: Set<String>) {
        let s = structure(source), recognizer = Recognizer(s, library: library), store = recognizer.solver.store
        struct Case: @unchecked Sendable { let name: String, scene: Scene, wanted: [SceneSolver.Wanted] }
        nonisolated(unsafe) var cases: [Case] = []
        let lock = NSLock()
        DrawingIndexer.probe = { d, scene, wanted in
            let name = "\(d.page).\(d.step).\(d.part)"
            if only.contains(name) { lock.withLock { cases.append(Case(name: name, scene: scene, wanted: wanted)) } }
        }
        let pages = Set(only.compactMap { $0.split(separator: ".").first.flatMap { Int($0) } }), first = (pages.min() ?? 1) - 3, last = pages.max() ?? 1
        try? recognizer.indexer().run(s.drawings(source).filter { $0.page >= first && $0.page <= last }) { _ in }
        for c in cases.sorted(by: { $0.name < $1.name }) { print("==== \(c.name)"); show(c.scene, c.wanted, recognizer.solver, store, recognizer.models, truth: [:], name: c.name, to: folder) }
    }
}

extension Diagnostics {
    /// For steps that lack pieces: what every drawing of the step offers.
    static func gaps(_ reports: [DrawingReport], needs: [Int: [(entry: Int, quantity: Int)]], models: [PartModel], limit: Int) {
        let steps = Dictionary(grouping: reports) { $0.indexed.drawing.step }
        var shown = 0
        for (step, list) in steps.sorted(by: { $0.key < $1.key }) {
            guard let need = needs[step], shown < limit else { continue }
            var most: [Int: Int] = [:]
            for r in list { var c: [Int: Int] = [:]; for (k, p) in r.indexed.pieces.enumerated() where r.indexed.areas[k] >= 40 { c[p.candidates[0], default: 0] += 1 }; most.merge(c) { max($0, $1) } }
            let missing = need.filter { (most[$0.entry] ?? 0) < $0.quantity }
            guard !missing.isEmpty else { continue }
            shown += 1
            print("page \(list[0].indexed.drawing.page) step \(step) needs " + need.map { "\($0.quantity)×\($0.entry)[\(models[$0.entry].light)]" }.joined(separator: " ") + " | missing " + missing.map { "\($0.quantity - (most[$0.entry] ?? 0))×\($0.entry)" }.joined(separator: " "))
            for r in list {
                let new = r.facts.filter(\.isNew), old = r.facts.filter { !$0.isNew }
                func total(_ f: [PieceFacts]) -> Int { Int(f.reduce(0) { $0 + $1.area }) }
                print("    part \(r.indexed.drawing.part) \(r.indexed.drawing.width)×\(r.indexed.drawing.height) base \(r.hasBase) outline \(r.analysis.map.hasOutline) new \(new.count) groups \(total(new)) px, old \(old.count) groups \(total(old)) px; found " + r.indexed.pieces.enumerated().map { "\($1.candidates[0])\($1.isCertain ? "" : "?")(\(r.indexed.areas[$0]))" }.joined(separator: " "))
            }
        }
    }
}

extension Diagnostics {
    /// How strong the perspective of every drawing is, worked out from its lines.
    public static func cameras(_ source: ManualSource) {
        let s = structure(source), list = drawings(s, source), start = Date()
        struct Row: Sendable { var text = "", nearness: Float = 0, flat: Float = 0, own: Float = 0, center = SIMD2<Float>.zero, size = 0, lines = 0 }
        let rows: [Row] = Parallel.map(list.count) { i in
            let d = list[i], a = DrawingAnalysis(d, scale: View.drawingScale), lines = LineMap(d.bitmap, overlay: a.map.overlay), middle = SIMD2(Float(d.bitmap.width), Float(d.bitmap.height)) / 2
            let c = DrawingCamera(drawing: a.groups.camera.mirrored, lines: lines)
            return Row(text: "p\(d.page) step \(d.step).\(d.part) \(d.bitmap.width)×\(d.bitmap.height)\(a.groups.camera.mirrored ? " mirrored" : "")", nearness: c.nearness * 1000, own: c.agreement, center: c.center - middle, size: d.bitmap.width * d.bitmap.height, lines: lines.points.count)
        }
        print("\(list.count) drawings in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        // Angles between the lines and the axes in the middle of every drawing.
        let angles: [[Float?]] = Parallel.map(list.count) { i in
            let d = list[i], a = DrawingAnalysis(d, scale: View.drawingScale), lines = LineMap(d.bitmap, overlay: a.map.overlay), middle = SIMD2(Float(d.bitmap.width), Float(d.bitmap.height)) / 2
            let c = DrawingCamera(drawing: a.groups.camera.mirrored, center: middle)
            return (0..<3).map { v in
                var hits: [Float] = []
                for p in lines.points where !p.isOverlay && simd_distance(p.at, middle) < 160 {
                    let g = c.axes[v], sine = (g.x * p.along.y - g.y * p.along.x) / simd_length(g) * (simd_dot(g, p.along) < 0 ? -1 : 1)
                    if abs(sine) < 0.09 { hits.append(asin(sine) * 180 / .pi * (a.groups.camera.mirrored ? -1 : 1)) }
                }
                guard hits.count > 60 else { return nil }
                // The densest half degree.
                hits.sort()
                var best = (0, Float(0)), lo = 0
                for hi in hits.indices { while hits[hi] - hits[lo] > 0.6 { lo += 1 }; if hi - lo > best.0 { best = (hi - lo, hits[(hi + lo) / 2]) } }
                return best.0 * 6 > hits.count ? best.1 : nil
            }
        }
        for (name, some) in [("large", list.indices.filter { rows[$0].size > 250_000 }), ("medium", list.indices.filter { rows[$0].size > 60_000 && rows[$0].size <= 250_000 }), ("small", list.indices.filter { rows[$0].size <= 60_000 })] {
            for mirrored in [false, true] { for v in 0..<3 {
                let all = some.filter { rows[$0].text.contains("mirrored") == mirrored }.compactMap { angles[$0][v] }.sorted()
                if all.count > 5 { print(name, mirrored ? "mirrored" : "standard", "abc".map(String.init)[v], all.count, String(format: "%.2f %.2f %.2f %.2f %.2f", all[all.count / 10], all[all.count / 4], all[all.count / 2], all[all.count * 3 / 4], all[all.count * 9 / 10])) }
            } }
        }
        for r in rows { print(r.text, String(format: "nearness %.3f center off %.0f,%.0f agreement %.2f lines %d", r.nearness, r.center.x, r.center.y, r.own, r.lines)) }
        for (name, some) in [("large", rows.filter { $0.size > 250_000 }), ("medium", rows.filter { $0.size > 60_000 && $0.size <= 250_000 }), ("small", rows.filter { $0.size <= 60_000 })] where !some.isEmpty {
            let near = some.map(\.nearness).filter { $0 > 0 }.sorted(), agree = some.map(\.own).sorted()
            print("\(name): \(some.count) drawings, with perspective \(near.count), nearness", near.isEmpty ? "" : String(format: "%.3f %.3f %.3f %.3f %.3f", near[near.count / 10], near[near.count / 4], near[near.count / 2], near[near.count * 3 / 4], near[near.count * 9 / 10]), String(format: "agreement %.2f %.2f %.2f", agree[agree.count / 10], agree[agree.count / 2], agree[agree.count * 9 / 10]))
        }
    }
}

extension Diagnostics {
    /// Lays every part over its own picture and tells which of its lines are drawn there.
    public static func lines(_ source: ManualSource) {
        let s = structure(source), recognizer = Recognizer(s, library: library), pictures = recognizer.pictures, start = Date()
        let store = SightStore(recognizer.models.map(\.mesh)), k = Recognizer.pictureResolution
        struct Row: Sendable { var text = "", share: Float = 0, off: Float = 0, stray: Float = 0 }
        let rows: [Row?] = Parallel.map(pictures.count) { i in
            let p = pictures[i], map = LineMap(p.bitmap, overlay: [Bool](repeating: false, count: p.bitmap.pixels.count)), sights = store.sights(of: i, mirrored: false)
            guard !sights.isEmpty else { return nil }
            let camera = DrawingCamera(Camera(scale: k, mirrored: false), center: .zero), middle = SIMD2(Float(p.bitmap.width), Float(p.bitmap.height)) / 2
            var best = Row(share: -1)
            for (n, sight) in sights.enumerated() {
                // The picture fits tightly around the part, which tells where it lies.
                var low = SIMD2<Float>(repeating: .infinity), high = -low
                for x in sight.samples { let q = camera.axes * x.at; low = simd_min(low, q); high = simd_max(high, q) }
                let size = high - low
                guard abs(size.x - Float(p.bitmap.width)) < 9, abs(size.y - Float(p.bitmap.height)) < 9 else { continue }
                var at = middle - (low + high) / 2, zoom: Float = 1
                var hits = 0, off: Float = 0
                for round in 0..<5 {
                    var m = simd_float3x3(diagonal: SIMD3(repeating: 1e-3)), r = SIMD3<Float>.zero
                    hits = 0; off = 0
                    for x in sight.samples {
                        let u = camera.axes * x.at, q = at + u * zoom, v = simd_normalize(camera.axes * x.along)
                        guard let o = map.offset(from: q, along: v, reach: round == 0 ? 5 : round < 3 ? 3 : 2.2) else { continue }
                        let left = SIMD2(-v.y, v.x), row = SIMD3(left.x, left.y, simd_dot(left, u))
                        m += simd_float3x3(row * row.x, row * row.y, row * row.z); r += row * o
                        hits += 1; off += o * o
                    }
                    let step = m.inverse * r
                    if hits > 10 { at += SIMD2(step.x, step.y); zoom += step.z }
                }
                let share = Float(hits) / Float(sight.samples.count)
                guard share > best.share else { continue }
                // Lines of the picture that the part does not have.
                var isKnown = [Bool](repeating: false, count: map.width * map.height)
                for x in sight.samples { let q = at + camera.axes * x.at * zoom, cx = Int(q.x), cy = Int(q.y); for yy in cy - 3...cy + 3 { for xx in cx - 3...cx + 3 where xx >= 0 && yy >= 0 && xx < map.width && yy < map.height { isKnown[yy * map.width + xx] = true } } }
                let stray = map.points.count { !isKnown[Int($0.at.y) * map.width + Int($0.at.x)] }
                best = Row(text: "\(i) \(recognizer.models[i].name ?? "?") view \(n) of \(sights.count) zoom \(String(format: "%.3f", zoom)) samples \(sight.samples.count)", share: share, off: (off / Float(max(1, hits))).squareRoot(), stray: Float(stray) / Float(max(1, map.points.count)))
            }
            return best
        }
        let known = rows.compactMap { $0 }, good = known.filter { $0.share >= 0 }.sorted { $0.share < $1.share }
        print("views and fits in \(Int(Date().timeIntervalSince(start) * 1000)) ms; \(known.count) parts with a shape, \(known.count - good.count) without a view of the right size")
        func q(_ v: [Float]) -> String { let a = v.sorted(); return a.isEmpty ? "-" : [0.05, 0.1, 0.25, 0.5, 0.75, 0.9].map { String(format: "%.2f", a[min(a.count - 1, Int(Double(a.count) * $0))]) }.joined(separator: " ") }
        print("share of the part's lines that are drawn:", q(good.map(\.share))); print("pixels off (300 dpi):", q(good.map(\.off))); print("drawn lines that the part does not have:", q(good.map(\.stray)))
        for r in good.prefix(24) { print(String(format: "  %.2f off %.2f stray %.2f ", r.share, r.off, r.stray) + r.text) }
    }
}

extension Diagnostics {
    /// For every drawing, what the exact shapes explain: best poses of the step's parts, with the colour areas that they share with something else.
    public static func poses(_ source: ManualSource, only: Set<String>) {
        let s = structure(source), recognizer = Recognizer(s, library: library), models = recognizer.models
        let lock = NSLock()
        nonisolated(unsafe) var rows: [(String, [Float])] = [], zooms: [Float] = [], shares: [Float] = [], loose: [String: Int] = [:]
        DrawingIndexer.probe = { d, scene, wanted in
            guard only.isEmpty || only.contains("\(d.step)") || only.contains("\(d.page).\(d.step).\(d.part)") else { return }
            let solver = recognizer.solver, options = solver.exact(scene, wanted), pieces = solver.solve(scene, parts: wanted)
            var out = "p\(d.page) step \(d.step).\(d.part) \(scene.width)×\(scene.height)\(scene.mirrored ? " mirrored" : "") zoom \(String(format: "%.2f", scene.zoom)) near \(String(format: "%.2f", scene.plate.camera.nearness * 1000)), new faces \(scene.faces.count)\n", numbers: [Float] = []
            for (p, w) in wanted.enumerated() {
                let mine = options.filter { $0.part == p }.sorted { $0.score > $1.score }
                out += "   \(w.quantity)× #\(w.entry) \(models[w.entry].name ?? "?")\n"
                for (k, o) in mine.prefix(only.isEmpty ? 1 : 5).enumerated() {
                    // How much of the outline's inside lies in areas that go on outside.
                    let t = o.pose!.stencil
                    var inside: [Int: Int] = [:], total = 0
                    for y in 0..<t.height { for x in 0..<t.width where t.room[y * t.width + x] > 0 {
                        let X = x + o.x, Y = y + o.y
                        guard X >= 0, Y >= 0, X < scene.width, Y < scene.height else { continue }
                        total += 1
                        let v = scene.pixels[Y * scene.width + X]
                        if v >> 10 & 7 >= Scene.What.small { inside[Int(v >> 13), default: 0] += 1 }
                    } }
                    let split = inside.filter { !o.faces.contains($0.key) && scene.fitting[$0.key][p] }.reduce(0) { $0 + $1.value }
                    out += String(format: "      %5.1f share %.2f off %.2f visible %.2f split %.2f zoom %.3f", o.score, o.pose!.fit.share, o.pose!.fit.off, o.visible, Float(split) / Float(max(1, total)), o.pose!.fit.zoom) + " view \(o.view) at \(Int(o.pose!.fit.at.x)),\(Int(o.pose!.fit.at.y)) faces \(o.faces.count)\n"
                    if k == 0 { numbers.append(Float(split) / Float(max(1, total))) }
                }
            }
            if !only.isEmpty {
                out += "   faces " + scene.faces.enumerated().map { "\($0):\(Int($1.area))@\($1.bounds.x),\($1.bounds.y)+\($1.bounds.width)x\($1.bounds.height)g\($1.group)t\(scene.tint[$0])o\(scene.area[$0])" }.joined(separator: " ") + "\n"
                for (p, _) in wanted.enumerated() { for o in options.filter({ $0.part == p }).sorted(by: { $0.score > $1.score }).prefix(8) { out += String(format: "   part %d %.1f at %d,%d", p, o.score, Int(o.pose!.fit.at.x), Int(o.pose!.fit.at.y)) + " faces " + o.faces.map { f in f < 256 && o.core[f >> 6] >> UInt64(f & 63) & 1 == 1 ? "\(f)*" : "\(f)" }.joined(separator: " ") + "\n" } }
            }
            for p in pieces { out += "   → #\(wanted[p.ranking.first?.part ?? 0].entry) area \(Int(p.area)) \(p.isExplained ? String(format: "fit %.1f", p.fit) : "free") \(p.pose.map { "pose \(Int($0.fit.at.x)),\(Int($0.fit.at.y)) share \(String(format: "%.2f", $0.fit.share))" } ?? "no pose") next \(p.ranking.dropFirst().first.map { String(format: "%.1f", $0.loss) } ?? "-")\n" }
            lock.withLock {
                zooms += pieces.compactMap { p in p.pose.flatMap { $0.fit.share > 0.75 ? $0.fit.zoom / scene.zoom : nil } }
                shares += pieces.compactMap { $0.pose?.fit.share }
                for p in pieces where !p.isExplained || p.pose == nil { let e = wanted[p.ranking.first?.part ?? 0].entry; loose["#\(e) \(models[e].name ?? "?")", default: 0] += 1; }
            }
            lock.withLock { rows.append((out, numbers + [Float(pieces.count), Float(pieces.count { $0.pose != nil }), Float(pieces.count { $0.isExplained })])) }
        }
        var final: [String] = [], exact = 0, all = 0
        try? recognizer.indexer().run(drawings(s, source)) { r in
            let d = r.indexed.drawing
            exact += r.indexed.isExact.count { $0 }; all += r.indexed.pieces.count
            guard only.contains("\(d.step)") || only.contains("\(d.page).\(d.step).\(d.part)") else { return }
            var area = [Int](repeating: 0, count: r.indexed.pieces.count)
            for v in r.indexed.pieceOfPixel where v >= 0 { area[Int(v)] += 1 }
            final.append("p\(d.page) step \(d.step).\(d.part) in the end:" + r.indexed.pieces.enumerated().map { k, p in
                "\n   #\(p.candidates[0]) \(models[p.candidates[0]].name ?? "?") area \(area[k]) \(p.isNew ? "new" : "kept") \(p.isCertain ? "certain" : "one of \(p.candidates.count)") \(p.basis) \(p.pose.map { "pose \(Int($0.fit.at.x)),\(Int($0.fit.at.y)) share \(String(format: "%.2f", $0.fit.share))" } ?? "no pose")\(r.indexed.isExact[k] ? " exact" : "") lines \(r.indexed.outlines[k].count)"
            }.joined())
            // New areas that belong to nothing.
            let a = r.analysis
            var owner = [[Int16: Int]](repeating: [:], count: a.faces.faces.count)
            for (i, f) in a.faces.labels.enumerated() where f > 0 { owner[Int(f) - 1][r.indexed.pieceOfPixel[i], default: 0] += 1 }
            let open = a.faces.faces.indices.filter { r.isNew[$0] && a.faces.faces[$0].area >= 25 && (owner[$0][-1] ?? 0) * 2 > a.faces.faces[$0].area }.sorted { a.faces.faces[$0].area > a.faces.faces[$1].area }
            final.append("   left over: " + open.prefix(24).map { f in let x = a.faces.faces[f]; return "\(x.area)@\(x.bounds.x),\(x.bounds.y)+\(x.bounds.width)x\(x.bounds.height)(\(x.color.r),\(x.color.g),\(x.color.b))" }.joined(separator: " "))
        }
        for r in rows.sorted(by: { $0.0 < $1.0 }) where !only.isEmpty { print(r.0) }
        for f in final { print(f) }
        print("in the end \(all) pieces, \(exact) of them with their exact outline")
        let split = rows.flatMap { $0.1.dropLast(3) }.sorted()
        if split.count > 9 { print("split areas inside the best pose of each part:", [0.5, 0.75, 0.9].map { String(format: "%.2f", split[Int(Double(split.count) * $0)]) }) }
        func q(_ v: [Float], _ f: String) -> String { let a = v.sorted(); return a.isEmpty ? "-" : [0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95].map { String(format: f, a[min(a.count - 1, Int(Double(a.count) * $0))]) }.joined(separator: " ") }
        print("zoom of good poses against that of the drawing:", q(zooms, "%.3f")); print("share of lines of the chosen poses:", q(shares, "%.2f"))
        print("most often without a pose:", loose.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(30).map { "\($0.value)× \($0.key)" }.joined(separator: ", "))
        let n = rows.map { $0.1.suffix(3).map { $0 } }
        print("pieces", Int(n.reduce(0) { $0 + $1[0] }), "with an exact pose", Int(n.reduce(0) { $0 + $1[1] }), "explained at all", Int(n.reduce(0) { $0 + $1[2] }))
    }
}

extension Diagnostics {
    /// Whole pages as grey pictures, for finding where a screenshot of the app comes from. `width` is that of a page in pixels.
    public static func pages(_ manual: URL, width: Int, to folder: URL) {
        guard let document = CGPDFDocument(manual as CFURL) else { return }
        let first = Int(ProcessInfo.processInfo.environment["FIRST"] ?? "") ?? 1, last = Int(ProcessInfo.processInfo.environment["LAST"] ?? "") ?? document.numberOfPages
        for n in first...min(last, document.numberOfPages) {
            guard let page = document.page(at: n) else { continue }
            let box = page.getBoxRect(.cropBox), k = CGFloat(width) / box.width, h = Int((box.height * k).rounded())
            guard let c = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { continue }
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: width, height: h))
            c.scaleBy(x: k, y: k); c.translateBy(x: -box.minX, y: -box.minY)
            c.drawPDFPage(page)
            guard let image = c.makeImage(), let out = CGImageDestinationCreateWithURL(folder.appendingPathComponent(String(format: "page_%03d.png", n)) as CFURL, "public.png" as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(out, image, nil)
            CGImageDestinationFinalize(out)
        }
        if let box = document.page(at: first)?.getBoxRect(.cropBox) { print("page size in points", box.width, box.height) }
    }

    /// Everything that lights up on a page, as lines in page points: "piece <number> <element> <exact> <name>" followed by its outlines.
    @MainActor public static func shapesOnPage(_ manual: URL, page number: Int) {
        guard let index = ManualIndex.load(for: manual), let page = index.pages[number] else { return print("no index or page") }
        for (n, d) in page.drawings.enumerated() {
            print("drawing \(n) step \(d.step) rect \(d.rect.minX) \(d.rect.minY) \(d.rect.width) \(d.rect.height)")
            for (k, p) in d.pieces.enumerated() {
                let e = index.elements[p.candidates[0]], w = d.rect.width / CGFloat(d.width)
                print("piece \(k) \(e.number) \(p.isCertain ? 1 : 0) \(e.name)")
                for l in Contour.unpacked(p.outline) { print("line " + l.map { String(format: "%.2f %.2f", d.rect.minX + CGFloat($0.x) * w, d.rect.maxY - CGFloat($0.y) * w) }.joined(separator: " ")) }
            }
        }
    }
}

extension Diagnostics {
    /// Whether what the red outlines enclose is what was found to be new.
    public static func enclosed(_ source: ManualSource) {
        let s = structure(source), recognizer = Recognizer(s, library: library)
        var rows: [(Float, String)] = [], inBoth = 0, onlyInside = 0, onlyNew = 0, drawingsWith = 0, open = 0
        try? recognizer.indexer().run(drawings(s, source)) { r in
            let a = r.analysis
            guard a.map.hasOutline else { return }
            drawingsWith += 1
            // Every face, by what most of its pixels say.
            var inside = [Int](repeating: 0, count: a.faces.faces.count)
            for (i, f) in a.faces.labels.enumerated() where f > 0 && a.map.level[i] % 2 == 1 { inside[Int(f) - 1] += 1 }
            var isNew = [Bool](repeating: false, count: a.faces.faces.count)
            for f in r.isNew.indices { isNew[f] = r.isNew[f] }
            var both = 0, first = 0, second = 0
            for (f, face) in a.faces.faces.enumerated() where face.area >= 12 {
                let isInside = inside[f] * 10 > face.area * 8
                if isInside && isNew[f] { both += face.area } else if isInside { first += face.area } else if isNew[f] { second += face.area }
            }
            if both + first == 0 { open += 1 }
            inBoth += both; onlyInside += first; onlyNew += second
            rows.append((Float(first + second), "p\(a.drawing.page) step \(a.drawing.step).\(a.drawing.part) enclosed and new \(both), only enclosed \(first), only new \(second)\(r.hasBase ? "" : " no base")"))
        }
        print("\(drawingsWith) drawings with red outlines, \(open) of them enclose nothing; pixels enclosed and new \(inBoth), only enclosed \(onlyInside), only new \(onlyNew)")
        for r in rows.sorted(by: { $0.0 > $1.0 }).prefix(45) { print("  ", r.1) }
    }
}

extension Diagnostics {
    /// How large every drawing is, by its studs and by what was handed on from the drawings before.
    public static func sizes(_ source: ManualSource) {
        let s = structure(source), recognizer = Recognizer(s, library: library)
        var ratios: [Float] = [], known = 0, all = 0
        try? recognizer.indexer().run(drawings(s, source)) { r in
            let d = r.analysis.drawing
            all += 1
            guard let z = r.analysis.zoom else { return }
            known += 1; ratios.append(r.earlier.zoom / z)
            print("p\(d.page) step \(d.step).\(d.part) \(d.bitmap.width)×\(d.bitmap.height) near \(String(format: "%.2f", r.analysis.plate.camera.nearness * 1000)) studs \(String(format: "%.3f", z)) handed on \(String(format: "%.3f", r.earlier.zoom))")
        }
        ratios.sort()
        print("known for \(known) of \(all); handed on against measured:", [0.02, 0.1, 0.25, 0.5, 0.75, 0.9, 0.98].map { String(format: "%.3f", ratios[Int(Double(ratios.count) * $0)]) }.joined(separator: " "))
    }
}

extension Diagnostics {
    /// How often laying a shape over a known piece finds the place where the piece is known to lie.
    public static func late(_ source: ManualSource) {
        let s = structure(source), recognizer = Recognizer(s, library: library), sights = recognizer.solver.store.sights
        var tried = 0, none = 0, overlaps: [Float] = [], bad: [String: Int] = [:]
        try? recognizer.indexer().run(drawings(s, source)) { r in
            let a = r.analysis
            // The owner of every face, from what was painted.
            var votes = [[Int: Int]](repeating: [:], count: a.faces.faces.count)
            for (i, f) in a.faces.labels.enumerated() where f > 0 { votes[Int(f) - 1][Int(r.indexed.pieceOfPixel[i]), default: 0] += 1 }
            let owner = votes.map { v in v.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? -1 }
            let fitter = LateFitter(analysis: a, sights: sights, owner: owner, zoom: r.earlier.zoom), pieces = r.indexed.pieces
            for (p, piece) in pieces.enumerated() where piece.isNew && r.indexed.isExact[p] {
                guard let pose = piece.pose, pose.fit.share > 0.6, let mesh = sights.meshes[pose.entry] else { continue }
                tried += 1
                guard let other = fitter.pose(of: p, entry: pose.entry) else { none += 1; continue }
                let all = sights.sights(of: pose.entry, mirrored: a.groups.camera.mirrored)
                let one = PiecePainter.Body(mesh, all[pose.fit.sight], pose.fit, camera: a.plate.camera), two = PiecePainter.Body(mesh, all[other.fit.sight], other.fit, camera: a.plate.camera)
                var both: Float = 0, sum: Float = 0
                for j in 0..<one.height { for i in 0..<one.width { let s = one.share[j * one.width + i], t = two[i + one.x, j + one.y]; both += min(s, t); sum += s } }
                sum += two.share.reduce(0, +) - both
                overlaps.append(both / max(1, sum))
                if both / max(1, sum) < 0.8 { bad["#\(pose.entry) \(recognizer.models[pose.entry].name ?? "?")", default: 0] += 1 }
            }
        }
        overlaps.sort()
        print("tried \(tried), nothing found \(none), same place \(overlaps.count { $0 > 0.9 }), about the same \(overlaps.count { $0 > 0.8 && $0 <= 0.9 }), elsewhere \(overlaps.count { $0 <= 0.8 })")
        for (name, n) in bad.sorted(by: { ($0.value, $0.key) > ($1.value, $1.key) }).prefix(12) { print("  \(n)× \(name)") }
    }
}
#endif
