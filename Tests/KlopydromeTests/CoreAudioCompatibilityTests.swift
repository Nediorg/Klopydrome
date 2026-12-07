import XCTest
@testable import Klopydrome

final class CoreAudioCompatibilityTests: XCTestCase {
    func testCFStringFromCStrCreatesUTF8String() {
        let output = "BuiltInHeadphoneOutputDevice".withCString { cfstrFromCStr($0) }

        XCTAssertEqual(output as String?, "BuiltInHeadphoneOutputDevice")
    }
}
