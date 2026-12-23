import XCTest
@testable import LoomCompiler

final class ArgumentErrorLocationTests: XCTestCase {
    private func diagnostic(_ source: String) -> String {
        do {
            _ = try LoomCompiler.compile(source)
            return "compiled"
        } catch {
            return "\(error)"
        }
    }

    func testAWrongArgumentIsReportedOnItsOwnLine() {
        let cases = [
            ("""
            VStack {
                Toggle(
                    value: true,
                    labl: "Sound"
                )
            }
            """, "4:9: unknown argument labl"),
            ("""
            component Row(title: string, value = "") { Text(title + value) }
            Row(
                title: "Name",
                valu: "Ann"
            )
            """, "4:5: unknown parameter valu for Row"),
            ("""
            component Row(title: string, count: int) { Text(title + str(count)) }
            Row(
                title: "Chats",
                count: "three"
            )
            """, "4:5: expected int, got string"),
            ("""
            Text("Name")
                .frame(
                    width: 100,
                    hieght: 20
                )
            """, "4:9: unknown modifier argument .frame(hieght:)"),
            ("""
            Chart(
                type: .line,
                series: [],
                dualAxes: true
            )
            """, "4:5: unknown argument dualAxes"),
            ("""
            Physics(
                gravity: [0, 900],
                bound: true
            ) { Rect() }
            """, "3:5: unknown Physics argument bound"),
            ("""
            Physics {
                Rect().body(
                    .dynamic,
                    frction: 0.2
                )
            }
            """, "4:9: unknown body argument frction"),
            ("""
            Scene3D(
                camera: .perspective(fov: 40),
                shadow: false
            ) { Light(.ambient) }
            """, "3:5: unknown Scene3D argument shadow"),
            ("""
            pixels hero(
                palette: ["x": "#ff0000"],
                sise: [2, 1],
                data: "xx"
            )
            spritesheet walk(image: "hero", frame: [1, 1])
            Sprite("walk")
            """, "3:5: unknown pixels argument sise"),
        ]
        for (source, expected) in cases {
            let found = diagnostic(source)
            XCTAssertTrue(found.hasPrefix(expected), "\(found), expected \(expected)")
        }
    }
}
