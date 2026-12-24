import AppKit
import XCTest
@testable import portside

/// The bouncing icon carries its tile's badge (issue #106).
@MainActor
final class LaunchBounceBadgeTests: XCTestCase {
    private let icon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        rect.fill()
        return true
    }
    private let badge = BounceBadge(text: "3", style: BadgeStyle(fill: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)))

    func testBadgeSitsInTheTopTrailingCorner() throws {
        let image = try bitmap(badge: badge, pixels: 128)
        let red = redPixels(image)
        XCTAssertFalse(red.isEmpty)
        XCTAssertTrue(red.allSatisfy { $0.x > 64 && $0.y < 64 }, "only in the top trailing quarter")
        XCTAssertEqual(red.map(\.x).max() ?? 0, 127, accuracy: 1)
        XCTAssertEqual(red.map(\.y).min() ?? 99, 0, accuracy: 1)
    }

    func testNoBadgeDrawsOnlyTheIcon() throws {
        XCTAssertTrue(redPixels(try bitmap(badge: nil, pixels: 128)).isEmpty)
    }

    func testBadgeScalesWithAMagnifiedIcon() throws {
        let normal = redPixels(try bitmap(badge: badge, pixels: 128))
        let magnified = redPixels(try bitmap(badge: badge, pixels: 256))
        let height = { (points: [(x: Int, y: Int)]) in Double(points.map(\.y).max() ?? 0) + 1 }
        XCTAssertEqual(height(magnified), height(normal) * 2, accuracy: 2)
    }

    private func bitmap(badge: BounceBadge?, pixels: Int) throws -> NSBitmapImageRep {
        let image = try XCTUnwrap(LaunchBouncer.bitmap(icon: icon, badge: badge, tileSize: 64, pixels: pixels))
        XCTAssertEqual(image.width, pixels)
        return NSBitmapImageRep(cgImage: image)
    }

    /// Row 0 is the top.
    private func redPixels(_ image: NSBitmapImageRep) -> [(x: Int, y: Int)] {
        var found: [(x: Int, y: Int)] = []
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let c = image.colorAt(x: x, y: y) else { continue }
                if c.redComponent > 0.8, c.greenComponent < 0.3, c.blueComponent < 0.3 { found.append((x, y)) }
            }
        }
        return found
    }
}
