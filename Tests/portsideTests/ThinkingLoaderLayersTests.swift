import AppKit
import XCTest
@testable import portside

@MainActor
final class ThinkingLoaderLayersTests: XCTestCase {
    private func view(_ style: ThinkingLoader.Style) -> ThinkingLoaderLayerView {
        let view = ThinkingLoaderLayerView()
        view.show(.init(style: style, size: CGSize(width: 18, height: 16), color: .white, frameRate: 24))
        return view
    }

    func testEveryMovingStyleLoopsForever() throws {
        for (style, layers, moving) in [(ThinkingLoader.Style.ship, 2, 3), (.wheel, 1, 1), (.snakeBoxes, 6, 6)] {
            let parts = try XCTUnwrap(view(style).root.sublayers)
            XCTAssertEqual(parts.count, layers, style.title)
            let loops = parts.flatMap { part in (part.animationKeys() ?? []).compactMap { part.animation(forKey: $0) } }
            XCTAssertEqual(loops.count, moving, style.title)
            XCTAssertTrue(loops.allSatisfy { $0.repeatCount == .infinity && $0.preferredFrameRateRange.maximum == 24 }, style.title)
        }
    }

    func testLoopsEndWhereTheyBegin() throws {
        let boat = try XCTUnwrap(view(.ship).root.sublayers?.last)
        for key in try XCTUnwrap(boat.animationKeys()) {
            let values = try XCTUnwrap((boat.animation(forKey: key) as? CAKeyframeAnimation)?.values as? [Double])
            XCTAssertEqual(try XCTUnwrap(values.first), try XCTUnwrap(values.last), accuracy: 0.0001, key)
        }
    }
}
