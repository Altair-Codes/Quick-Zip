import ArchiveCore
import Foundation
import XCTest

final class P0ProbeTests: XCTestCase {
    func testEngineVersionsLocked() {
        let versions = ArchiveEngine.versions()
        XCTAssertTrue(versions.libarchive.contains("3.8.12"), "Expected libarchive 3.8.12, got \(versions.libarchive)")
        XCTAssertTrue(versions.liblzma.contains("5.8.5"), "Expected liblzma 5.8.5, got \(versions.liblzma)")
    }
}
