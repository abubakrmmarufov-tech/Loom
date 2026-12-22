import Foundation
import XCTest
@testable import LoomDesktop

final class ImageFileTests: XCTestCase {
    func testIconManifestRecognizesSVGExtensionsWithoutChangingTheFilename() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["lower": "Icon.svg", "upper": "Upper.SVG", "mixed": "Mixed.sVg"]
        let svg = Data(#"<svg width="9" height="7" viewBox="0 0 9 7"><path d="M0 0H9V7Z"/></svg>"#.utf8)
        for file in names.values { try svg.write(to: folder.appendingPathComponent(file)) }
        let manifest = names.mapValues { ["file": $0] }
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("icons.json"))

        let images = try Images(icons: folder, media: nil)
        for name in names.keys.sorted() {
            guard case let .vector(vector, _)? = images.art(name) else {
                XCTFail("Expected vector icon for \(name)")
                continue
            }
            XCTAssertEqual(vector.size, CGSize(width: 9, height: 7))
        }
    }
}
