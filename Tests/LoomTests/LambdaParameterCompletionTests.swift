import LoomCore
import XCTest
@testable import LoomCompiler

final class LambdaParameterCompletionTests: XCTestCase {
    private let source = """
    type Person { name: string, online: bool }
    state people: [Person] = []
    state person: [string] = []
    state failure = "none"
    async func refresh() { emit("refresh") }
    on load() {
        try { await refresh() } catch failure { emit("failed", failure) }
        emit("done", failure)
    }
    VStack {
        Text(join(map(filter(people, person => person.online), person => person.name), ", "))
        Text(str(reduce(people, 0, (total, person, place) => total + place)))
        let greeting = person => "Hello " + person.name
        Text(str(count(person)) + greeting(first(people)))
        Text(join(map(person, time => time.upper()), ","))
    }
    """

    private func offset(of name: String, in context: String) -> Int {
        let text = source as NSString
        return text.range(of: name, options: .backwards, range: text.range(of: context)).location
    }

    func testParametersAndCaughtErrorsAreOfferedWhereTheyAreBound() throws {
        XCTAssertNoThrow(try LoomCompiler.compile(source))
        let symbols = DocumentSymbols.scan(source)
        func names(_ name: String, in context: String) -> [String] {
            symbols.localsInScope(at: offset(of: name, in: context)).map(\.name)
        }
        XCTAssertEqual(names("person", in: "person => person.online"), ["person"])
        XCTAssertEqual(names("person", in: "person => person.name)"), ["person"])
        XCTAssertEqual(names("total", in: "=> total + place"), ["total", "person", "place"])
        XCTAssertEqual(names("person", in: "\"Hello \" + person.name"), ["greeting", "person"])
        XCTAssertEqual(names("person", in: "str(count(person))"), ["greeting"])
        XCTAssertEqual(names("failure", in: "\"failed\", failure"), ["failure"])
        XCTAssertEqual(names("failure", in: "\"done\", failure"), [])
    }

    func testAParameterHidesTheStateOrLibraryWithItsName() throws {
        let data = LoomCompletionData()
        func labels(after context: String) -> [String] {
            let text = source as NSString
            return LoomCompletion.complete(source, cursor: NSMaxRange(text.range(of: context)), data: data).items.map(\.label)
        }
        XCTAssertEqual(labels(after: "person => person."), ["name", "online"])
        XCTAssertEqual(labels(after: "\"Hello \" + person.n"), ["name", "online"])
        XCTAssertEqual(labels(after: "time => time.up").first, "upper")
        for (name, context, declaration) in [
            ("person", "person => person.online", "person => person.online"),
            ("failure", "\"failed\", failure", "failure { emit"),
            ("failure", "\"done\", failure", "failure = \"none\""),
            ("person", "str(count(person))", "person: [string]"),
        ] {
            let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: offset(of: name, in: context), data: data), context)
            XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: (source as NSString).range(of: declaration).location, length: name.utf16.count)), context)
        }
    }
}
