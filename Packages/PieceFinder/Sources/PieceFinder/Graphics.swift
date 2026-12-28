import Foundation
import Metal

/// The graphics processor. What has to be done for every pixel, it does ten to twenty times as fast as all cores of the processor together.
final class Graphics: @unchecked Sendable {
    static let shared = Graphics()

    /// One program that runs over a grid of points.
    struct Step {
        fileprivate let program: String, fields: [any GraphicsField], numbers: [Data], grid: MTLSize, group: Int?

        /// The program gets the fields and then the numbers, in the order given. With `group`, every point of the grid is worked on by that many
        /// threads together.
        init<each Number>(_ program: String, _ fields: [any GraphicsField], _ numbers: repeat each Number, over grid: (Int, Int), _ depth: Int = 1, group: Int? = nil) {
            var all: [Data] = []
            repeat all.append(Self.bytes(each numbers))
            self.program = program; self.fields = fields; self.numbers = all; self.group = group
            self.grid = MTLSize(width: grid.0, height: grid.1, depth: depth)
        }

        /// With the empty bytes at the end that the program counts, too.
        private static func bytes<Number>(_ n: Number) -> Data { withUnsafeBytes(of: n) { Data($0) + Data(count: MemoryLayout<Number>.stride - MemoryLayout<Number>.size) } }
    }

    private let device: any MTLDevice, queue: any MTLCommandQueue, programs: [String: any MTLComputePipelineState]
    /// Memory that nobody needs right now, the oldest first. Getting new memory takes longer than most programs run.
    private var spare: [any MTLBuffer] = []
    private let lock = NSLock()
    private static let mostSpare = 160_000_000

    private init() {
        // Every Mac that this runs on has one, or it could not show a window either.
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        let library = try! device.makeLibrary(source: Programs.source, options: nil), device = device
        programs = Dictionary(uniqueKeysWithValues: library.functionNames.map { ($0, try! device.makeComputePipelineState(function: library.makeFunction(name: $0)!)) })
    }

    /// Runs the steps one after the other and waits until they are done. `isLong` lets the screen have its turn after each of them.
    func run(_ steps: [Step], isLong: Bool = false) {
        // It may be taken away for a moment, for example when the Mac goes to sleep.
        for _ in 0..<3 {
            if attempt(isLong ? steps.map { [$0] } : [steps]) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Whether everything went well.
    private func attempt(_ parts: [[Step]]) -> Bool {
        let all = parts.filter { !$0.isEmpty }.map { steps -> any MTLCommandBuffer in
            let work = queue.makeCommandBuffer()!, encoder = work.makeComputeCommandEncoder()!
            for s in steps {
                let program = programs[s.program]!
                encoder.setComputePipelineState(program)
                for (i, f) in s.fields.enumerated() { encoder.setBuffer(f.buffer, offset: 0, index: i) }
                for (i, n) in s.numbers.enumerated() { n.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: s.fields.count + i) } }
                if let group = s.group { encoder.dispatchThreadgroups(s.grid, threadsPerThreadgroup: MTLSize(width: group, height: 1, depth: 1)) } else {
                    let w = program.threadExecutionWidth
                    encoder.dispatchThreads(s.grid, threadsPerThreadgroup: MTLSize(width: w, height: max(1, min(s.grid.height, program.maxTotalThreadsPerThreadgroup / w)), depth: 1))
                }
            }
            encoder.endEncoding()
            work.commit()
            return work
        }
        all.last?.waitUntilCompleted()
        return all.allSatisfy { $0.status == .completed }
    }

    /// Memory with undefined content.
    fileprivate func memory(_ length: Int) -> any MTLBuffer {
        let length = max(16, length)
        if let known = lock.withLock({ spare.lastIndex { $0.length == length }.map { spare.remove(at: $0) } }) { return known }
        return device.makeBuffer(length: length, options: .storageModeShared)!
    }

    fileprivate func giveBack(_ buffer: any MTLBuffer) {
        lock.withLock {
            spare.append(buffer)
            while spare.reduce(0, { $0 + $1.length }) > Self.mostSpare { spare.removeFirst() }
        }
    }
}

/// A `Field` of any kind of value.
protocol GraphicsField { var buffer: any MTLBuffer { get } }

/// A long list of numbers in memory that the processor and the graphics processor share, so that nothing has to be copied.
struct Field<Value: Sendable>: GraphicsField, @unchecked Sendable {
    /// Goes back when nobody needs it any more.
    private final class Memory {
        let buffer: any MTLBuffer
        init(_ length: Int) { buffer = Graphics.shared.memory(length) }
        deinit { Graphics.shared.giveBack(buffer) }
    }
    private let memory: Memory, start: UnsafeMutablePointer<Value>
    let count: Int

    var buffer: any MTLBuffer { memory.buffer }

    /// Room for so many values, which a program of the graphics processor has to fill in.
    init(_ count: Int) {
        self.count = count
        memory = Memory(count * MemoryLayout<Value>.stride)
        start = memory.buffer.contents().assumingMemoryBound(to: Value.self)
    }

    init(_ values: [Value]) {
        self.init(values.count)
        values.withUnsafeBufferPointer { if let from = $0.baseAddress { start.update(from: from, count: $0.count) } }
    }

    @inline(__always) subscript(_ i: Int) -> Value { withExtendedLifetime(memory) { start[i] } }

    /// The memory itself, which is only there as long as this runs.
    @inline(__always) func withPointer<T>(_ body: (UnsafePointer<Value>) -> T) -> T { withExtendedLifetime(memory) { body(start) } }
}
