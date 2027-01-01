import XCTest

/// Apple refuses an upload without these
final class UploadTests: XCTestCase {
    func testHasAnIconAndAPrivacyManifest() {
        let bundle = Bundle.main
        XCTAssertNotNil(bundle.object(forInfoDictionaryKey: "CFBundleIcons"))
        XCTAssertNotNil(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
    }
}
