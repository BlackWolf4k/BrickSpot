#if DEBUG
import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Drives the app from a script and photographs its windows, to check the interface without a person at the mouse.
///
/// `BrickSpot -manual <pdf> -tour <folder> -script "page 62; point 0.3 0.4; wait 0.5; shot hover; click; burst switch 6; back"`
/// Points are shares of the window, from the top left.
enum Tour {
    static var isWanted: Bool { Settings.argument("tour") != nil }

    /// Keeps the app out of the Dock and behind other windows, so that a check never takes the keyboard from whoever is working.
    static func stayInBackground() { if isWanted { NSApplication.shared.setActivationPolicy(.accessory) } }

    static func run(_ model: AppModel) async {
        setlinebuf(stdout)
        guard let folder = Settings.argument("tour").map({ URL(fileURLWithPath: $0) }), let script = Settings.argument("script") else { return }
        // Apps nobody sees are slowed down otherwise.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Checking the interface")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var pointer = CGPoint.zero
        try? await Task.sleep(for: .seconds(0.6))
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return print("tour: no window") }

        // The window comes back where the user left it, whatever happens to it here.
        window.setFrameAutosaveName("")

        func send(_ type: NSEvent.EventType) {
            let place = CGPoint(x: pointer.x * window.frame.width, y: (1 - pointer.y) * window.frame.height), onScreen = window.convertPoint(toScreen: place)
            if type != .mouseMoved, let popover = NSApp.windows.first(where: { $0 != window && $0.isVisible && $0.frame.contains(onScreen) && $0.frame.width > 40 }) {
                let inside = popover.convertPoint(fromScreen: onScreen)
                if let e = NSEvent.mouseEvent(with: type, location: inside, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { popover.makeKey(); popover.sendEvent(e) }
                return
            }
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            // A window in the background takes a click as a wish to come forward, so the pages get theirs directly.
            guard let canvas = canvas(in: window.contentView), canvas.hitTest(canvas.superview?.convert(place, from: nil) ?? place) === canvas else { return window.sendEvent(event) }
            switch type {
            case .mouseMoved: canvas.mouseMoved(with: event)
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .rightMouseUp: canvas.rightMouseUp(with: event)
            default: canvas.mouseUp(with: event)
            }
        }

        for command in script.split(separator: ";") {
            let words = command.split(separator: " ").map(String.init)
            func number(_ i: Int, or other: Double) -> Double { words.indices.contains(i) ? Double(words[i]) ?? other : other }
            switch words.first {
            case "size":
                window.setContentSize(NSSize(width: number(1, or: 1400), height: number(2, or: 660)))
                try? await Task.sleep(for: .seconds(0.5))
            case "ready":
                while model.reader?.pointer == nil { try? await Task.sleep(for: .seconds(0.05)) }
            case "page":
                if let r = model.reader { r.show(r.layout.spreadNumber(ofPage: Int(number(1, or: 1)))) }
                try? await Task.sleep(for: .seconds(0.7))
            case "turn": model.reader?.turn(by: Int(number(1, or: 1)))
            case "zoom":
                model.reader?.zoom(by: number(1, or: 2))
                try? await Task.sleep(for: .seconds(0.6))
            case "point":
                pointer = CGPoint(x: number(1, or: 0.5), y: number(2, or: 0.5))
                send(.mouseMoved)
            case "click":
                send(.leftMouseDown)
                send(.leftMouseUp)
            case "ask": send(.rightMouseUp)
            case "wrong": model.correctTarget()
            case "back": model.backToManual()
            case "import": model.importAgain()
            // The camera side: `source samples`, `find 4211043 2` as a step that needs two of them, `reach flashing`, `settle`, `tell`, `sample 1`, `rotate`
            case "source": if let s = model.spotter.sources.all.first(where: { $0.id == words[1] || $0.name.lowercased().contains(words[1]) }) { model.spotter.choose(s) } else { print("tour: no source \(words[1])") }
            case "find": if let target = target(words[1], words.count > 2 ? Int(words[2]) : nil, in: model.reader) { model.look(for: target, from: .center) } else { print("tour: no element \(words[1])") }
            case "reach":
                let start = ContinuousClock.now
                while String(describing: model.spotter.phase) != words[1], start.duration(to: .now) < .seconds(60) { try? await Task.sleep(for: .milliseconds(5)) }
                print("settled:", model.spotter.phase, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            case "settle":
                let start = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(30))
                while ![.done, .choosing, .missing, .refused, .dark, .empty].contains(model.spotter.phase), start.duration(to: .now) < .seconds(number(1, or: 25)) { try? await Task.sleep(for: .milliseconds(10)) }
                print("settled:", model.spotter.phase, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            case "tell":
                let s = model.spotter
                print("tell:", s.phase, "flashes", s.flashCount, "camera", s.standing, "known", s.isKnown, "taken", s.takenCount, "lights", s.lights.map { "\($0.isSure ? "sure" : "maybe") \($0.state) \(Int($0.middle.x * 1920)),\(Int($0.middle.y * 1440))" })
            case "rate":
                guard let camera = model.spotter.feed as? LiveCamera else { break }
                func work() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
                let count = camera.frameCount, before = work(), start = ContinuousClock.now
                try? await Task.sleep(for: .seconds(number(1, or: 8)))
                let time = start.duration(to: .now) / .seconds(1), size = camera.device.activeFormat.formatDescription.dimensions
                print("tell:", size.width, "x", size.height, String(format: "%.1f frames per second, %.1f %% of one core", Double(camera.frameCount - count) / time, (work() - before) / time * 100))
            // How the camera stands, which takes a while to find out: `stand 318 -0.016 0.009`, before the source is chosen but after the first `find`
            case "stand": for id in ["samples"] + model.spotter.sources.all.map(\.id) { Settings.set([1442.1, 960, 720, number(2, or: 0), number(3, or: 0), -1, number(1, or: 318)], for: "Stand \(id)") }
            case "sample": model.spotter.showSample(Int(number(1, or: 1)))
            case "rotate": model.spotter.turnPicture()
            case "again": model.spotter.lookAgain()
            case "flash": model.spotter.usesFlash = number(1, or: 1) > 0
            // `take 0`: the first lit piece disappears; `arm`: somebody reaches in; `sample 0` brings everything back
            case "take":
                let lit = model.spotter.lights.filter { $0.state != .taken }, k = Int(number(1, or: 0))
                guard lit.indices.contains(k) else { print("tour: no light \(k)"); break }
                let xs = lit[k].outline.map { CGFloat($0.x) }, ys = lit[k].outline.map { CGFloat($0.y) }
                (model.spotter.feed as? SampleFeed)?.paint(CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!), CGColor(srgbRed: 0.93, green: 0.92, blue: 0.9, alpha: 1))
            case "arm": (model.spotter.feed as? SampleFeed)?.paint(CGRect(x: number(1, or: 0.3), y: 0.5, width: 0.16, height: 0.5), CGColor(srgbRed: 0.8, green: 0.6, blue: 0.5, alpha: 1))
            // `double 0.4 0.5` double-clicks there in the window, `undo` takes the report back; `deny 0` rejects a light, `reject` the last piece
            case "double":
                pointer = CGPoint(x: number(1, or: 0.5), y: number(2, or: 0.5))
                for n in 1...2 { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: pointer.x * window.frame.width, y: (1 - pointer.y) * window.frame.height), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) { window.sendEvent(e) }
                    try? await Task.sleep(for: .milliseconds(30))
                } }
            // What the menu of a right-click offers there, and picks one of it: `menu 0.4 0.5 1`
            case "menu":
                let place = CGPoint(x: number(1, or: 0.5) * window.frame.width, y: (1 - number(2, or: 0.5)) * window.frame.height)
                guard let view = window.contentView?.superview?.hitTest(place) as? ClickView,
                      let e = NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { print("tour: no picture there"); break }
                let menu = view.menu(for: e)
                print("tell: menu", menu?.items.map(\.title) ?? [])
                if words.count > 3, let menu { menu.performActionForItem(at: Int(number(3, or: 0))) }
            case "report": model.spotter.report(at: SIMD2(Float(number(1, or: 0.5)), Float(number(2, or: 0.5))))
            case "deny": if let l = model.spotter.lights.dropFirst(Int(number(1, or: 0))).first { model.spotter.reject(l) }
            case "undo": model.spotter.withdrawReport()
            case "reject": model.spotter.rejectTaken()
            case "wait": try? await Task.sleep(for: .seconds(number(1, or: 0.5)))
            case "shot": await photograph(words.count > 1 ? words[1] : "shot", to: folder)
            case "burst":
                for k in 0..<Int(number(2, or: 5)) {
                    await photograph("\(words[1])_\(k)", to: folder)
                    try? await Task.sleep(for: .seconds(number(3, or: 0.02)))
                }
            default: print("tour: unknown command \(command)")
            }
        }
        NSApp.terminate(nil)
    }

    /// An element as if it had been clicked in the parts list, or in the box of a step that needs `count`.
    private static func target(_ number: String, _ count: Int?, in reader: Reader?) -> PieceTarget? {
        guard let reader, let pointer = reader.pointer, let element = pointer.index.elements.first(where: { $0.number == number }) else { return nil }
        for (page, content) in pointer.index.pages {
            if let spot = content.spots.first(where: { $0.element == element.id && (count == nil || $0.step != nil && $0.quantity == count) }), let hit = pointer.hit(at: CGPoint(x: spot.rect.midX, y: spot.rect.midY), page: page) { return reader.target(element, from: hit) }
        }
        return nil
    }

    private static func canvas(in view: NSView?) -> SpreadCanvas? {
        guard let view else { return nil }
        return view as? SpreadCanvas ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
    }

    /// Saves the window together with its popovers; an app may photograph its own windows without permission.
    private static func photograph(_ name: String, to folder: URL) async {
        let visible = NSApp.windows.filter { $0.isVisible && $0.frame.width > 40 && $0.frame.height > 40 }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            // Nothing is on screen then, so the window draws itself. Glass and shadows are missing.
            guard let view = visible.first(where: \.canBecomeMain)?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
            return
        }
        guard let content = try? await SCShareableContent.currentProcess, let main = visible.first(where: \.canBecomeMain) else { return print("tour: nothing to photograph") }
        // One by one, because the screen may be showing something else entirely.
        let windows = visible.sorted { a, b in a == main && b != main }.compactMap { v in content.windows.first { $0.windowID == CGWindowID(v.windowNumber) } }
        let whole = windows.reduce(CGRect.null) { $0.union($1.frame) }, scale = main.backingScaleFactor
        guard !whole.isNull, let canvas = CGContext(data: nil, width: Int(whole.width * scale), height: Int(whole.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return print("tour: window not found") }
        for w in windows {
            let setup = SCStreamConfiguration()
            setup.width = Int(w.frame.width * scale)
            setup.height = Int(w.frame.height * scale)
            setup.showsCursor = false
            setup.ignoreShadowsSingleWindow = true
            setup.includeChildWindows = false
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: setup)
                canvas.draw(image, in: CGRect(x: (w.frame.minX - whole.minX) * scale, y: (whole.maxY - w.frame.maxY) * scale, width: w.frame.width * scale, height: w.frame.height * scale))
            } catch { print("tour: \(error.localizedDescription)") }
        }
        guard let image = canvas.makeImage(), let file = CGImageDestinationCreateWithURL(folder.appendingPathComponent("\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
}
#endif
