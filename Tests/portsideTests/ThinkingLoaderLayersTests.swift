import AppKit
import XCTest
@testable import portside

@MainActor
final class ThinkingLoaderLayersTests: XCTestCase {
    private func view(_ art: LoopingArt) -> ThinkingLoaderLayerView {
        let view = ThinkingLoaderLayerView()
        view.show(.init(art: art, size: CGSize(width: 18, height: 16), color: .white, frameRate: 24))
        return view
    }

    func testEveryMovingStyleLoopsForever() throws {
        let all: [(LoopingArt, Int, Int)] = [(.loader(.ship), 2, 3), (.loader(.wheel), 1, 1), (.loader(.snakeBoxes), 6, 6),
                                             (.loader(.dots), 3, 6), (.bars, 4, 4), (.ring(lineWidth: 2), 2, 1)]
        for (art, layers, moving) in all {
            let parts = try XCTUnwrap(view(art).root.sublayers)
            XCTAssertEqual(parts.count, layers, "\(art)")
            let loops = parts.flatMap { part in (part.animationKeys() ?? []).compactMap { part.animation(forKey: $0) } }
            XCTAssertEqual(loops.count, moving, "\(art)")
            XCTAssertTrue(loops.allSatisfy { $0.repeatCount == .infinity && $0.preferredFrameRateRange.maximum == 24 }, "\(art)")
        }
    }

    func testLoopsEndWhereTheyBegin() throws {
        let boat = try XCTUnwrap(view(.loader(.ship)).root.sublayers?.last)
        for key in try XCTUnwrap(boat.animationKeys()) {
            let values = try XCTUnwrap((boat.animation(forKey: key) as? CAKeyframeAnimation)?.values as? [Double])
            XCTAssertEqual(try XCTUnwrap(values.first), try XCTUnwrap(values.last), accuracy: 0.0001, key)
        }
    }
}
