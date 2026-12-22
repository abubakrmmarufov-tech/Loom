import XCTest
@testable import LoomCompiler

final class SyntaxAPITests: XCTestCase {
    func testPartialLexingKeepsLineNumbers() {
        let source = "state total = 0\nstate q = \"open\nstate rows = [] from db.rows()"
        XCTAssertEqual(Set(LoomSyntax.lexed(source).tokens.map(\.loc.line)), [1, 2, 3])
        XCTAssertNil(DocumentSymbols.scan(source).states.first { $0.name == "total" }?.sourceCall)
    }

    func testStringTokenKindsKeepEscapesAndLiteralInterpolationMarkers() {
        let cases: [(String, LoomToken.Kind)] = [
            (#""🌙 é \\(name)""#, .string),
            (#""🌙 \(name)""#, .interpolation),
            ("\"a\u{1}b\"", .interpolation),
            ("\"a\u{1}name\u{2}b\"", .interpolation),
            ("\"a\u{2}b\"", .string),
            ("\"\"\"a\u{1}name\u{2}b\"\"\"", .string),
            ("50%", .string)
        ]
        for (source, kind) in cases {
            let tokens = LoomSyntax.tokens(source)
            XCTAssertEqual(tokens.map(\.kind), [kind], source)
            XCTAssertEqual(tokens.map(\.range), [NSRange(location: 0, length: source.utf16.count)], source)
        }
    }

    func testRecoveredInterpolationsKeepTheirUTF16Ranges() {
        for newline in ["\n", "\r\n"] {
            let first = "\"🌙\" ¿" + newline
            let second = #""\(n)" // tail"# + newline
            let tokens = LoomSyntax.tokens(first + second + "\"\u{1}\"")
            let start = first.utf16.count
            XCTAssertEqual(tokens.map(\.kind), [.string, .interpolation, .comment, .interpolation])
            XCTAssertEqual(tokens.map(\.range), [
                NSRange(location: 0, length: 4), NSRange(location: start, length: 6),
                NSRange(location: start + 7, length: 7), NSRange(location: start + second.utf16.count, length: 3)
            ])
        }
    }

    func testCombiningMarkRightAfterAnInterpolationKeepsTheStringClosed() {
        XCTAssertNoThrow(try LoomCompiler.compile("VStack { Text(\"\\(1)\u{301}\") }"))
    }

    func testStringStartingWithCombiningMarksKeepsItsDelimiterAndFollowingOffsets() throws {
        for padding in ["", String(repeating: " ", count: 520), String(repeating: "📨", count: 80)] {
            let prefix = "/*" + padding + "*/\r\n"
            let value = "\u{301}\u{308}e\u{301}👩🏽‍💻"
            let literal = "\"" + value + "\""
            let source = prefix + literal + " next"
            var lexer = Lexer(("skip" + source).dropFirst(4), line: 7, recordRestartPoints: true)
            let tokens = try lexer.tokens()
            XCTAssertEqual(tokens.map(\.kind), [.string(value), .ident("next"), .eof])
            guard case let .string(actual)? = tokens.first?.kind else { return XCTFail("Missing string literal") }
            XCTAssertEqual(Array(actual.utf8), Array(value.utf8))
            let start = prefix.utf16.count
            let end = start + literal.utf16.count
            XCTAssertEqual(tokens.map(\.loc.offset), [start, end + 1, end + 5])
            XCTAssertEqual(tokens.map(\.loc.line), [8, 8, 8])
            XCTAssertEqual(tokens.map(\.loc.column), [1, value.count + 4, value.count + 8])
            XCTAssertEqual(lexer.restartPoints?.map(\.offset), [start])
        }
    }

    func testSparseUnicodeAndDenseUnicodeKeepTheSameGraphemesAndLocations() throws {
        let prefix = String(repeating: " ", count: 540)
        let body = #"let naïve值 = "👩🏽‍💻 \(naïve值) | á""# + "\r\n" + #"Text("x•🤡")"# + "\u{037E}\n"
        let source = prefix + body
        let start = 37
        var sparse = Lexer(("skip" + source).dropFirst(4), offsetBase: start, line: 7, recordRestartPoints: true)
        var dense = Lexer(source + "/*" + String(repeating: "𐐀", count: 130) + "*/", offsetBase: start, line: 7, recordRestartPoints: true)
        let tokens = try sparse.tokens()
        let expected = try dense.tokens()
        XCTAssertEqual(tokens.map(\.kind), expected.map(\.kind))
        XCTAssertEqual(tokens[1].kind, .ident("naïve值"))
        XCTAssertEqual(tokens[3].kind, .string("👩🏽‍💻 \u{1}naïve值\u{2} | á"))
        XCTAssertEqual(tokens[4].loc.column, 1)
        XCTAssertEqual(tokens[4].loc.line, 8)
        XCTAssertEqual(tokens.last?.end, start + source.utf16.count)
        XCTAssertEqual(sparse.restartPoints?.map(\.offset), dense.restartPoints?.map(\.offset))
        for (token, reference) in zip(tokens.dropLast(), expected) {
            XCTAssertEqual(token.loc.line, reference.loc.line)
            XCTAssertEqual(token.loc.column, reference.loc.column)
            XCTAssertEqual(token.loc.offset, reference.loc.offset)
            XCTAssertEqual(token.end, reference.end)
            XCTAssertEqual(token.interpolations.map(\.offset), reference.interpolations.map(\.offset))
            XCTAssertEqual(token.interpolations.map(\.column), reference.interpolations.map(\.column))
        }
    }

    func testCompactInputWithUnicodeAtBothEnds() throws {
        let source = "é" + String(repeating: " ", count: 507) + "值"
        XCTAssertEqual(source.utf8.count, 512)
        var lexer = Lexer(source)
        let tokens = try lexer.tokens()
        XCTAssertEqual(tokens.map(\.kind), [.ident("é"), .ident("值"), .eof])
        XCTAssertEqual(tokens.map(\.loc.offset), [0, 508, 509])
    }

    func testCompactSliceKeepsTheFirstCombiningMarkAndTheLastCRLF() throws {
        let spaces = String(repeating: " ", count: 256)
        let text = "🦉" + spaces + "e\u{301} X\r\nY" + spaces
        var lexer = Lexer(text.dropFirst(), offsetBase: 37, line: 7, recordRestartPoints: true)
        let tokens = try lexer.tokens()
        XCTAssertEqual(tokens.map(\.kind), [.ident("é"), .ident("X"), .ident("Y"), .eof])
        XCTAssertEqual(tokens.map(\.loc.offset), [293, 296, 299, 556])
        XCTAssertEqual(tokens.map(\.loc.column), [257, 259, 1, 258])
        XCTAssertEqual(tokens.map(\.loc.line), [7, 7, 8, 8])
        XCTAssertEqual(lexer.restartPoints?.map(\.offset), [299])
    }

    func testASCIISlicesMatchGraphemeScanningForStringsAndInterpolations() throws {
        let source = #"""
        @item_0?.name ?? "a long plain string with an escaped \"quote\" and \\"
        Text("before \(item.title + "suffix") middle\tpart \(item.count) after")
        Text("line one
        line two") 1_024.50
        """#
        let prefix = String(repeating: " ", count: 260)
        var ascii = Lexer(("skip" + prefix + source).dropFirst(4), offsetBase: 17, line: 3, recordRestartPoints: true)
        var unicode = Lexer(prefix + source + "/*🌙*/", offsetBase: 17, line: 3, recordRestartPoints: true)
        let tokens = try ascii.tokens()
        let reference = try unicode.tokens()
        XCTAssertEqual(tokens.map(\.kind), reference.map(\.kind))
        XCTAssertEqual(tokens.last?.end, 17 + prefix.utf16.count + source.utf16.count)
        XCTAssertEqual(ascii.restartPoints?.map(\.offset), unicode.restartPoints?.map(\.offset))
        XCTAssertEqual(ascii.restartPoints?.map(\.tokenIndex), unicode.restartPoints?.map(\.tokenIndex))
        for (token, expected) in zip(tokens.dropLast(), reference) {
            XCTAssertEqual(token.loc.line, expected.loc.line)
            XCTAssertEqual(token.loc.column, expected.loc.column)
            XCTAssertEqual(token.loc.offset, expected.loc.offset)
            XCTAssertEqual(token.end, expected.end)
            XCTAssertEqual(token.interpolations.map(\.offset), expected.interpolations.map(\.offset))
            XCTAssertEqual(token.interpolations.map(\.column), expected.interpolations.map(\.column))
        }
    }

    func testSpaceRunsPreserveColumnsOffsetsCommentsAndRestartPoints() throws {
        let spaces = String(repeating: " ", count: 300)
        for newline in ["\n", "\r\n"] {
            let first = spaces + "A     /*🌙*/  " + newline
            let mixed = "   \t  \u{2003}   \u{301}  ;  "
            let source = first + mixed + "B" + spaces
            var lexer = Lexer(source, offsetBase: 14, line: 8, recordRestartPoints: true)
            let tokens = try lexer.tokens()
            let restart = 14 + first.utf16.count
            XCTAssertEqual(tokens.map(\.kind), [.ident("A"), .ident("B"), .eof])
            XCTAssertEqual(tokens.map(\.loc.column), [301, mixed.count + 1, mixed.count + 302])
            XCTAssertEqual(tokens.map(\.loc.line), [8, 9, 9])
            XCTAssertEqual(tokens.map(\.loc.offset), [314, restart + mixed.utf16.count, 14 + source.utf16.count])
            XCTAssertEqual(lexer.comments.map { $0.0 }, [320])
            XCTAssertEqual(lexer.comments.map { $0.1 }, [326])
            XCTAssertEqual(lexer.restartPoints?.map(\.offset), [restart])
            XCTAssertEqual(lexer.restartPoints?.map(\.tokenIndex), [1])
        }
    }

    func testTokenStartsAfterTriviaAcrossStorageModes() throws {
        for padding in ["", String(repeating: " ", count: 520), String(repeating: "🌙", count: 140)] {
            let prefix = "/*" + padding + "*/   "
            let parts = ["A", "/", "2", "=", "值", "/"]
            let separators = ["", "  ", "\t ", " ; ", " //🌙\r\n    ", "\u{2003}  "]
            var source = prefix
            var offsets: [Int] = []
            for (separator, part) in zip(separators, parts) {
                source += separator
                offsets.append(source.utf16.count)
                source += part
            }
            var lexer = Lexer(source, recordRestartPoints: true)
            let tokens = try lexer.tokens()
            XCTAssertEqual(tokens.map(\.kind), [.ident("A"), .symbol("/"), .number(2, isInt: true), .symbol("="), .ident("值"), .symbol("/"), .eof])
            XCTAssertEqual(tokens.map(\.loc.offset), offsets + [source.utf16.count])
            XCTAssertEqual(tokens[4].loc.line, 2)
            XCTAssertEqual(tokens[4].loc.column, 5)
            XCTAssertEqual(lexer.comments.count, 2)
        }
    }

    func testASCIIIndentationEndsAtTokenOrEndOfFile() throws {
        for count in [1, 2, 17, 255, 256, 513] {
            let spaces = String(repeating: " ", count: count)
            var lexer = Lexer(spaces + "A" + spaces + "/ B" + spaces)
            let tokens = try lexer.tokens()
            XCTAssertEqual(tokens.map(\.kind), [.ident("A"), .symbol("/"), .ident("B"), .eof])
            XCTAssertEqual(tokens.map(\.loc.offset), [count, 2 * count + 1, 2 * count + 3, 3 * count + 4])
        }
    }

    func testCanonicalSemicolonSeparatesTokensAndPreservesOffsets() throws {
        var lexer = Lexer("a\u{037E}b;c")
        let tokens = try lexer.tokens()
        XCTAssertEqual(tokens.map(\.kind), [.ident("a"), .ident("b"), .ident("c"), .eof])
        XCTAssertEqual(tokens.map(\.loc.offset), [0, 2, 4, 5])
    }

    func testLexerWhitespaceAndNumbersKeepUnicodeSemantics() throws {
        for value in 0 ... 127 {
            let character = Character(Unicode.Scalar(value)!)
            var lexer = Lexer("a\(character)b")
            let tokens = try? lexer.tokens()
            if character.isWhitespace || character == ";" {
                XCTAssertEqual(tokens?.map(\.kind), [.ident("a"), .ident("b"), .eof])
                XCTAssertEqual(tokens?[1].loc.offset, 2)
            } else {
                XCTAssertNotEqual(tokens?.map(\.kind), [.ident("a"), .ident("b"), .eof])
            }
        }
        var lexer = Lexer("a\u{A0}1_024.5\u{2003}70%\r\n\tb")
        let tokens = try lexer.tokens()
        XCTAssertEqual(tokens.map(\.kind), [.ident("a"), .number(1024.5, isInt: false), .string("70%"), .ident("b"), .eof])
        XCTAssertEqual(tokens[3].loc.column, 2)
        XCTAssertEqual(tokens[3].loc.line, 2)
        var number = Lexer("2٣")
        XCTAssertThrowsError(try number.tokens()) { error in
            XCTAssertEqual((error as? CompileError)?.message, "bad number 2٣")
        }
    }

    func testSymbolLookaheadKeepsGraphemeBoundariesAndShortPrefixes() throws {
        for symbol in ["&", "|"] {
            var lone = Lexer(symbol)
            XCTAssertThrowsError(try lone.tokens()) { error in
                XCTAssertEqual((error as? CompileError)?.message, "unexpected character '\(symbol)'")
            }
        }
        for prefix in ["", "/*🌙*/", "/*🌙*/" + String(repeating: " ", count: 512)] {
            var lexer = Lexer(prefix + "..?->?.")
            let tokens = try lexer.tokens()
            XCTAssertEqual(tokens.map(\.kind), [".", ".", "?", "->", "?."].map(TokenKind.symbol) + [.eof])
            XCTAssertEqual(tokens.last?.loc.offset, prefix.utf16.count + 7)
            for (text, first) in [("=\u{301}", "="), ("?\u{301}", "?"), (".\u{301}.", ".")] {
                var scanner = Lexer(prefix + first + text)
                XCTAssertThrowsError(try scanner.tokens())
                XCTAssertEqual(scanner.produced.map(\.kind), [.symbol(first)])
                XCTAssertEqual(scanner.produced.first?.end, prefix.utf16.count + 1)
            }
            var ellipsis = Lexer(prefix + "...\u{301}")
            XCTAssertThrowsError(try ellipsis.tokens())
            XCTAssertEqual(ellipsis.produced.map(\.kind), [.symbol("."), .symbol(".")])
            XCTAssertEqual(ellipsis.produced.last?.end, prefix.utf16.count + 2)
        }
    }

    func testLexerPrefersLongerOperatorsAndKeepsSymbolLocations() throws {
        let symbols = ["...", "&&", "||", "=>", "==", "!=", "<=", ">=", "+=", "-=", "*=", "??", "?.", "->",
                       "{", "}", "(", ")", "[", "]", ",", ":", ".", "=", "+", "-", "*", "/", "%", "<", ">", "!", "?", "$"]
        let source = symbols.joined(separator: " ")
        var lexer = Lexer(source, offsetBase: 123)
        let tokens = try lexer.tokens()
        XCTAssertEqual(tokens.map(\.kind), symbols.map(TokenKind.symbol) + [.eof])
        var start = 0
        for (symbol, token) in zip(symbols, tokens) {
            XCTAssertEqual(token.loc.column, start + 1)
            XCTAssertEqual(token.loc.offset, 123 + start)
            XCTAssertEqual(token.end, 123 + start + symbol.utf16.count)
            start += symbol.utf16.count + 1
        }
        for first in symbols {
            for second in symbols {
                let pair = first + second
                guard !pair.hasPrefix("//"), !pair.hasPrefix("/*") else { continue }
                var remaining = pair[...]
                var expected: [TokenKind] = []
                while let match = symbols.first(where: { remaining.hasPrefix($0) }) {
                    expected.append(.symbol(match))
                    remaining = remaining.dropFirst(match.count)
                }
                var scanner = Lexer(pair)
                XCTAssertEqual(try scanner.tokens().map(\.kind), expected + [.eof], pair)
            }
        }
        var adjacent = Lexer("....?....!====")
        XCTAssertEqual(try adjacent.tokens().map(\.kind), ["...", ".", "?.", "...", "!=", "==", "="].map(TokenKind.symbol) + [.eof])
    }

    func testUnfinishedBlockCommentConsumesItsFinalGrapheme() throws {
        let prefix = #"Text("draft") "#
        let expected = try LoomCompiler.compile(prefix).encoded()
        for tail in ["/*", "/*x", "/*note 1", "/*}", "/**", "/*👩🏽‍💻", "/*e\u{301}", "/*\r\n"] {
            let source = prefix + tail
            var lexer = Lexer(source, recordRestartPoints: true)
            let tokens = try lexer.tokens()
            XCTAssertEqual(tokens.last?.kind, .eof, tail)
            XCTAssertEqual(tokens.last?.loc.offset, source.utf16.count, tail)
            XCTAssertNil(lexer.restartPoints, tail)
            let comment = try XCTUnwrap(LoomSyntax.tokens(source).last)
            XCTAssertEqual(comment.kind, .comment, tail)
            XCTAssertEqual(comment.range, NSRange(location: prefix.utf16.count, length: tail.utf16.count), tail)
            XCTAssertEqual(try LoomCompiler.compile(source).encoded(), expected, tail)
        }
        var closed = Lexer("/*note*/x")
        XCTAssertEqual(try closed.tokens().map(\.kind), [.ident("x"), .eof])
    }

    func testLongIdentifiersAndCommentsKeepGraphemeColumnsAndUTF16Offsets() throws {
        let ascii = "@name_" + String(repeating: "abc09", count: 70)
        let unicode = "cafe\u{301}_𐐀2"
        for name in [ascii, unicode] {
            for newline in ["\n", "\r\n"] {
                let first = name + "/*note*/ / " + name + "// tail"
                let source = first + newline + name + "+1"
                var lexer = Lexer(("  " + source).dropFirst(2), offsetBase: 31, line: 7, recordRestartPoints: true)
                let tokens = try lexer.tokens()
                XCTAssertEqual(tokens.map(\.kind), [.ident(name), .symbol("/"), .ident(name), .ident(name), .symbol("+"), .number(1, isInt: true), .eof])
                XCTAssertEqual(tokens[1].loc.column, name.count + 10)
                XCTAssertEqual(tokens[1].loc.offset, 31 + name.utf16.count + 9)
                XCTAssertEqual(tokens[2].end, 31 + 2 * name.utf16.count + 11)
                XCTAssertEqual(tokens[3].loc.line, 8)
                XCTAssertEqual(tokens[4].loc.column, name.count + 1)
                XCTAssertEqual(tokens.last?.end, 31 + source.utf16.count)
                XCTAssertEqual(lexer.comments.map { $0.0 }, [tokens[0].end, tokens[2].end])
                if name == ascii {
                    XCTAssertEqual(lexer.restartPoints?.first?.offset, tokens[3].loc.offset)
                    XCTAssertEqual(lexer.restartPoints?.first?.tokenIndex, 3)
                }
            }
        }
    }

    func testLexerRecognizesASCIIAndUnicodeIdentifiers() throws {
        let names = ["@Mixed9", "_first", "Ångstrom₂", "cafe\u{301}_2", "京３", "allCAPS"]
        var lexer = Lexer(names.joined(separator: " "))
        XCTAssertEqual(try lexer.tokens().map(\.kind), names.map(TokenKind.ident) + [.eof])

        var separated = Lexer("9abc _tail+next")
        XCTAssertEqual(try separated.tokens().map(\.kind), [
            .number(9, isInt: true), .ident("abc"), .ident("_tail"), .symbol("+"), .ident("next"), .eof,
        ])
    }

    func testLexerKeepsUTF16OffsetsAndGraphemeColumnsAcrossLineEndings() throws {
        let source = "Text(\"e\u{301}👩🏽‍💻\")\r\nText(\"é\")\n\tText(\"β\")\rText(\"A\")"
        var lexer = Lexer(source)
        let tokens = try lexer.tokens()
        let calls = tokens.filter { $0.kind == .ident("Text") }
        XCTAssertEqual(calls.map(\.loc.line), [1, 2, 3, 3])
        XCTAssertEqual(calls.map(\.loc.column), [1, 1, 2, 12])

        let text = source as NSString
        let values = tokens.compactMap { token -> NSRange? in
            guard case .string = token.kind else { return nil }
            return NSRange(location: token.loc.offset, length: token.end - token.loc.offset)
        }
        XCTAssertEqual(values, ["\"e\u{301}👩🏽‍💻\"", "\"é\"", "\"β\"", "\"A\""].map { text.range(of: $0) })
    }

    func testComponentsParsesDeclarationsAndParameters() {
        let source = """
        component Header
        component Card(title, subtitle = "none", count: Int = 0) {
            VStack { Text(title) }
        }
        component Empty() {
            Spacer()
        }
        component   Spaced_Name2   (  first : String ,  second = 1 , , = ignored , : alsoIgnored , third ) {
            Text(first)
        }
        component Multiline
        (
            alpha,
            beta = 2
        ) {
            Text(alpha)
        }
        """

        XCTAssertEqual(LoomSyntax.components(source), [
            LoomComponentInfo(name: "Header", parameters: []),
            LoomComponentInfo(name: "Card", parameters: ["title", "subtitle", "count"]),
            LoomComponentInfo(name: "Empty", parameters: []),
            LoomComponentInfo(name: "Spaced_Name2", parameters: ["first", "second", "third"]),
            LoomComponentInfo(name: "Multiline", parameters: ["\n    alpha", "\n    beta"])
        ])
    }

    func testComponentsEdgeCases() {
        let source = """
        component BackToBack(x) component Second(y = 1)
        component _LeadingUnderscore(a: String = "x,y")
        component 1Invalid(a)
        mycomponent Prefixed(p)
        component Café1(ok)
        component UnclosedAtEOF(a, b
        """

        XCTAssertEqual(LoomSyntax.components(source), [
            LoomComponentInfo(name: "BackToBack", parameters: ["x"]),
            LoomComponentInfo(name: "Second", parameters: ["y"]),
            LoomComponentInfo(name: "_LeadingUnderscore", parameters: ["a", "y\""]),
            LoomComponentInfo(name: "Prefixed", parameters: ["p"]),
            LoomComponentInfo(name: "Café1", parameters: ["ok"]),
            LoomComponentInfo(name: "UnclosedAtEOF", parameters: [])
        ])

        XCTAssertEqual(LoomSyntax.components("component\nmycomponent Prefixed(p)"), [
            LoomComponentInfo(name: "mycomponent", parameters: [])
        ])
        XCTAssertEqual(LoomSyntax.components("component Span(a, b\ncomponent Inner(x)"), [
            LoomComponentInfo(name: "Span", parameters: ["a", "b\ncomponent Inner(x"])
        ])
        XCTAssertEqual(LoomSyntax.components(""), [])
        XCTAssertEqual(LoomSyntax.components("Text(\"component\")"), [])
        XCTAssertEqual(LoomSyntax.components("component\tTabbed\t(\ta\t=\t1\t)"), [
            LoomComponentInfo(name: "Tabbed", parameters: ["a"])
        ])
        XCTAssertEqual(LoomSyntax.components("component NextLine\n\n(a, b)"), [
            LoomComponentInfo(name: "NextLine", parameters: ["a", "b"])
        ])
        XCTAssertEqual(LoomSyntax.components("component LeadingSep(=bar,:baz, :skip,===, = skip2)"), [
            LoomComponentInfo(name: "LeadingSep", parameters: ["bar", "baz"])
        ])
        XCTAssertEqual(LoomSyntax.components("component Unclosed( component After"), [
            LoomComponentInfo(name: "Unclosed", parameters: []),
            LoomComponentInfo(name: "After", parameters: [])
        ])
    }

    func testStateSlotsParsesMultilineDeclarations() {
        let source = """
        state count = 0
          let title = "hello"
        \tvar _hidden2 = false
        Text("state ignored")
          state inline1 = 1 let inline2 = 2
        stateX notKeyword = 1
        state 1invalid = 2
        state
        nextLineName = 3
        state state = 4

          let afterBlank = 5
        var café_3 = 6
        """

        XCTAssertEqual(LoomSyntax.stateSlots(source), [
            "count",
            "title",
            "_hidden2",
            "inline1",
            "nextLineName",
            "state",
            "afterBlank",
            "café_3"
        ])
    }

    func testStateSlotsHandlesCRLFAndLeadingBlankLines() {
        let source = "\r\n\r\n  state first = 1\r\nfoo\r\n\tlet second = 2\rvar third = 3\n  var\t\tfourth = 4"
        XCTAssertEqual(LoomSyntax.stateSlots(source), ["first", "second", "third", "fourth"])
        XCTAssertEqual(LoomSyntax.stateSlots(""), [])
        XCTAssertEqual(LoomSyntax.stateSlots("   "), [])
        XCTAssertEqual(LoomSyntax.stateSlots("state\n1invalid\nlet recovered = 1"), ["recovered"])
    }

    func testDiagnosticRangesMatchCompilerLocationsAcrossLineEndings() throws {
        let lines = ["VStack {", #"  Text("👩🏽‍💻")"#, "  Text(unknownValue)", "}"]
        let sources = [lines.joined(separator: "\n"), lines.joined(separator: "\r\n"),
                       lines[0] + "\n" + lines[1] + "\r\n" + lines[2] + "\n" + lines[3]]
        for source in sources {
            let diagnostic = try XCTUnwrap(LoomSyntax.diagnose(source, prelude: nil, trust: .user))
            XCTAssertEqual(diagnostic.line, 3)
            XCTAssertEqual(diagnostic.column, 8)
            XCTAssertEqual(diagnostic.range, (source as NSString).range(of: "unknownValue"))
        }
        XCTAssertEqual(LoomSyntax.range("one\r\ntwo", line: 1, column: 99), NSRange(location: 3, length: 1))
    }

    func testRangeComputesUTF16OffsetsAndWordLength() {
        let source = "VStack {\n  Text(\"😀\", value123)\n}"
        XCTAssertEqual(LoomSyntax.range(source, line: 0, column: 1), NSRange(location: 0, length: 0))
        XCTAssertEqual(LoomSyntax.range(source, line: 1, column: 1), NSRange(location: 0, length: 6))
        XCTAssertEqual(LoomSyntax.range(source, line: 2, column: 3), NSRange(location: 11, length: 4))
        XCTAssertEqual(LoomSyntax.range(source, line: 2, column: 13), NSRange(location: 22, length: 8))
        XCTAssertEqual(LoomSyntax.range(source, line: 2, column: 99), NSRange(location: 31, length: 1))
    }

    func testDiagnosticsSelectCompleteIdentifiersAndUnexpectedGraphemes() throws {
        let values = ["missing_total", "_total", "@total", "cafe\u{301}_3", "🤔", "👩🏽‍💻", "value123"]
        for value in values {
            let source = "VStack {\r\n  Text(\"é👩🏽‍💻\"); Text(\(value))\r\n}"
            let diagnostic = try XCTUnwrap(LoomSyntax.diagnose(source, prelude: nil))
            XCTAssertEqual(diagnostic.line, 2)
            let expected = (source as NSString).range(of: value, options: .backwards)
            XCTAssertEqual(diagnostic.range, expected, value)
            XCTAssertEqual(LoomSyntax.diagnosticRanges(source, locations: [(1, 1), (diagnostic.line, diagnostic.column)]), [
                NSRange(location: 0, length: 6), expected,
            ], value)
        }
    }
}
