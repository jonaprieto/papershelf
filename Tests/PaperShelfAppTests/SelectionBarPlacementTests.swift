import XCTest
@testable import PaperShelf

final class SelectionBarPlacementTests: XCTestCase {
    private let bar = CGSize(width: 200, height: 40)
    private let pane = CGSize(width: 600, height: 800)

    func testTheBarSitsJustAboveTheSelectedLinesAndCentredOnThem() {
        let origin = selectionBarOrigin(bar: bar, selection: CGRect(x: 250, y: 400, width: 100, height: 30),
                                        pane: pane)
        XCTAssertEqual(origin, CGPoint(x: 200, y: 352))
    }

    func testWithNoRoomAboveItGoesBelowTheSelection() {
        let origin = selectionBarOrigin(bar: bar, selection: CGRect(x: 250, y: 20, width: 100, height: 30),
                                        pane: pane)
        XCTAssertEqual(origin.y, 58)
    }

    func testItStaysInsideThePaneAtEitherEdgeAndAtTheBottom() {
        XCTAssertEqual(selectionBarOrigin(bar: bar, selection: CGRect(x: 0, y: 400, width: 20, height: 30),
                                          pane: pane).x, 8)
        XCTAssertEqual(selectionBarOrigin(bar: bar, selection: CGRect(x: 580, y: 400, width: 20, height: 30),
                                          pane: pane).x, 392)
        XCTAssertEqual(selectionBarOrigin(bar: bar, selection: CGRect(x: 250, y: 0, width: 100, height: 790),
                                          pane: pane).y, 752)
    }
}
