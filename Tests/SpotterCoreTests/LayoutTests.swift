import XCTest
@testable import SpotterCore

final class GridPlanTests: XCTestCase {
    let chrome = 128.0

    /// Height a plan's tiles take, so tests can check they really fit.
    func usedHeight(_ p: GridPlan, count: Int) -> Double {
        let rows = Double((count + p.columns - 1) / p.columns)
        return rows * ((p.tileWidth - 24) * 9 / 16 + chrome) + (rows - 1) * 14
    }

    func testThreeCamerasSideBySideInAWideWindow() {
        let p = GridPlan.best(count: 3, width: 1400, height: 520, chrome: chrome)
        XCTAssertEqual(p.columns, 3)
        XCTAssertTrue(p.fits)
        XCTAssertLessThanOrEqual(usedHeight(p, count: 3), 520)
        XCTAssertLessThanOrEqual(3 * p.tileWidth + 28, 1400)
    }

    func testTallWindowStacksTiles() {
        let p = GridPlan.best(count: 3, width: 900, height: 1500, chrome: chrome)
        XCTAssertLessThan(p.columns, 3)
        XCTAssertTrue(p.fits)
        XCTAssertLessThanOrEqual(usedHeight(p, count: 3), 1500)
    }

    func testFourCamerasMakeTwoByTwoInABigSquareishSpace() {
        let p = GridPlan.best(count: 4, width: 1400, height: 900, chrome: chrome)
        XCTAssertEqual(p.columns, 2)
        XCTAssertTrue(p.fits)
    }

    func testTinyWindowScrollsInsteadOfShrinkingTooFar() {
        let p = GridPlan.best(count: 3, width: 780, height: 200, chrome: chrome)
        XCTAssertFalse(p.fits)
        XCTAssertGreaterThanOrEqual(p.tileWidth, 220)
        XCTAssertLessThanOrEqual(Double(p.columns) * p.tileWidth + Double(p.columns - 1) * 14, 780)
    }

    func testNarrowerThanOneTileStillFitsTheWidth() {
        let p = GridPlan.best(count: 2, width: 200, height: 300, chrome: chrome)
        XCTAssertEqual(p.columns, 1)
        XCTAssertEqual(p.tileWidth, 200)
    }

    func testNoCameras() {
        XCTAssertTrue(GridPlan.best(count: 0, width: 800, height: 600, chrome: chrome).fits)
    }
}
