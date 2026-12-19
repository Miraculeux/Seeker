import Observation
import XCTest
@testable import Seeker

final class LocalizationTests: XCTestCase {
    func testSystemLanguageUsesPreferredSupportedLanguage() {
        XCTAssertEqual(AppLanguage.system.resolved(preferences: ["zh-Hans-CN", "en"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.system.resolved(preferences: ["en-US", "zh-Hans"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferences: ["fr-FR"]), .english)
        XCTAssertEqual(AppLanguage.english.resolved(preferences: ["zh-Hans"]), .english)
    }

    @MainActor
    func testChangingLanguageInvalidatesObservedStringsAndPersists() throws {
        let suite = "LocalizationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let localization = Localization { UserDefaults(suiteName: suite)! }
        XCTAssertEqual(localization.language, .system)
        localization.setLanguage(.english)
        let changed = expectation(description: "A view reading a string is invalidated")
        withObservationTracking {
            XCTAssertEqual(localization.string("General"), "General")
        } onChange: {
            changed.fulfill()
        }
        localization.setLanguage(.simplifiedChinese)
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(localization.string("General"), "通用")
        XCTAssertEqual(Localization { UserDefaults(suiteName: suite)! }.string("Follow System"), "跟随系统")
        localization.setLanguage(.system)
        XCTAssertEqual(Localization { UserDefaults(suiteName: suite)! }.language, .system)
    }

    func testTranslationsCoverEnglishKeysAndFormatArguments() throws {
        func strings(_ language: AppLanguage) throws -> [String: String] {
            let url = try XCTUnwrap(language.bundle.url(forResource: "Localizable", withExtension: "strings"))
            return try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: url))
        }
        let english = try strings(.english)
        let chinese = try strings(.simplifiedChinese)
        XCTAssertEqual(Set(english.keys), Set(chinese.keys))
        func placeholders(_ text: String) -> [String] {
            text.matches(of: /%(?:\d+\$)?(?:@|%|[.0-9]*[fd])/).map {
                String($0.output).replacing(/%[0-9]+\$/, with: "%")
            }.sorted()
        }
        for (key, value) in english {
            let translation = try XCTUnwrap(chinese[key])
            XCTAssertFalse(translation.isEmpty, key)
            XCTAssertEqual(placeholders(value), placeholders(translation), key)
        }
    }
}
