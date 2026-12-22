import Foundation
import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class StandardLibraryTests: XCTestCase {
    private final class FixedEnvironment: LoomEnvironment {
        let loomLocale: Locale
        let loomTimeZone: TimeZone

        init(locale: String, timeZoneSeconds: Int) {
            loomLocale = Locale(identifier: locale)
            loomTimeZone = TimeZone(secondsFromGMT: timeZoneSeconds) ?? .current
        }

        func localized(_ key: String) -> String { key }
    }

    private func eval(_ expression: String, env: LoomEnvironment? = nil, functions: String = "") throws -> Value {
        let doc = try LoomCompiler.compile("\(functions)\nstate out = nil\non run { out = \(expression) }\nText(\"\")")
        let runtime = LoomRuntime(document: doc, environment: env)
        _ = runtime.handle("run")
        return runtime.value(of: "out") ?? .null
    }

    func testNestedColorBlendsRemainUsableAsColors() throws {
        let nested = try eval("mixColors(mixColors(.background, .text, 0.25), mixColors(.accent, .text, 0.5, \"hsb\"), 0.75)")
        let expected = ColorRef.mixColors(.mixColors(.token("background"), .token("text"), 0.25), .mixHSB(.token("accent"), .token("text"), 0.5), 0.75)
        XCTAssertEqual(ColorRef(nested), expected)
        let faded = try eval("color(mixColors(.text, mixColors(.background, .accent, 0.5), 0.25), opacity: 0.5)")
        XCTAssertEqual(ColorRef(faded), .alpha(.mixColors(.token("text"), .mixColors(.token("background"), .token("accent"), 0.5), 0.25), 0.5))
        let themed = try eval("color(mixColors(color(light: \"#ffffff\", dark: \"#000000\"), .secondaryText, 0.06), opacity: 0.5)")
        XCTAssertEqual(themed, .string("mix(#ffffffff,secondaryText,0.06)@0.5|mix(#000000ff,secondaryText,0.06)@0.5"))
    }

    func testNestedColorBlendsRespectBoundsAndDelimiters() {
        let light = ColorRef.mixColors(.token("foreground"), .mixHSB(.token("accent"), .token("text"), 0.5), 0.25)
        let themed = ColorRef.themed(light, .token("dark"))
        XCTAssertEqual(ColorRef(string: themed.string), themed)
        for invalid in [
            "mix(mix(a,b,0.5),c,0.25",
            "mix(mix(a,b,0.5,c,0.25)",
            "mix(a,b,c,0.25)",
            "mix(a,b,0.25)junk",
            "mix(a,b,0.25)|c|d",
            String(repeating: "x", count: ColorRef.maxLength + 1),
            "mix(" + String(repeating: "x", count: ColorRef.maxMixedLength) + ",b,0.25)"
        ] {
            XCTAssertNil(ColorRef(string: invalid), invalid)
        }
    }

    func testCallLabelsPreserveOrdinaryArgumentsAndOrderColorChannels() throws {
        XCTAssertEqual(try eval(#"substring("abcd", from: 1, to: 3,)"#), .string("bc"))
        for name in ["color", "colour"] {
            XCTAssertEqual(try eval("\(name)(dark: .white, light: .accent)"), .string("accent|white"))
            XCTAssertEqual(try eval("\(name)(.accent, setAlpha: 0.5)"), .string("accent@=0.5"))
        }
    }

    func testLogIsNaturalOrInABaseAndNilOutsideItsDomain() throws {
        XCTAssertEqual(try eval("log(1)"), .double(0))
        XCTAssertEqual(try eval("log(2.718281828459045)").asDouble ?? .nan, 1, accuracy: 1e-15)
        XCTAssertEqual(try eval("log(25, 25) * 25").asDouble ?? .nan, 25, accuracy: 1e-12)
        for delta in [1.0, 6, 59.5, 120, 300] {
            XCTAssertEqual(try eval("log(\(delta), 25) * 25").asDouble ?? .nan, Foundation.log(delta) / Foundation.log(25) * 25, accuracy: 1e-12)
        }
        XCTAssertEqual(try eval("log(8, 2)").asDouble ?? .nan, 3, accuracy: 1e-15)
        for invalid in ["log(0)", "log(-1)", "log(\"a\")", "log(nil)", "log(8, 1)", "log(8, 0)", "log(8, -2)", "log(8, \"a\")"] {
            XCTAssertEqual(try eval(invalid), .null, invalid)
        }
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(log()))"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(log(1, 2, 3)))"))
        XCTAssertNoThrow(try LoomCompiler.compile("func log(x) = x\nText(str(log(1)))"))
    }

    func testLogInBaseTenAndTwoIsExactForWholePowers() throws {
        XCTAssertEqual(try eval("log(1000, 10)"), .double(3))
        XCTAssertEqual(try eval("floor(log(1000000, 10))"), .int(6))
        XCTAssertEqual(try eval("ceil(log(536870912, 2))"), .int(29))
    }

    func testCompactMovesToTheNextUnitWhenRoundingReachesIt() throws {
        for (number, expected) in [
            ("12345", "12.3K"), ("999949", "999.9K"), ("999950", "1.0M"), ("-999999", "-1.0M"),
            ("999949000", "999.9M"), ("999950000", "1.0B"), ("-999999999", "-1.0B"),
        ] {
            XCTAssertEqual(try eval("compact(\(number))"), .string(expected), number)
        }
    }

    func testDarkerLighterAndMixDeriveColourValues() throws {
        XCTAssertEqual(try eval("darker(\"#ff8000\", 0.5)"), .string("#804000ff"))
        XCTAssertEqual(try eval("lighter(\"#804000\", 1)"), .string("#ff8000ff"))
        XCTAssertEqual(try eval("lighter(\"#ff8000\", 1)"), .string("#ff8000ff"))
        XCTAssertEqual(try eval("darker(.accent)"), .string("accent*0.85"))
        XCTAssertEqual(try eval("lighter(.accent)"), .string("accent*1.15"))
        XCTAssertEqual(try eval("darker(darker(.accent, 0.5), 0.5)"), .string("accent*0.25"))
        XCTAssertEqual(try eval("darker(color(.accent, opacity: 0.5), 0.2)"), .string("accent*0.8@0.5"))
        XCTAssertEqual(try eval("mix(\"#000000\", \"#ffffff\")"), .string("#808080ff"))
        XCTAssertEqual(try eval("mix(\"#ff0000\", .clear, 0.25)"), .string("#ff0000bf"))
        XCTAssertEqual(try eval("mix(.accent, .white, 0.3)"), .string("accent+white~0.3"))
        XCTAssertEqual(try eval("mix(.accent, .white, 0)"), .string("accent"))
        XCTAssertEqual(try eval("mix(.accent, .white, 2)"), .string("white"))
        XCTAssertEqual(try eval("color(mix(.accent, .white, 0.3), opacity: 0.5)"), .string("accent@0.5+white@0.5~0.3"))
        XCTAssertEqual(try eval("mix(color(light: \"#000000\", dark: \"#ffffff\"), .accent, 0.5)"), .string("#000000ff+accent~0.5|#ffffffff+accent~0.5"))
        XCTAssertEqual(try eval("mix(mix(.accent, .white, 0.5), .red)"), .null)
        for invalid in ["darker(1)", "darker(nil)", "darker(.accent, \"a\")", "mix(.accent, 3)", "mix(.accent, .white, nil)"] {
            XCTAssertEqual(try eval(invalid), .null, invalid)
        }
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(darker()))"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(lighter(.accent, 1, 2)))"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(mix(.accent)))"))
        XCTAssertNoThrow(try LoomCompiler.compile("func mix(a, b) = a\nText(str(mix(1, 2)))"))
        for name in ["darker", "lighter", "mix"] {
            XCTAssertEqual(try eval("\(name)(3, 4) + 1", functions: "func \(name)(a, b) = a * b"), .int(13), name)
            XCTAssertNoThrow(try LoomCompiler.compile("func \(name)(a, b) = a * b\nRect().frame(width: \(name)(3, 4) + 1)"), name)
        }
        let local = try LoomCompiler.compile("state p = 0.5\nstate out = 0\non run {\n    let mix = p >= 1 ? 1 : p\n    out = mix * 4\n}\nRect().frame(width: out)")
        let runtime = LoomRuntime(document: local)
        _ = runtime.handle("run")
        XCTAssertEqual(runtime.value(of: "out")?.asDouble, 2)
    }

    func testOklchConvertsSRGBBothWaysAndFitsChromaIntoTheGamut() throws {
        func numbers(_ value: Value) -> [Double] { value.asList?.compactMap(\.asDouble) ?? [] }
        let white = numbers(try eval("oklch([1, 1, 1])"))
        XCTAssertEqual(white.count, 3)
        XCTAssertEqual(white[0], 1, accuracy: 0.0001)
        XCTAssertEqual(white[1], 0, accuracy: 0.0001)
        let blue = numbers(try eval("oklch([0, 136 / 255.0, 1])"))
        XCTAssertEqual(blue[0], 0.632054, accuracy: 0.000001)
        XCTAssertEqual(blue[1], 0.201787, accuracy: 0.000001)
        XCTAssertEqual(blue[2], -1.848515, accuracy: 0.000001)
        for (index, channel) in numbers(try eval("oklchToRGB(oklch([0.2, 0.5, 1]))")).enumerated() {
            XCTAssertEqual(channel, [0.2, 0.5, 1][index], accuracy: 0.000001)
        }
        let fitted = numbers(try eval("oklchToRGB([0.7, 0.4, 2.5])"))
        XCTAssertEqual(fitted.count, 3)
        XCTAssertTrue(fitted.allSatisfy { (0 ... 1).contains($0) })
        XCTAssertNotEqual(fitted, numbers(try eval("oklchToRGB([0.7, 0.4, 2.5], 0)")))
        XCTAssertNotEqual(numbers(try eval("oklchToRGB([0.7, 0.4, 2.5], 12, 0.85)")), fitted)
        XCTAssertEqual(try eval("oklch([1, 1])"), .null)
        XCTAssertEqual(try eval("oklch([1, \"a\", 1])"), .null)
        XCTAssertEqual(try eval("oklch(1 / 0)"), .null)
        XCTAssertEqual(try eval("oklchToRGB([0.5, 0.1, 1], 12, 1)"), .null)
        XCTAssertEqual(try eval("oklchToRGB([0.5, 0.1, 1], -1)"), .null)
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(oklch([1, 1, 1], 2)))"))
        XCTAssertThrowsError(try LoomCompiler.compile("Text(str(oklchToRGB()))"))
    }

    func testFormatNumberAndFormatCurrency() throws {
        let en = FixedEnvironment(locale: "en_US", timeZoneSeconds: 0)
        let de = FixedEnvironment(locale: "de_DE", timeZoneSeconds: 0)

        XCTAssertEqual(try eval("formatNumber(1234567)", env: en), .string("1,234,567"))
        XCTAssertEqual(try eval("formatNumber(1234.5678)", env: en), .string("1,234.568"))
        XCTAssertEqual(try eval("formatNumber(1234.5678, 0)", env: en), .string("1,235"))
        XCTAssertEqual(try eval("formatNumber(1234.5678, 2)", env: en), .string("1,234.57"))
        XCTAssertEqual(try eval("formatNumber(1234.5678, -5)", env: en), .string("1,235"))
        XCTAssertEqual(try eval("formatNumber(0.12345678901234, 20)", env: en), .string("0.123456789012"))
        XCTAssertEqual(try eval("formatNumber(-42.5, 1)", env: de), .string("-42,5"))
        XCTAssertEqual(try eval("formatNumber(0 / 0)", env: en), .null)
        XCTAssertEqual(try eval("formatNumber(1 / 0)", env: en), .null)
        XCTAssertEqual(try eval("formatNumber(\"123\")", env: en), .string("123"))
        XCTAssertEqual(try eval("formatNumber(\"abc\")", env: en), .null)

        let expectedUSD = {
            let f = NumberFormatter()
            f.locale = en.loomLocale
            f.numberStyle = .currency
            f.currencyCode = "USD"
            return f.string(from: NSNumber(value: 19.5))!
        }()
        let expectedEUR = {
            let f = NumberFormatter()
            f.locale = de.loomLocale
            f.numberStyle = .currency
            f.currencyCode = "EUR"
            return f.string(from: NSNumber(value: 1000))!
        }()
        XCTAssertEqual(try eval("formatCurrency(19.5, \"USD\")", env: en), .string(expectedUSD))
        XCTAssertEqual(try eval("formatCurrency(1000, \"EUR\")", env: de), .string(expectedEUR))
        XCTAssertEqual(try eval("formatCurrency(10, \"usd\")", env: en), .null)
        XCTAssertEqual(try eval("formatCurrency(10, \"US\")", env: en), .null)
        XCTAssertEqual(try eval("formatCurrency(10, \"USDD\")", env: en), .null)
        XCTAssertEqual(try eval("formatCurrency(10, \"123\")", env: en), .null)
        XCTAssertEqual(try eval("formatCurrency(10)", env: en), .null)
    }

    func testFormatDateAndRelativeDate() throws {
        let enUTC = FixedEnvironment(locale: "en_US", timeZoneSeconds: 0)
        let enPlus3 = FixedEnvironment(locale: "en_US", timeZoneSeconds: 10_800)
        let timestamp = 1_700_000_000.0

        func expectedDate(_ ts: Double, style: String, env: FixedEnvironment) -> String {
            let f = DateFormatter()
            f.locale = env.loomLocale
            f.timeZone = env.loomTimeZone
            switch style {
            case "short": f.dateStyle = .short
            case "medium": f.dateStyle = .medium
            case "long": f.dateStyle = .long
            case "time": f.timeStyle = .short
            case "dateTime": f.dateStyle = .medium; f.timeStyle = .short
            case "dateTimeSeconds": f.dateStyle = .medium; f.timeStyle = .medium
            default: break
            }
            return f.string(from: Date(timeIntervalSince1970: ts))
        }

        XCTAssertEqual(try eval("formatDate(1700000000)", env: enUTC), .string(expectedDate(timestamp, style: "medium", env: enUTC)))
        for style in ["short", "medium", "long", "time", "dateTime", "dateTimeSeconds"] {
            XCTAssertEqual(try eval("formatDate(1700000000, \"\(style)\")", env: enUTC), .string(expectedDate(timestamp, style: style, env: enUTC)), style)
            XCTAssertEqual(try eval("formatDate(1700000000, \"\(style)\")", env: enPlus3), .string(expectedDate(timestamp, style: style, env: enPlus3)), style)
        }
        XCTAssertEqual(try eval("formatDate(1700000000, \"invalid\")", env: enUTC), .null)
        XCTAssertEqual(try eval("formatDate(253402300800, \"short\")", env: enUTC), .null)
        XCTAssertEqual(try eval("formatDate(-253402300800, \"short\")", env: enUTC), .null)

        #if canImport(Darwin)
        if #available(macOS 10.15, *) {
            let rel = RelativeDateTimeFormatter()
            rel.locale = enUTC.loomLocale
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = enUTC.loomTimeZone
            rel.calendar = cal
            let past = rel.localizedString(for: Date(timeIntervalSince1970: 1_700_000_000), relativeTo: Date(timeIntervalSince1970: 1_700_003_600))
            let future = rel.localizedString(for: Date(timeIntervalSince1970: 1_700_086_400), relativeTo: Date(timeIntervalSince1970: 1_700_000_000))
            XCTAssertEqual(try eval("relativeDate(1700000000, 1700003600)", env: enUTC), .string(past))
            XCTAssertEqual(try eval("relativeDate(1700086400, 1700000000)", env: enUTC), .string(future))
        }
        #endif
        XCTAssertEqual(try eval("relativeDate(1700000000)", env: enUTC), .null)
        XCTAssertEqual(try eval("relativeDate(253402300800, 0)", env: enUTC), .null)
        XCTAssertEqual(try eval("relativeDate(0, 253402300800)", env: enUTC), .null)
    }

    func testRelativeDatesSayWhetherTheyArePastOrFutureInTheLocale() throws {
        let cases: [(locale: String, seconds: Int, past: String, future: String)] = [
            ("en_US", 1, "1 second ago", "in 1 second"),
            ("en_US", 3_600, "1 hour ago", "in 1 hour"),
            ("en_US", 86_400, "1 day ago", "in 1 day"),
            ("en_US", 604_800, "1 week ago", "in 1 week"),
            ("en_US", 0, "in 0 seconds", "in 0 seconds"),
            ("en_US", 119, "1 minute ago", "in 1 minute"),
            ("en_US", 7_199, "1 hour ago", "in 1 hour"),
            ("en_US", 172_799, "1 day ago", "in 1 day"),
            ("en_US", 2_592_000, "4 weeks ago", "in 1 month"),
            ("en_US", 31_536_000, "1 year ago", "in 11 months"),
            ("ru_RU", 7_200, "2 часа назад", "через 2 часа"),
            ("de_DE", 259_200, "vor 3 Tagen", "in 3 Tagen"),
        ]
        for (locale, seconds, past, future) in cases {
            let env = FixedEnvironment(locale: locale, timeZoneSeconds: 0)
            XCTAssertEqual(try eval("relativeDate(\(1_700_000_000 - seconds), 1700000000)", env: env), .string(past), "\(locale) \(seconds)")
            XCTAssertEqual(try eval("relativeDate(\(1_700_000_000 + seconds), 1700000000)", env: env), .string(future), "\(locale) \(seconds)")
        }
    }

    func testFileSizesThatRoundUpToAThousandUseTheNextUnit() throws {
        guard #available(macOS 10.15, *) else { return }
        let en = FixedEnvironment(locale: "en_US", timeZoneSeconds: 0)
        for (size, expected) in [("999.96", "1 kB"), ("999949", "999.9 kB"), ("999960", "1 MB"), ("999999", "1 MB"), ("999960000", "1 GB"), ("999960000000000", "1 PB"), ("1000000000000000000", "1,000 PB"), ("12340000000000000000", "12,340 PB")] {
            let text = try eval("formatFileSize(\(size))", env: en)
            XCTAssertEqual(text, .string(expected), size)
        }
    }

    func testFileSizesFollowTheLocale() throws {
        guard #available(macOS 10.15, *) else { return }
        for (locale, size, expected) in [("ru_RU", "1500", "1,5 кБ"), ("ru_RU", "3400000000", "3,4 ГБ"), ("de_DE", "2500000", "2,5 MB"), ("fr_FR", "1500000", "1,5 Mo")] {
            let text = try eval("formatFileSize(\(size))", env: FixedEnvironment(locale: locale, timeZoneSeconds: 0)).asString
            XCTAssertEqual(text?.replacingOccurrences(of: "\u{A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " "), expected, "\(locale) \(size)")
        }
    }

    #if !canImport(Darwin)
    func testSizesUnderAKilobyteNameBytesInTheLocale() throws {
        for (locale, size, expected) in [("en_US", "0", "0 bytes"), ("en_US", "1", "1 byte"), ("en_US", "512", "512 bytes"), ("en_US", "512.5", "512.5 bytes"), ("ru_RU", "2", "2 байта"), ("ru_RU", "102", "102 байта"), ("ru_RU", "512", "512 байт")] {
            let text = try eval("formatFileSize(\(size))", env: FixedEnvironment(locale: locale, timeZoneSeconds: 0)).asString
            XCTAssertEqual(text?.replacingOccurrences(of: "\u{A0}", with: " "), expected, "\(locale) \(size)")
        }
    }
    #endif

    func testFormatFileSizeAndFormatDuration() throws {
        let en = FixedEnvironment(locale: "en_US", timeZoneSeconds: 0)
        let de = FixedEnvironment(locale: "de_DE", timeZoneSeconds: 0)

        #if canImport(Darwin)
        if #available(macOS 10.15, *) {
            func expectedSize(_ value: Double, env: FixedEnvironment) -> String {
                let units: [UnitInformationStorage] = [.bytes, .kilobytes, .megabytes, .gigabytes, .terabytes, .petabytes]
                let exponent = value >= 1 ? min(units.count - 1, Int(log10(value) / 3)) : 0
                let f = MeasurementFormatter()
                f.locale = env.loomLocale
                f.unitOptions = .providedUnit
                f.numberFormatter.maximumFractionDigits = 1
                return f.string(from: Measurement(value: value / pow(1000, Double(exponent)), unit: units[exponent]))
            }
            for size in [0.0, 512.0, 1_500.0, 2_500_000.0, 3_400_000_000.0, 1_200_000_000_000.0, 5_000_000_000_000_000.0] {
                XCTAssertEqual(try eval("formatFileSize(\(size))", env: en), .string(expectedSize(size, env: en)))
                XCTAssertEqual(try eval("formatFileSize(\(size))", env: de), .string(expectedSize(size, env: de)))
            }
        }
        #endif
        XCTAssertEqual(try eval("formatFileSize(-1)", env: en), .null)

        #if canImport(Darwin)
        func expectedDuration(_ seconds: Double, env: FixedEnvironment) -> String {
            let f = DateComponentsFormatter()
            var cal = Calendar(identifier: .gregorian)
            cal.locale = env.loomLocale
            f.calendar = cal
            f.allowedUnits = [.day, .hour, .minute, .second]
            f.unitsStyle = .abbreviated
            f.maximumUnitCount = 2
            return f.string(from: seconds)!
        }
        for secs in [0.0, 45.0, 90.0, 3661.0, 90_061.0] {
            XCTAssertEqual(try eval("formatDuration(\(secs))", env: en), .string(expectedDuration(secs, env: en)))
            XCTAssertEqual(try eval("formatDuration(\(secs))", env: de), .string(expectedDuration(secs, env: de)))
        }
        #else
        for (secs, text) in [(0.0, "0s"), (45.0, "45s"), (90.0, "1m 30s"), (3661.0, "1h 1m"), (90_061.0, "1d 1h")] {
            XCTAssertEqual(try eval("formatDuration(\(secs))", env: en), .string(text))
        }
        #endif
        XCTAssertEqual(try eval("formatDuration(-1)", env: en), .null)
        XCTAssertEqual(try eval("formatDuration(253402300800)", env: en), .null)
    }

    func testSHA256AndUUIDExactValues() throws {
        XCTAssertEqual(try eval("sha256(\"\")"), .string("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"))
        XCTAssertEqual(try eval("sha256(\"abc\")"), .string("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertEqual(try eval("uuid(\"abc\")"), .string("ba7816bf-8f01-8fea-8141-40de5dae2223"))
        XCTAssertEqual(try eval("uuid(\"inbox:42\")"), try eval("uuid(\"inbox:42\")"))
        XCTAssertEqual(try eval("sha256(123)"), .null)
        XCTAssertEqual(try eval("uuid(123)"), .null)
    }

    func testDateParseFormatAndDayRange() throws {
        XCTAssertEqual(try eval("dateFormat(dateParse(\"2024-03-15T10:20:30Z\"))"), .string("2024-03-15T10:20:30Z"))
        XCTAssertEqual(try eval("dateFormat(dateParse(\"2024-03-15T10:20:30.25Z\"))"), .string("2024-03-15T10:20:30.250Z"))
        XCTAssertEqual(try eval("dateFormat(dateParse(\"2024-03-15T10:20:30Z\"), \"Asia/Tokyo\")"), .string("2024-03-15T19:20:30+09:00"))
        XCTAssertEqual(try eval("dateFormat(dateParse(\"2024-03-15T10:20:30.5Z\"), \"America/New_York\")"), .string("2024-03-15T06:20:30.500-04:00"))
        XCTAssertEqual(try eval("dateFormat(dateParse(\"2024-03-15T10:20:30Z\"), \"No/SuchZone\")"), .null)
        XCTAssertEqual(try eval("dateParse(\"2024-02-30T00:00:00Z\")"), .null)
        let range = try eval("dateDayRange(dateParse(\"2024-03-15T10:20:30Z\"), \"UTC\")")
        XCTAssertEqual(range, .list([.record(["seconds": .double(1_710_460_800)]), .record(["seconds": .double(1_710_547_200)])]))
    }

    func testLocalizedFormattingIsThreadSafeUnderConcurrentCalls() throws {
        let envs = [
            FixedEnvironment(locale: "en_US", timeZoneSeconds: 0),
            FixedEnvironment(locale: "de_DE", timeZoneSeconds: 3_600),
            FixedEnvironment(locale: "ja_JP", timeZoneSeconds: 32_400),
        ]
        let doc = try LoomCompiler.compile("""
        state out = []
        on run {
            out = [
                formatNumber(1234.5, 1),
                formatCurrency(99.5, "USD"),
                formatDate(1700000000, "dateTime"),
                relativeDate(1700000000, 1700003600),
                formatFileSize(2500000),
                formatDuration(3661),
                dateFormat(dateParse("2024-03-15T10:20:30.25Z"), "UTC"),
                uuid("thread-test")
            ]
        }
        Text("")
        """)
        let expected: [Value] = envs.map { env in
            let rt = LoomRuntime(document: doc, environment: env)
            _ = rt.handle("run")
            return rt.value(of: "out") ?? .null
        }
        let lock = NSLock()
        var mismatches = 0
        DispatchQueue.concurrentPerform(iterations: 6) { worker in
            for iteration in 0 ..< 40 {
                let index = (worker + iteration) % envs.count
                let rt = LoomRuntime(document: doc, environment: envs[index])
                _ = rt.handle("run")
                let actual = rt.value(of: "out") ?? .null
                if actual != expected[index] {
                    lock.lock()
                    mismatches += 1
                    lock.unlock()
                }
            }
        }
        XCTAssertEqual(mismatches, 0)
    }
}
