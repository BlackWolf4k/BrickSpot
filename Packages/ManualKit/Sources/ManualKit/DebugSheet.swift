#if os(macOS) && !RELEASE
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws rows of labelled pictures into a PNG, for checking detection results by eye.
final class DebugSheet {
    struct Cell { let image: CGImage?; let caption: String }
    private var rows: [[Cell]] = []
    let cell: CGSize
    init(cell: CGSize = CGSize(width: 190, height: 130)) { self.cell = cell }
    func add(_ row: [Cell]) { rows.append(row) }

    func write(to url: URL, columnsOfRows: Int = 1) {
        let perRow = rows.map(\.count).max() ?? 1
        let lines = (rows.count + columnsOfRows - 1) / columnsOfRows
        let width = Int(cell.width) * perRow * columnsOfRows, height = Int(cell.height) * lines
        guard width > 0, height > 0, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (i, row) in rows.enumerated() {
            let block = i / lines, line = i % lines
            for (j, c) in row.enumerated() {
                let x = CGFloat(block * perRow + j) * cell.width, y = CGFloat(height) - CGFloat(line + 1) * cell.height
                if let image = c.image {
                    let area = CGRect(x: x + 4, y: y + 18, width: cell.width - 8, height: cell.height - 22)
                    let k = min(area.width / CGFloat(image.width), area.height / CGFloat(image.height), 4)
                    let w = CGFloat(image.width) * k, h = CGFloat(image.height) * k
                    ctx.interpolationQuality = .none
                    ctx.draw(image, in: CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h))
                }
                (c.caption as NSString).draw(at: CGPoint(x: x + 4, y: y + 3), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black])
            }
        }
        NSGraphicsContext.current = nil
        guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
#endif
