import Foundation
import simd

/// Where the picture changes, how much, and in which direction.
struct EdgeMap: Sendable {
    let width: Int, height: Int
    /// Change per pixel in doublings of brightness, in the colour channel that changes most.
    let strength: Field<Float>
    /// Unit vector towards the brighter side.
    let direction: Field<SIMD2<Float>>
    /// 0 to 1: how clear a line runs through a pixel; only the crest of each line counts.
    let lines: Field<Float>

    /// From barely visible to a clear edge, in doublings of brightness per pixel.
    private static let faint: Float = 0.03, clear: Float = 0.30

    init(_ s: TableScene) {
        width = s.width; height = s.height
        let n = width * height, size = SIMD2(UInt32(width), UInt32(height)), grid = (width, height), soft = Field<SIMD4<Float>>(n)
        strength = Field(n); direction = Field(n); lines = Field(n)
        Graphics.shared.run([
            .init("soften", [s.colors, soft], size, over: grid),
            .init("edges", [soft, direction, strength], size, over: grid),
            .init("lines", [direction, strength, lines], size, SIMD2(Self.faint, Self.clear), over: grid),
        ])
    }
}

extension Parallel {
    /// Fills an array row by row on all cores.
    static func rows<T: Sendable>(_ count: Int, _ out: inout [T], _ width: Int, _ body: @Sendable (Int, UnsafeMutablePointer<T>) -> Void) {
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: count) { body($0, base + $0 * width) }
        }
    }
}
