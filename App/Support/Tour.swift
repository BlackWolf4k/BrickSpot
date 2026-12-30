#if DEBUG && os(macOS)
import AppKit
import ManualKit
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Drives the app from a script and photographs its windows, to check the interface without a person at the mouse.
///
/// `BrickSpot -manual <pdf> -tour <folder> -script "page 62; point 0.3 0.4; wait 0.5; shot hover; click; burst turn 6; page 63"`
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
        var pointer = CGPoint.zero, hovered: Set<PiecePointer.Hit> = []
        try? await Task.sleep(for: .seconds(0.6))
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return print("tour: no window") }

        #if RELEASE
        // Nothing is changed here, to see what the Release does by itself. Its test surrounding has to keep it away from the user's settings.
        print("tell: window frame saved as “\(window.frameAutosaveName)”")
        #else
        // The window comes back where the user left it, whatever happens to it here.
        window.setFrameAutosaveName("")
        #endif

        func send(_ type: NSEvent.EventType) {
            let place = CGPoint(x: pointer.x * window.frame.width, y: (1 - pointer.y) * window.frame.height), onScreen = window.convertPoint(toScreen: place)
            if let canvas = canvas(in: window.contentView) { canvas.feigned = canvas.convert(place, from: nil) }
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
            case .rightMouseDown: canvas.rightMouseDown(with: event)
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
                model.reader?.show(page: Int(number(1, or: 1)))
                try? await Task.sleep(for: .seconds(0.7))
            case "turn": model.reader?.turn(by: Int(number(1, or: 1)))
            case "zoom":
                model.reader?.zoom(by: number(1, or: 2))
                try? await Task.sleep(for: .seconds(0.6))
            case "point":
                pointer = CGPoint(x: number(1, or: 0.5), y: number(2, or: 0.5))
                send(.mouseMoved)
            // `hover 4211043` moves the pointer to that part in the parts box, `hover open 3` to a drawn piece that may be one of three parts, `hover
            // next` to another piece of a drawing each time, `hover box` to another one in the parts boxes, and `hover nothing` off the page
            case "hover":
                guard let canvas = canvas(in: window.contentView), let elements = model.reader?.pointer?.index.elements else { break }
                if words.count < 2 || words[1] == "nothing" { canvas.feigned = CGPoint(x: -1, y: -1); canvas.mouseExited(with: NSEvent()); break }
                let place = canvas.place { hit in
                    switch words[1] {
                    case "open": !hit.isCertain && model.reader?.element(of: hit) == nil && (words.count < 3 || hit.candidates.count == Int(words[2]))
                    case "next": hit.identity != nil && hit.isCertain && hovered.insert(hit).inserted
                    case "box": hit.identity == nil && hovered.insert(hit).inserted
                    default: hit.identity == nil && elements[hit.candidates[0]].number == words[1]
                    }
                }
                guard let place else { print("tour: nothing to hover for \(words[1])"); break }
                let p = canvas.convert(place, to: nil)
                pointer = CGPoint(x: p.x / window.frame.width, y: 1 - p.y / window.frame.height)
                send(.mouseMoved)
            // How long it takes until something is lit, or the search is over
            case "lit":
                let start = ContinuousClock.now, before = model.spotter.lights.map(\.id)
                func isThere() -> Bool { !model.spotter.lights.isEmpty && model.spotter.lights.map(\.id) != before }
                while !isThere(), start.duration(to: .now) < .seconds(number(1, or: 3)) { try? await Task.sleep(for: .milliseconds(2)) }
                print("settled: lit", model.spotter.lights.count, model.spotter.phase, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            case "click":
                send(.leftMouseDown)
                send(.leftMouseUp)
            case "ask": send(.rightMouseDown)
            // `press 0.3 0.4` clicks there through the queue of events, as a mouse does, so that popovers notice it too; `press 0.3 0.4 2` double-clicks,
            // `press 0.3 0.4 right` uses the other button, and `press answer` or `press answer 0 2` clicks the first answer to the question
            case "press":
                func popover() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0 != window && $0.className.contains("Popover") } }
                if words.count > 1, words[1] == "answer" {
                    guard let q = canvas(in: window.contentView)?.question, let f = q.window?.convertToScreen(q.convert(q.bounds, to: nil)) else { print("tour: no question"); break }
                    let p = window.convertPoint(fromScreen: CGPoint(x: f.minX + 67, y: f.maxY - 95))
                    pointer = CGPoint(x: p.x / window.frame.width, y: 1 - p.y / window.frame.height)
                } else if words.count > 2 { pointer = CGPoint(x: number(1, or: 0.5), y: number(2, or: 0.5)) }
                let place = CGPoint(x: pointer.x * window.frame.width, y: (1 - pointer.y) * window.frame.height), onScreen = window.convertPoint(toScreen: place), isRight = words.last == "right"
                if let canvas = canvas(in: window.contentView) { canvas.feigned = canvas.convert(place, from: nil) }
                for n in 1...Int(number(3, or: 1)) { for type in isRight ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                    let target = canvas(in: window.contentView)?.isAsking == true ? popover().flatMap { $0.frame.contains(onScreen) ? $0 : nil } ?? window : window
                    if let e = NSEvent.mouseEvent(with: type, location: target.convertPoint(fromScreen: onScreen), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: n, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    try? await Task.sleep(for: .milliseconds(50))
                } }
            // `key 53` is Escape, 123 and 124 are the arrows.
            case "key":
                let code = Int(number(1, or: 53)), character = code == 53 ? "\u{1B}" : code == 123 ? "\u{F702}" : "\u{F703}"
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code)) { window.sendEvent(e) }
                }
            // Whether the app is asking which piece something is, and which one is lit up in the manual
            case "asks": print("tell: asks", canvas(in: window.contentView)?.isAsking ?? false, "popovers", NSApp.windows.count { $0.isVisible && $0.className.contains("Popover") }, "page", model.reader?.page ?? 0,
                               "picked", model.target?.element.number ?? "nothing", "pointed", model.pointed.map(\.element.number),
                               "pointer", String(format: "%.3f %.3f", pointer.x, pointer.y), "over", canvas(in: window.contentView)?.beneath.map { $0.identity != nil ? "a drawing" : "a box" } ?? "nothing")
            case "wrong": model.correctTarget()
            case "away": model.look(for: nil)
            // The same as the user does by closing the window; the app should end then
            case "close":
                print("tell: closing at", ProcessInfo.processInfo.systemUptime)
                window.performClose(nil)
                try? await Task.sleep(for: .seconds(5))
                print("tour: still running 5 s after its window was closed")
            // The window for choosing a file, and its Cancel button
            case "choose": model.isChoosingFile = true
            case "cancel":
                let panels = NSApp.windows.flatMap { [$0] + $0.sheets }.compactMap { $0 as? NSOpenPanel }
                print("tell: canceled", panels.count)
                for p in panels { p.cancel(nil) }
            // What the app complains about, which is settled by that as with OK
            case "problem":
                print("tell: problem", model.problem ?? "none", "| manual", model.reader?.url.lastPathComponent ?? "none", "| camera", model.spotter.camera.feed == nil ? "closed" : "open")
                model.dismissProblem()
            case "windows": for w in NSApp.windows where w.isVisible { print("tell: window", w.identifier?.rawValue ?? "-", w.title, w.frame.size, "restorable", w.isRestorable, "frame saved as", w.frameAutosaveName) }
            #if RELEASE
            // An iPhone shows up, or walks away.
            case "phone": model.spotter.camera.sources.hasPhone = number(1, or: 1) > 0
            // Until the drawings of the open page can be used, or `read all`
            case "read":
                let start = ContinuousClock.now
                while model.reader?.pointer == nil || (words.last == "all" ? model.reader?.unread.isEmpty == false : model.reader.map { $0.unread.contains($0.page) } ?? true) { try? await Task.sleep(for: .milliseconds(20)) }
                print("settled: read", words.last == "all" ? "all" : "this page", "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])), "unread", model.reader?.unread.count ?? 0, model.reader.map { $0.title(ofPage: $0.page) } ?? "")
            #else
            case "import": model.importAgain()
            // With `-share here`: what a browser on this Mac has to open
            case "share": print("tell: share", model.share.link, model.share.state, "guests", model.share.guestCount)
            #endif
            // A manual that the user chooses, such as `bring /tmp/manual.pdf`
            case "bring": model.bring(URL(fileURLWithPath: words.dropFirst().joined(separator: " ")))
            case "about": Credits.showAbout()
            // The camera side: `source samples`, `find 4211043 2` as a step that needs two of them, `reach flashing`, `settle`, `tell`, `sample 1`, `rotate`
            case "source": if let s = model.spotter.camera.sources.all.first(where: { $0.id == words[1] || $0.name.lowercased().contains(words[1]) }) { model.spotter.choose(s) } else { print("tour: no source \(words[1])") }
            case "find": if let target = target(words[1], words.count > 2 ? Int(words[2]) : nil, in: model.reader) { model.look(for: target) } else { print("tour: no element \(words[1])") }
            case "reach":
                let start = ContinuousClock.now
                while String(describing: model.spotter.phase) != words[1], start.duration(to: .now) < .seconds(60) { try? await Task.sleep(for: .milliseconds(5)) }
                print("settled:", model.spotter.phase, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            case "settle":
                let start = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(30))
                func isSettled() -> Bool { model.spotter.camera.state == .live ? [.done, .dark, .paused, .empty, .lost].contains(model.spotter.phase) : model.spotter.camera.state != .waking }
                while !isSettled(), start.duration(to: .now) < .seconds(number(1, or: 25)) { try? await Task.sleep(for: .milliseconds(10)) }
                print("settled:", model.spotter.camera.state, model.spotter.phase, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            // Until everything the open page needs has been searched for
            case "ahead":
                let start = ContinuousClock.now
                while !model.spotter.progress.isDone, start.duration(to: .now) < .seconds(number(1, or: 40)) { try? await Task.sleep(for: .milliseconds(10)) }
                print("settled: page", model.reader?.page ?? 0, model.spotter.progress, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            case "tell":
                let s = model.spotter
                print("tell: page", model.reader?.page ?? 0, "of bags with", s.openPartCount, "parts, picked", model.target?.element.number ?? "nothing", "step", model.target?.step ?? 0, "pointed", model.pointed.map(\.element.number), s.camera.state, s.phase, "flashes", s.flashCount, "camera", s.standing, "light", s.shining, "known", s.isKnown, s.reported, "lights", s.lights.map { "\($0.isSure ? "sure" : "maybe") \($0.state) \(Int($0.middle.x * 1920)),\(Int($0.middle.y * 1440))" })
            case "rate":
                guard let camera = model.spotter.camera.feed as? LiveCamera else { break }
                func work() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
                let count = camera.frameCount, before = work(), start = ContinuousClock.now
                try? await Task.sleep(for: .seconds(number(1, or: 8)))
                let time = start.duration(to: .now) / .seconds(1), size = camera.device.activeFormat.formatDescription.dimensions
                print("tell:", size.width, "x", size.height, String(format: "%.1f frames per second, %.1f %% of one core", Double(camera.frameCount - count) / time, (work() - before) / time * 100))
            // How the camera stands, which takes a while to find out: `stand 318 -0.016 0.009`, before the source is chosen but after the first `find`
            case "stand": for id in ["samples"] + model.spotter.camera.sources.all.map(\.id) { Settings.set([1442.1, 960, 720, number(2, or: 0), number(3, or: 0), -1, number(1, or: 318)], for: "Stand \(id)") }
            case "sample": model.spotter.showSample(Int(number(1, or: 1)))
            case "gone": model.spotter.camera.close(for: ["missing": .missing, "refused": .refused, "resting": .resting][words.count > 1 ? words[1] : ""] ?? .waking)
            case "rotate": model.spotter.camera.turnPicture()
            case "again": model.spotter.lookAgain()
            case "flash": model.spotter.usesFlash = number(1, or: 1) > 0
            // Until so many photos with flash have been taken, or the last of them is about to be
            case "flashed":
                let start = ContinuousClock.now
                while model.spotter.flashCount < Int(number(1, or: 1)), start.duration(to: .now) < .seconds(20) { try? await Task.sleep(for: .milliseconds(5)) }
                print("settled: flash", model.spotter.flashCount, "after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))
            // The settings window, as with ⌘, ; `calibrate 0` and `capture 1280 720 30` change what is in it
            case "settings":
                if let menu = NSApp.mainMenu?.items.first?.submenu, let i = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) { menu.performActionForItem(at: i) } else { print("tour: no settings in the menu") }
                try? await Task.sleep(for: .seconds(0.8))
                for w in NSApp.windows where w.isVisible && w != window { print("tell: window", w.title, w.frame.size) }
            case "capture": model.spotter.capture = Capture(size: PictureSize(width: Int(number(1, or: 1920)), height: Int(number(2, or: 1440))), framesPerSecond: number(3, or: 24))
            // `take 0`: the first lit piece disappears; `arm`: somebody reaches in; `sample 0` brings everything back
            case "take":
                let lit = model.spotter.lights.filter(\.isThere), k = Int(number(1, or: 0))
                guard lit.indices.contains(k) else { print("tour: no light \(k)"); break }
                (model.spotter.camera.feed as? SampleFeed)?.paint(box(lit[k]), CGColor(srgbRed: 0.93, green: 0.92, blue: 0.9, alpha: 1))
            // `move 0 0.5 0.6`: the first lit piece is put somewhere else
            case "move":
                let lit = model.spotter.lights.filter(\.isThere), k = Int(number(1, or: 0))
                guard lit.indices.contains(k) else { print("tour: no light \(k)"); break }
                (model.spotter.camera.feed as? SampleFeed)?.move(box(lit[k]), to: CGPoint(x: number(2, or: 0.5), y: number(3, or: 0.5)))
            case "arm": (model.spotter.camera.feed as? SampleFeed)?.paint(CGRect(x: number(1, or: 0.3), y: 0.5, width: 0.16, height: 0.5), CGColor(srgbRed: 0.8, green: 0.6, blue: 0.5, alpha: 1))
            // The camera is moved by shares of the picture, or paused; `sample 0` brings everything back
            case "shift": (model.spotter.camera.feed as? SampleFeed)?.edit { $0.transformed(by: CGAffineTransform(translationX: number(1, or: 0.05) * 1920, y: number(2, or: 0.05) * 1440)) }
            // The light changes: `light 0.7` makes light and dark differ less, `light 1.3` more
            case "light": (model.spotter.camera.feed as? SampleFeed)?.edit { $0.applyingFilter("CIGammaAdjust", parameters: ["inputPower": number(1, or: 0.7)]) }
            case "pause": (model.spotter.camera.feed as? SampleFeed)?.edit { $0.applyingGaussianBlur(sigma: 40) }
            // The camera is lowered or raised without a word: `lift 0.8` makes everything that much larger or smaller around the middle
            case "lift":
                let k = 1 / number(1, or: 0.8), a = (1 - k) * 960, b = (1 - k) * 720
                (model.spotter.camera.feed as? SampleFeed)?.edit { $0.transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: a, ty: b)) }
            // On the live picture, `wheel 0.8 0.4 5` turns the wheel there by so many notches, and `pull 0.8 0.4 0.7 0.5` drags with the right button
            case "wheel", "pull":
                pointer = CGPoint(x: number(1, or: 0.8), y: number(2, or: 0.4))
                let place = CGPoint(x: pointer.x * window.frame.width, y: (1 - pointer.y) * window.frame.height)
                guard let view = window.contentView?.superview?.hitTest(place) as? MouseView else { print("tour: no picture there"); break }
                if words[0] == "wheel" {
                    // Events that belong to no window count their place from the bottom left of the screen.
                    let height = NSScreen.screens.first?.frame.height ?? 0, notches = Int(number(3, or: 5))
                    for _ in 0..<abs(notches) {
                        guard let turn = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(notches.signum()), wheel2: 0, wheel3: 0) else { break }
                        turn.location = CGPoint(x: place.x, y: height - place.y)
                        if let e = NSEvent(cgEvent: turn) { view.scrollWheel(with: e) }
                    }
                    break
                }
                send(.rightMouseDown)
                let from = pointer
                for k in 1...10 {
                    pointer = CGPoint(x: from.x + (number(3, or: 0.7) - from.x) * Double(k) / 10, y: from.y + (number(4, or: 0.5) - from.y) * Double(k) / 10)
                    send(.rightMouseDragged)
                    try? await Task.sleep(for: .milliseconds(16))
                }
                send(.rightMouseUp)
            #if !RELEASE
            case "calibrate": model.spotter.isCalibrating = number(1, or: 1) > 0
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
                guard let view = window.contentView?.superview?.hitTest(place) as? MouseView,
                      let e = NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { print("tour: no picture there"); break }
                let menu = view.menu(for: e)
                print("tell: menu", menu?.items.map(\.title) ?? [])
                if words.count > 3, let menu { menu.performActionForItem(at: Int(number(3, or: 0))) }
            case "report": model.spotter.report(at: SIMD2(Float(number(1, or: 0.5)), Float(number(2, or: 0.5))))
            case "deny": if let l = model.spotter.lights.dropFirst(Int(number(1, or: 0))).first { model.spotter.reject(l) }
            case "undo": model.spotter.withdrawReport()
            // Saves the table as the button does, if that is possible, and tells how it goes until nothing changes any more: `save 5`
            case "save":
                let s = model.spotter, start = ContinuousClock.now
                var last = ""
                func tell() {
                    let new = "marks \(s.markCount) can save \(s.canSave) saving \(s.saving)"
                    if new != last { print("tell: \(new) after", start.duration(to: .now).formatted(.units(allowed: [.milliseconds]))); last = new }
                }
                tell()
                s.save()
                while start.duration(to: .now) < .seconds(number(1, or: 5)) { tell(); try? await Task.sleep(for: .milliseconds(5)) }
            case "reject": model.spotter.rejectTaken()
            #endif
            case "wait": try? await Task.sleep(for: .seconds(number(1, or: 0.5)))
            case "speed":
                // How fast this app is allowed to be right now: the same sums on one core and on eight, for work that somebody waits for and for the rest.
                for (name, priority) in [("high", TaskPriority.high), ("utility", .utility)] {
                    for n in [1, 8] { print("tell: speed", name, n, await Self.sums(n, priority)) }
                }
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

    /// What a light covers, as a share of the live picture.
    private static func box(_ l: Spotter.Light) -> CGRect {
        let xs = l.outline.map { CGFloat($0.x) }, ys = l.outline.map { CGFloat($0.y) }
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Does the same sums `n` times at once; how long that takes, and which share of the work the fast cores did.
    @concurrent private static func sums(_ n: Int, _ priority: TaskPriority) async -> String {
        let start = ContinuousClock.now, before = usage()
        await withTaskGroup(of: Int.self) { group in
            for k in 0..<n { group.addTask(priority: priority) { (0..<4_000_000).reduce(k) { $0 &* 31 &+ $1 } } }
            for await _ in group {}
        }
        let after = usage(), cycles = max(1, after.all &- before.all)
        return "\(start.duration(to: .now).formatted(.units(allowed: [.milliseconds]))), \((after.fast &- before.fast) * 100 / cycles) % on fast cores"
    }

    /// Processor cycles that the app has used so far, and how many of them on the fast cores.
    nonisolated private static func usage() -> (all: UInt64, fast: UInt64) {
        var info = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) } }
        return (info.ri_cycles, info.ri_pcycles)
    }

    /// An element as if it had been clicked in the parts list, or in the box of a step that needs `count`.
    private static func target(_ number: String, _ count: Int?, in reader: Reader?) -> PieceTarget? {
        guard let reader, let pointer = reader.pointer, let element = pointer.index.elements.first(where: { $0.number == number }) else { return nil }
        // On the open page if it is needed there, or else where it is needed first.
        for (page, content) in pointer.index.pages.sorted(by: { ($0.key == reader.page ? 0 : 1, $0.key) < ($1.key == reader.page ? 0 : 1, $1.key) }) {
            if let spot = content.spots.first(where: { $0.element == element.id && (count == nil || $0.step != nil && $0.quantity == count) }), let hit = pointer.hit(at: CGPoint(x: spot.rect.midX, y: spot.rect.midY), page: page) { return reader.target(element, from: hit) }
        }
        return nil
    }

    private static func canvas(in view: NSView?) -> MouseCanvas? {
        guard let view else { return nil }
        return view as? MouseCanvas ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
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
        guard let content = try? await SCShareableContent.currentProcess, let main = visible.filter(\.canBecomeMain).max(by: { $0.frame.width < $1.frame.width }) else { return print("tour: nothing to photograph") }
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
