import XCTest
@testable import HealthyMac

final class TreemapTests: XCTestCase {
    private let frame = CGRect(x: 10, y: 20, width: 800, height: 500)

    private func area(_ r: CGRect) -> Double { Double(r.width * r.height) }

    func testAreasFollowValuesAndFillTheFrame() {
        let values: [Double] = [131, 69, 57, 55, 39, 37, 26, 23, 10, 6, 4, 4]
        let rects = Treemap.layout(values, in: frame)
        XCTAssertEqual(rects.count, values.count)
        let total = values.reduce(0, +)
        for (value, rect) in zip(values, rects) {
            XCTAssertEqual(area(rect) / area(frame), value / total, accuracy: 1e-9)
        }
        XCTAssertEqual(rects.reduce(0) { $0 + area($1) }, area(frame), accuracy: 1e-6)
    }

    func testTilesStayInsideAndDoNotOverlap() {
        let values: [Double] = [50, 30, 20, 12, 8, 5, 3, 2, 1, 1, 0.5]
        let rects = Treemap.layout(values, in: frame)
        let bounds = frame.insetBy(dx: -1e-6, dy: -1e-6)
        for rect in rects { XCTAssertTrue(bounds.contains(rect), "\(rect)") }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let overlap = rects[i].intersection(rects[j])
                XCTAssertTrue(overlap.isNull || area(overlap) < 1e-6, "\(i) and \(j) overlap")
            }
        }
    }

    func testTilesAreReasonablySquare() {
        // Equal values in a wide frame must not become thin strips.
        let rects = Treemap.layout(Array(repeating: 1, count: 12), in: frame)
        for rect in rects {
            let ratio = max(rect.width / rect.height, rect.height / rect.width)
            XCTAssertLessThan(ratio, 3, "\(rect)")
        }
    }

    func testSingleValueTakesEverything() {
        let rect = Treemap.layout([42], in: frame)[0]
        XCTAssertEqual(rect.minX, frame.minX, accuracy: 1e-6)
        XCTAssertEqual(rect.minY, frame.minY, accuracy: 1e-6)
        XCTAssertEqual(rect.width, frame.width, accuracy: 1e-6)
        XCTAssertEqual(rect.height, frame.height, accuracy: 1e-6)
    }

    func testDegenerateInput() {
        XCTAssertTrue(Treemap.layout([], in: frame).isEmpty)
        XCTAssertEqual(Treemap.layout([0, 0], in: frame), [.zero, .zero])
        XCTAssertEqual(Treemap.layout([1, 2], in: .zero), [.zero, .zero])
        // Zero and negative entries get nothing; the others share the whole frame.
        let rects = Treemap.layout([3, 0, -5, 1], in: frame)
        XCTAssertEqual(area(rects[1]), 0)
        XCTAssertEqual(area(rects[2]), 0)
        XCTAssertEqual(area(rects[0]) + area(rects[3]), area(frame), accuracy: 1e-6)
    }
}
