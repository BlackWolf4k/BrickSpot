#if os(macOS) && !RELEASE
import ManualKit
import PieceFinder
import SwiftUI
import SystemConfiguration

/// Lets an iPad use BrickSpot without anything being installed there: this Mac serves a page for its browser, which shows the open manual and the
/// live picture, and tells the Mac what the fingers do. The iPad and the window on the Mac always show the same.
@Observable
final class WebShare {
    enum State: Equatable { case off, starting, on, failed(String) }

    private(set) var state = State.off
    /// How many browsers are looking on.
    private(set) var guestCount = 0
    /// Whoever knows it may come in.
    private(set) var code = Settings.value(codeKey) ?? "" { didSet { Settings.set(code, for: Self.codeKey) } }
    var isOn = Settings.value(onKey) ?? isTried {
        didSet { Settings.set(isOn, for: Self.onKey); restart() }
    }
    /// What an iPad has to open.
    var link: URL { URL(string: "http://\(host):\(Self.port)/#\(code)")! }

    private static let onKey = "Share", codeKey = "ShareCode"
    #if DEBUG
    /// `-share here` lets browsers on this Mac in, and nobody else.
    private static let isTried = Settings.argument("share") == "here"
    #else
    private static let isTried = false
    #endif
    /// B-R-I-C-K on the keys of a phone.
    private static let port: UInt16 = 27425

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var server: WebServer?
    @ObservationIgnored private let pictures = WebPictures()
    @ObservationIgnored private var shown: WebState?
    /// Grows with every change. It starts somewhere else each time, so that no browser takes a new state for one that it knows.
    @ObservationIgnored private var version = Int(Date.now.timeIntervalSince1970 * 10) % 1_000_000_000
    @ObservationIgnored private let bell = Bell()
    @ObservationIgnored private var isFollowing = false
    /// When every browser has last asked for something.
    @ObservationIgnored private var guests: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    /// Pieces that somebody is being asked about.
    @ObservationIgnored private var questions: [Int: PiecePointer.Hit] = [:]
    @ObservationIgnored private var lastQuestion = 0
    @ObservationIgnored private var pointing: Task<Void, Never>?

    func open(for model: AppModel) {
        self.model = model
        restart()
    }

    /// Nobody gets in with the old code any more.
    func renewCode() {
        code = Self.newCode()
        restart()
    }

    private static func newCode() -> String { Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }

    private func restart() {
        server?.stop()
        server = nil
        guests = [:]
        countGuests()
        guard isOn, model != nil else { state = .off; return }
        if code.isEmpty { code = Self.newCode() }
        state = .starting
        do {
            let new = try WebServer(port: Self.port, onlyThisMac: Self.isTried) { [weak self] question in await self?.answer(question) ?? .problem(404) }
            server = new
            new.start { [weak self] news in
                Task { @MainActor in
                    guard let self, self.server === new else { return }
                    switch news {
                    case .ready: self.state = .on
                    case .failed(let problem): self.state = .failed(problem)
                    case .waiting: self.state = .starting
                    }
                }
            }
        } catch { state = .failed(error.localizedDescription) }
        if !isFollowing { isFollowing = true; follow() }
    }

    /// The name of this Mac in the network at home.
    private var host: String {
        if Self.isTried { return "localhost" }
        return (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0.lowercased() + ".local" } ?? ProcessInfo.processInfo.hostName
    }

    // MARK: Following the app

    /// Notices whenever anything changes that a browser shows.
    private func follow() {
        guard isOn, let model else { isFollowing = false; return }
        let new = withObservationTracking { WebState(model) } onChange: { [weak self] in
            Task { @MainActor in
                // Changes rarely come alone.
                try? await Task.sleep(for: .milliseconds(12))
                self?.follow()
            }
        }
        guard new != shown else { return }
        shown = new
        version += 1
        bell.ring()
    }

    /// Notices who comes and goes. As long as anybody is there, the Mac stays awake, and the table counts as in view.
    private func greet(_ name: String) {
        guard !name.isEmpty else { return }
        guests[name] = .now
        countGuests()
        if watch == nil {
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard let self else { return }
                    guests = guests.filter { $0.value.duration(to: .now) < .seconds(45) }
                    countGuests()
                    if guests.isEmpty { watch = nil; return }
                }
            }
        }
    }

    private func countGuests() {
        guard guestCount != guests.count else { return }
        let isFirst = guestCount == 0
        guestCount = guests.count
        model?.spotter.isShared = guestCount > 0
        if isFirst {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "An iPad shows the manual and the table")
            if model?.spotter.camera.state == .resting { model?.spotter.wake() }
        } else if guestCount == 0 {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            model?.point(at: nil)
        }
    }

    // MARK: Answers

    private func answer(_ q: WebServer.Question) async -> WebServer.Answer {
        guard Self.isAtHome(q.headers["host"]) else { return .problem(403) }
        switch (q.method, q.path) {
        case ("GET", "/"): return Self.file("page", "html", "text/html; charset=utf-8")
        case ("GET", "/page.js"): return Self.file("page", "js", "text/javascript; charset=utf-8")
        case ("GET", "/page.css"): return Self.file("page", "css", "text/css; charset=utf-8")
        case ("GET", "/icon.png"): return Self.file("icon", "png", "image/png")
        case ("POST", "/enter"): return await enter(q)
        default: break
        }
        guard let given = q.cookie(Self.cookie), Self.isSame(given, code) else { return .problem(401) }
        switch (q.method, q.path) {
        case ("GET", "/state"): return await state(q)
        case ("GET", "/page"): return await page(q)
        case ("GET", "/part"): return part(q)
        case ("GET", "/table"): return await table(q)
        case ("POST", "/do"):
            // No other page can send this kind without being asked first.
            guard q.headers["content-type"]?.hasPrefix("application/json") == true, let wish = try? JSONDecoder().decode(Wish.self, from: q.body) else { return .problem(400) }
            greet(wish.me ?? "")
            return obey(wish)
        default: return .problem(404)
        }
    }

    private static let cookie = "BrickSpot"

    /// The page can only be asked for by names that lead to the network at home. A page from outside cannot pretend to be this one then.
    private static func isAtHome(_ host: String?) -> Bool {
        guard let host, let name = URLComponents(string: "http://" + host)?.host?.lowercased() else { return false }
        return name == "localhost" || name.hasSuffix(".local") || name.hasPrefix("[") || name.contains(":") || name.split(separator: ".").count == 4 && name.split(separator: ".").allSatisfy { UInt8($0) != nil }
    }

    /// Takes equally long wherever the first difference is.
    private static func isSame(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        return !b.isEmpty && a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func enter(_ q: WebServer.Question) async -> WebServer.Answer {
        guard isOn, let given = try? JSONDecoder().decode([String: String].self, from: q.body)["code"], Self.isSame(given, code) else {
            try? await Task.sleep(for: .milliseconds(500))
            return .problem(403)
        }
        return WebServer.Answer(status: 204, headers: ["Set-Cookie": "\(Self.cookie)=\(code); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict"])
    }

    private static func file(_ name: String, _ ending: String, _ type: String) -> WebServer.Answer {
        guard let url = Bundle.main.url(forResource: name, withExtension: ending), let data = try? Data(contentsOf: url) else { return .problem(404) }
        return WebServer.Answer(type: type, headers: ["Cache-Control": "no-cache", "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"], body: data)
    }

    private static func json(_ value: some Encodable) -> WebServer.Answer { (try? JSONEncoder().encode(value)).map { WebServer.Answer(type: "application/json", body: $0) } ?? .problem(404) }

    /// Answers as soon as there is something that the browser does not know yet.
    private func state(_ q: WebServer.Question) async -> WebServer.Answer {
        greet(q.query["me"] ?? "")
        if q.number("after") == Double(version) { await bell.wait(atMost: .seconds(20)) }
        struct News: Encodable { let version: Int, state: WebState? }
        return Self.json(News(version: version, state: q.number("after") == Double(version) ? nil : shown))
    }

    private func page(_ q: WebServer.Question) async -> WebServer.Answer {
        guard let pages = model?.reader?.pages, let n = q.number("n").map({ Int($0) }), (1...pages.pageCount).contains(n), let width = q.number("w").map({ min(3600, max(200, Int($0))) }) else { return .problem(404) }
        guard let painted = await pages.paint(n, width: width), let file = await WebPictures.jpeg(painted.image) else { return .problem(404) }
        let edge = (painted.edge.components ?? []).prefix(3).map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
        return WebServer.Answer(type: "image/jpeg", headers: ["X-Edge": "#" + edge], body: file)
    }

    private func part(_ q: WebServer.Question) -> WebServer.Answer {
        guard let elements = model?.reader?.pointer?.index.elements, let n = q.number("n").map({ Int($0) }), elements.indices.contains(n) else { return .problem(404) }
        var file = elements[n].picture
        #if DEBUG
        // `-blank yes` leaves out all artwork.
        if Settings.argument("blank") != nil, let image = elements[n].image, let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.setFillColor(CGColor(gray: 0.55, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            file = context.makeImage().flatMap { WebPictures.file($0, .png) } ?? Data()
        }
        #endif
        return WebServer.Answer(type: "image/png", headers: ["Cache-Control": "private, max-age=3600"], body: file)
    }

    private func table(_ q: WebServer.Question) async -> WebServer.Answer {
        guard let feed = model?.spotter.camera.feed, let picture = await pictures.next(after: Int(q.number("after") ?? 0), width: min(1920, max(480, Int(q.number("w") ?? 1280))), of: feed) else {
            // Without a camera the answer would come at once, and the next question too.
            if model?.spotter.camera.feed == nil { await bell.wait(atMost: .seconds(1)) }
            return WebServer.Answer(status: 204)
        }
        return WebServer.Answer(type: "image/jpeg", headers: ["X-Number": "\(picture.number)"], body: picture.file)
    }

    // MARK: What the fingers do

    /// Something that somebody has done on the page.
    private struct Wish: Decodable {
        let what: String
        /// Which browser this is.
        var me: String?
        var page: Int?
        /// A place on the page, in its points from the top left, or on the table, in shares of the picture as the camera takes it.
        var x: Double?, y: Double?
        /// How far beside a piece still counts.
        var slack: Double?
        /// A light, a question, a part, or something else that has a number.
        var id: Int?, part: Int?
        var name: String?
        var isOn: Bool?
    }

    /// A piece on the page that somebody points at.
    private struct Piece: Encodable {
        let outline: String, title: String, detail: String
    }

    private struct Reply: Encodable {
        var piece: Piece?
        /// If the manual does not tell for sure which part a piece is, somebody has to say so.
        var question: Question?
        struct Question: Encodable { let id: Int, piece: Piece, likely: [WebState.Part], others: [WebState.Part] }
    }

    private func obey(_ wish: Wish) -> WebServer.Answer {
        guard let model else { return .problem(404) }
        let spotter = model.spotter, reader = model.reader
        // What was meant for a page that is no longer open counts for nothing.
        let hit = wish.x.flatMap { x in wish.y.flatMap { y in reader.flatMap { r in r.page == wish.page ? r.hit(webPoint: CGPoint(x: x, y: y), slack: min(12, max(0, wish.slack ?? 1.5))) : nil } } }
        let place = wish.x.flatMap { x in wish.y.map { SIMD2(Float(x), Float($0)) } }
        switch wish.what {
        case "show": if let n = wish.page { reader?.show(page: n) }
        case "point":
            point(at: hit)
            return Self.json(Reply(piece: hit.flatMap(piece)))
        case "leave": point(at: nil)
        case "pick":
            guard let reader, let hit, let piece = piece(hit) else { return Self.json(Reply()) }
            pointing?.cancel()
            guard let element = reader.element(of: hit) else { return Self.json(Reply(piece: piece, question: question(about: hit))) }
            model.look(for: reader.target(element, from: hit))
            return Self.json(Reply(piece: piece))
        case "answer":
            guard let reader, let id = wish.id, let hit = questions.removeValue(forKey: id), let part = wish.part, let elements = reader.pointer?.index.elements, elements.indices.contains(part) else { break }
            reader.remember(elements[part], for: hit)
            model.look(for: reader.target(elements[part], from: hit))
        case "correct":
            guard let hit = model.target?.hit else { break }
            model.look(for: nil)
            return Self.json(Reply(piece: piece(hit), question: question(about: hit)))
        case "putAway":
            pointing?.cancel()
            model.look(for: nil)
        case "lookAgain": spotter.lookAgain()
        case "wake": spotter.wake()
        case "turn": spotter.camera.turnPicture()
        case "flash": spotter.usesFlash = wish.isOn ?? true
        case "source": if let source = spotter.camera.sources.all.first(where: { $0.id == wish.name }) { spotter.choose(source) }
        case "sample": if let step = wish.id, abs(step) == 1 { spotter.showSample(step) }
        // While calibrating, as with the mouse
        case "mark": if spotter.isCalibrating, let place { spotter.report(at: place) }
        case "right": if spotter.isCalibrating, let light = spotter.lights.first(where: { $0.id == wish.id && $0.state != .taken }) { spotter.report(at: light.middle) }
        case "wrong": if spotter.isCalibrating, let light = spotter.lights.first(where: { $0.id == wish.id && $0.state != .taken }) { spotter.reject(light) }
        case "takeBack": spotter.withdrawReport()
        case "wrongTaken": spotter.rejectTaken()
        case "save": spotter.save()
        default: return .problem(400)
        }
        return WebServer.Answer(status: 204)
    }

    /// On its way over the page a finger crosses pieces that nobody wants to see.
    private func point(at hit: PiecePointer.Hit?) {
        pointing?.cancel()
        guard let hit else { model?.point(at: nil); return }
        pointing = Task { [weak self] in if (try? await Task.sleep(for: .milliseconds(90))) != nil { self?.model?.point(at: hit) } }
    }

    private func piece(_ hit: PiecePointer.Hit) -> Piece? {
        guard let reader = model?.reader, let outline = reader.webOutline(of: hit) else { return nil }
        let tag = reader.tag(for: hit, .fingers)
        return Piece(outline: outline, title: tag.title, detail: tag.detail)
    }

    private func question(about hit: PiecePointer.Hit) -> Reply.Question? {
        guard let pointer = model?.reader?.pointer, let piece = piece(hit) else { return nil }
        func parts(_ all: [ManualIndex.Element]) -> [WebState.Part] { all.map { WebState.Part(id: $0.id, name: $0.name) } }
        lastQuestion += 1
        // Nobody answers the old ones any more.
        questions = questions.filter { $0.key > lastQuestion - 20 }
        questions[lastQuestion] = hit
        return Reply.Question(id: lastQuestion, piece: piece, likely: parts(hit.candidates.map { pointer.index.elements[$0] }), others: parts(pointer.others(than: hit)))
    }
}

/// Wakes everybody who waits for news.
private final class Bell {
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:], last = 0

    func wait(atMost time: Duration) async {
        last += 1
        let me = last, end = Task { if (try? await Task.sleep(for: time)) != nil { waiting.removeValue(forKey: me)?.resume() } }
        await withCheckedContinuation { waiting[me] = $0 }
        end.cancel()
    }

    func ring() {
        let all = waiting.values
        waiting = [:]
        for one in all { one.resume() }
    }
}
#endif
