import Foundation
import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class LocalizedFormatStyleTests: XCTestCase {
    private final class LocaleEnvironment: LoomEnvironment {
        let loomLocale: Locale
        let loomTimeZone = TimeZone(secondsFromGMT: 0) ?? .current

        init(_ identifier: String) {
            loomLocale = Locale(identifier: identifier)
        }

        func localized(_ key: String) -> String { key }
    }

    private func eval(_ expression: String, env: LoomEnvironment) throws -> Value {
        let doc = try LoomCompiler.compile("state out = nil\non run { out = \(expression) }\nText(\"\")")
        let runtime = LoomRuntime(document: doc, environment: env)
        _ = runtime.handle("run")
        return runtime.value(of: "out") ?? .null
    }

    #if canImport(Darwin)
    private func expected(_ seconds: Int, locale: String) -> String? {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: locale)
        formatter.calendar = calendar
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.unitsStyle = .full
        return formatter.string(from: TimeInterval(seconds))
    }
    #endif

    func testFullDurationSpellsUnitsOutInTheLocale() throws {
        #if canImport(Darwin)
        for locale in ["en_US", "ru_RU", "de_DE", "ja_JP"] {
            let env = LocaleEnvironment(locale)
            for seconds in [1, 59, 60, 65, 3599, 3600, 3601, 3661, 7325, 90061] {
                XCTAssertEqual(try eval("formatDuration(\(seconds), \"full\")", env: env).asString, expected(seconds, locale: locale), "\(locale) \(seconds)")
            }
        }
        XCTAssertEqual(try eval("formatDuration(65, \"full\")", env: LocaleEnvironment("en_US")).asString, "1 minute, 5 seconds")
        #endif
        XCTAssertEqual(try eval("formatDuration(-1, \"full\")", env: LocaleEnvironment("en_US")), .null)
    }

    func testAbbreviatedDurationIsUnchangedWithoutAStyle() throws {
        let env = LocaleEnvironment("en_US")
        XCTAssertEqual(try eval("formatDuration(3665)", env: env), try eval("formatDuration(3665, nil)", env: env))
    }

    func testDurationsReadTheSameOnEveryPlatform() throws {
        let cases: [(String, String, String)] = [
            ("en_US", "0", "0s"),
            ("en_US", "59.9", "59s"),
            ("en_US", "3605", "1h 5s"),
            ("en_US", "3689", "1h 1m"),
            ("en_US", "3690", "1h 2m"),
            ("en_US", "7199", "2h"),
            ("en_US", "86399", "1d"),
            ("en_US", "89999", "1d 1h"),
            ("en_US", "90061", "1d 1h"),
            ("ru_RU", "3690", "1 ч 2 мин"),
            ("en_US", "0, \"full\"", "0 seconds"),
            ("en_US", "119.9, \"full\"", "1 minute, 59 seconds"),
            ("en_US", "3599, \"full\"", "59 minutes, 59 seconds"),
            ("en_US", "90061, \"full\"", "25 hours, 1 minute, 1 second"),
            ("ru_RU", "65, \"full\"", "1 минута 5 секунд"),
            ("ru_RU", "7200, \"full\"", "2 часа"),
            ("es_ES", "65, \"full\"", "1 minuto y 5 segundos"),
        ]
        for (locale, arguments, text) in cases {
            XCTAssertEqual(try eval("formatDuration(\(arguments))", env: LocaleEnvironment(locale)), .string(text), "\(locale) \(arguments)")
        }
    }

    func testDateTimeSecondsMatchesMediumDateAndMediumTimeInEachLocale() throws {
        for locale in ["en_US", "ru_RU", "de_DE", "ja_JP", "ar_EG"] {
            for zone in [0, 4 * 3600, -7 * 3600] {
                let env = ZonedEnvironment(locale, zone: zone)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: locale)
                formatter.timeZone = env.loomTimeZone
                formatter.dateStyle = .medium
                formatter.timeStyle = .medium
                for timestamp in [1_700_000_000, 1_791_626_405, 946_684_799] {
                    XCTAssertEqual(try eval("formatDate(\(timestamp), \"dateTimeSeconds\")", env: env).asString,
                                   formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp))), "\(locale) \(zone) \(timestamp)")
                }
            }
        }
    }

    private final class ZonedEnvironment: LoomEnvironment {
        let loomLocale: Locale
        let loomTimeZone: TimeZone

        init(_ identifier: String, zone: Int) {
            loomLocale = Locale(identifier: identifier)
            loomTimeZone = TimeZone(secondsFromGMT: zone) ?? .current
        }

        func localized(_ key: String) -> String { key }
    }
}
