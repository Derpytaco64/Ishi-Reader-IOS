import Foundation
import XCTest
@testable import IshiReader

/// Loads the scrubbed server captures in `Tests/Fixtures`.
///
/// Resolved from `#filePath` rather than a bundle resource. These tests only ever run on the
/// Simulator, which shares the host filesystem, and the snapshot target already proves this works
/// on the CI runner. The trade-off is that a moved directory would break every lookup, so
/// `FixtureInventoryTests` asserts the directory is found and holds the expected number of files:
/// a broken path fails loudly instead of quietly turning the whole decode suite into a no-op.
enum Fixture {
    static let directory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Tests/IshiReaderTests
        .deletingLastPathComponent()   // Tests
        .appendingPathComponent("Fixtures")

    static func data(
        _ name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> Data {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("Fixture \(name) not found at \(url.path)", file: file, line: line)
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    static func decode<T: Decodable>(
        _ type: T.Type,
        from name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> T {
        let data = try data(name, file: file, line: line)
        do {
            return try IshiJSON.decode(type, from: data)
        } catch {
            XCTFail("\(name) failed to decode as \(type): \(error)", file: file, line: line)
            throw error
        }
    }

    /// Every JSON capture in the directory, as filenames.
    static func allJSONNames() throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") }
            .sorted()
    }
}
