import XCTest
@testable import LoomCompiler

final class StateRenameTests: XCTestCase {
    private func rename(_ name: String, in source: String) throws -> String {
        let result = try LoomElementSource.edit(source, ["op": "rename", "from": name, "toName": "renamed"])
        _ = try LoomCompiler.compile(result)
        return result
    }

    func testFunctionCallsKeepTheirName() throws {
        let source = "state items = [1, 2]\nstate count = 3\nText(str(count(items) + count))"
        XCTAssertEqual(try rename("count", in: source), "state items = [1, 2]\nstate renamed = 3\nText(str(count(items) + renamed))")
        let interpolated = "state items = [1, 2]\nstate count = 3\nText(\"\\(count(items))\").opacity(count)"
        XCTAssertEqual(try rename("count", in: interpolated), "state items = [1, 2]\nstate renamed = 3\nText(\"\\(count(items))\").opacity(renamed)")
        XCTAssertThrowsError(try rename("count", in: "state count = 3\nText(\"\\(count)\")"))
    }

    func testHandlersAndMetaKeepTheirNameWhileRequirementsFollowTheState() throws {
        for handler in ["on refresh", "on refresh()"] {
            let source = "state refresh = 0\n\(handler) { refresh += 1 }\nText(str(refresh))"
            XCTAssertEqual(try rename("refresh", in: source), "state renamed = 0\n\(handler) { renamed += 1 }\nText(str(renamed))")
        }
        XCTAssertEqual(try rename("button", in: "meta button = \"Done\"\nstate button = 1\nText(str(button))"),
                       "meta button = \"Done\"\nstate renamed = 1\nText(str(renamed))")
        XCTAssertEqual(try rename("camera", in: "requires camera\nstate camera = 1\nText(str(camera))"),
                       "requires renamed\nstate renamed = 1\nText(str(renamed))")
    }

    func testKeywordsStayWhenAStateHasTheirName() throws {
        let documents = [
            ("on", "state on = false\non show() { on = true }\nToggle(isOn: $on)",
             "state renamed = false\non show() { renamed = true }\nToggle(isOn: $renamed)"),
            ("title", "import time\ntitle \"Clock\"\nstate title = \"Noon\"\nText(title)",
             "import time\ntitle \"Clock\"\nstate renamed = \"Noon\"\nText(renamed)"),
            ("key", "state key = \"b\"\nVStack { for item in [\"a\", \"b\"] key item { Text(item == key ? \"on\" : \"off\") } }",
             "state renamed = \"b\"\nVStack { for item in [\"a\", \"b\"] key item { Text(item == renamed ? \"on\" : \"off\") } }"),
            ("content", "state content = \"Hi\"\ncomponent Card() { VStack { content }.padding(8) }\nCard { Text(content) }",
             "state renamed = \"Hi\"\ncomponent Card() { VStack { content }.padding(8) }\nCard { Text(renamed) }"),
            ("from", "import time\nstate from = 0 from time.now(1000)\nText(str(from))",
             "import time\nstate renamed = 0 from time.now(1000)\nText(str(renamed))"),
            ("animate", "state animate = 0\nfunc bump() { let step = 2 animate { animate += step } }\nText(str(animate)).onTap { bump() }",
             "state renamed = 0\nfunc bump() { let step = 2 animate { renamed += step } }\nText(str(renamed)).onTap { bump() }"),
            ("error", "state error = \"\"\non load() { try { await fetch() } catch error { emit(\"failed\", error) } }\nasync func fetch() { emit(\"start\") }\nText(error)",
             "state renamed = \"\"\non load() { try { await fetch() } catch renamed { emit(\"failed\", renamed) } }\nasync func fetch() { emit(\"start\") }\nText(renamed)"),
        ]
        for (name, source, expected) in documents {
            XCTAssertEqual(try rename(name, in: source), expected)
        }
    }

    func testEventValuesKeepTheirName() throws {
        let documents = [
            ("hovering", ".onHover { hovering = hovering }", ".onHover { renamed = hovering }"),
            ("focused", ".onFocus { if focused { focused = false } else { emit(\"left\", focused) } }", ".onFocus { if focused { renamed = false } else { emit(\"left\", focused) } }"),
            ("phase", ".onSwipeDrag { phase = phase }", ".onSwipeDrag { renamed = phase }"),
            ("oldValue", ".onChange { oldValue = newValue }", ".onChange { renamed = newValue }"),
            ("oldValue", ".onChange(of: oldValue) { emit(\"was\", oldValue) }", ".onChange(of: renamed) { emit(\"was\", oldValue) }"),
            ("dx", ".onDrag { dx = max(dx, 4) }.offset(x: dx)", ".onDrag { renamed = max(dx, 4) }.offset(x: renamed)"),
        ]
        for (name, modifiers, expected) in documents {
            XCTAssertEqual(try rename(name, in: "state \(name) = 0\nText(\"a\")\(modifiers)"), "state renamed = 0\nText(\"a\")\(expected)")
        }
        let loop = "state from = 0\nVStack { for item in [1, 2] key item { Text(str(item)) }.onMove { from = from } }"
        XCTAssertEqual(try rename("from", in: loop), "state renamed = 0\nVStack { for item in [1, 2] key item { Text(str(item)) }.onMove { renamed = from } }")
    }

    func testStateMixedWithAnEventValueRefusesTheRename() {
        XCTAssertThrowsError(try rename("x", in: "state x = 0\nText(\"a\").onDrag { x += dx }"))
        XCTAssertThrowsError(try LoomElementSource.edit("state last = 0\nText(\"a\").onDrag { emit(\"moved\", last, dx) }", ["op": "rename", "from": "last", "toName": "x"]))
        XCTAssertNoThrow(try LoomElementSource.edit("state last = 0\nText(\"a\").onDrag { last = dx }", ["op": "rename", "from": "last", "toName": "x"]))
    }

    func testLibrariesSlotsAndShadersKeepTheirName() throws {
        XCTAssertEqual(try rename("time", in: "import time\nstate time = 0 from time.now(1000)\non wait() { await time.sleep(1); emit(\"at\", time) }\nText(str(time))"),
                       "import time\nstate renamed = 0 from time.now(1000)\non wait() { await time.sleep(1); emit(\"at\", renamed) }\nText(str(renamed))")
        XCTAssertEqual(try rename("header", in: "state header = \"Hi\"\ncomponent Panel() { VStack { slot header { Text(\"None\") } } }\nPanel { slot header { Text(header) } }"),
                       "state renamed = \"Hi\"\ncomponent Panel() { VStack { slot header { Text(\"None\") } } }\nPanel { slot header { Text(renamed) } }")
        let shader = "shader wave \"\"\"\nLOOM_COLOR_EFFECT(wave) { return color; }\n\"\"\"\n"
        XCTAssertEqual(try rename("wave", in: "state wave = true\n\(shader)Rect().shader(\"wave\", animated: wave)"),
                       "state renamed = true\n\(shader)Rect().shader(\"wave\", animated: renamed)")
    }

    func testConstantOfTheDocumentIsRenamed() throws {
        XCTAssertEqual(try rename("inset", in: "let inset = 12\nVStack { let gap = inset / 2 Text(\"a\").padding(gap) }.padding(inset)"),
                       "let renamed = 12\nVStack { let gap = renamed / 2 Text(\"a\").padding(gap) }.padding(renamed)")
        XCTAssertThrowsError(try rename("inset", in: "let inset = 12\nVStack { let inset = 4 Text(\"a\").padding(inset) }"))
    }

    func testEnumCasesKeepTheirName() throws {
        let source = "enum Tab { all, unread }\nstate unread = 3\nstate tab: Tab = .unread\nText(tab == Tab.unread ? str(unread) : \"\")"
        XCTAssertEqual(try rename("unread", in: source),
                       "enum Tab { all, unread }\nstate renamed = 3\nstate tab: Tab = .unread\nText(tab == Tab.unread ? str(renamed) : \"\")")
    }

    func testTypeWithTheNameOfTheStateIsRenamedWithItsAnnotations() throws {
        XCTAssertEqual(try rename("tab", in: "enum tab { all, unread }\nstate tab: tab = .all\nText(tab == .all ? \"a\" : \"b\")"),
                       "enum renamed { all, unread }\nstate renamed: renamed = .all\nText(renamed == .all ? \"a\" : \"b\")")
        XCTAssertEqual(try rename("item", in: "type item { note: string }\ntype pair { first: item, item: int }\nstate item: item = [\"note\": \"a\"]\nText(item.note)"),
                       "type renamed { note: string }\ntype pair { first: renamed, item: int }\nstate renamed: renamed = [\"note\": \"a\"]\nText(renamed.note)")
    }

    func testComponentWithTheNameOfTheStateRefusesTheRename() {
        XCTAssertThrowsError(try rename("badge", in: "component badge { Text(\"new\") }\nstate badge = 1\nVStack { badge(); Text(str(badge)) }"))
    }

    func testAnnotatedFunctionParameterIsNotTurnedIntoTheState() throws {
        let source = "state count = 3\nfunc twice(count: int) = count * 2\nText(str(twice(4) + count))"
        XCTAssertThrowsError(try rename("count", in: source))
        XCTAssertEqual(try rename("count", in: "state count = 3\nfunc twice(count) = count * 2\nText(str(twice(4) + count))"),
                       "state renamed = 3\nfunc twice(renamed) = renamed * 2\nText(str(twice(4) + renamed))")
    }
}
