import XCTest
@testable import TunaAcme

final class AcmeExtensionTests: XCTestCase {
  func testItemsURL() {
    XCTAssertEqual(AcmeClient().itemsURL().lastPathComponent, "items")
  }
}
