import XCTest
@testable import VibeMonitoringCore

final class AppLanguageTests: XCTestCase {
    func testSystemUsesFirstSupportedLanguageAndEnglishFallback() {
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ru-RU", "en"]), .russian)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["de-DE", "ru_KZ"]), .russian)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["en-GB", "ru"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fr"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: []), .english)
    }

    func testExplicitChoiceOverridesSystemAndRoundTrips() {
        XCTAssertEqual(AppLanguage.russian.resolved(preferred: ["en"]), .russian)
        XCTAssertEqual(AppLanguage.english.resolved(preferred: ["ru"]), .english)
        for option in AppLanguage.allCases {
            XCTAssertEqual(AppLanguage(rawValue: option.rawValue), option)
        }
    }
}

extension AppLanguageTests {
    func testAppCatalogsHaveMatchingKeysAndArguments() throws {
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets")
        func catalog(_ language: String) throws -> [String: String] {
            let url = assets.appendingPathComponent("\(language).lproj/Localizable.strings")
            let data = try Data(contentsOf: url)
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        }
        let english = try catalog("en"), russian = try catalog("ru")
        XCTAssertEqual(Set(english.keys), Set(russian.keys))
        let pattern = try NSRegularExpression(pattern: #"%(?:%|@|lld|\.\d+f)"#)
        func arguments(_ string: String) -> [String] {
            pattern.matches(in: string, range: NSRange(string.startIndex..., in: string)).map {
                (string as NSString).substring(with: $0.range)
            }
        }
        for (key, translation) in russian {
            XCTAssertFalse(translation.isEmpty, key)
            XCTAssertEqual(arguments(key), arguments(translation), key)
        }
        let bundle = try XCTUnwrap(Bundle(url: assets))
        XCTAssertEqual(AppLanguage.russian.string("Language", in: bundle), "Язык")
        XCTAssertEqual(AppLanguage.english.string("Language", in: bundle), "Language")
        XCTAssertEqual(AppLanguage.russian.string("Untranslated test", in: bundle), "Untranslated test")
    }
}
