import XCTest
@testable import TNTCore

final class KeyboardShortcutTests: XCTestCase {
    func testScreenshotModesHaveStablePersistedValues() {
        XCTAssertEqual(ScreenshotMode.allCases, [.fullScreen, .window, .selection])
        XCTAssertEqual(ScreenshotMode.fullScreen.rawValue, "fullScreen")
        XCTAssertEqual(ScreenshotMode.window.rawValue, "window")
        XCTAssertEqual(ScreenshotMode.selection.rawValue, "selection")
        XCTAssertNil(ScreenshotMode(rawValue: "unknown"))
    }

    func testOrdinaryTypingAndModifiersAreForwarded() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x04]), [
            .key(keyCode: 0, isDown: true, modifiers: 0),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 0, isDown: false, modifiers: 0),
        ])
        XCTAssertEqual(translator.process(modifiers: 0x02, keys: []), [
            .key(keyCode: 56, isDown: true, modifiers: 0x02),
        ])
        XCTAssertEqual(translator.process(modifiers: 0x02, keys: [0x06]), [
            .key(keyCode: 8, isDown: true, modifiers: 0x02),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 8, isDown: false, modifiers: 0),
            .key(keyCode: 56, isDown: false, modifiers: 0),
        ])
    }

    func testLoneCommandNeverBecomesSpotlight() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0x08, keys: []), [
            .key(keyCode: 55, isDown: true, modifiers: 0x08),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 55, isDown: false, modifiers: 0),
        ])
    }

    func testCommandTabRemainsNativeApplicationSwitcher() {
        var translator = TNTGoKeyboardTranslator()
        _ = translator.process(modifiers: 0x08, keys: [])
        XCTAssertEqual(translator.process(modifiers: 0x08, keys: [0x2B]), [
            .key(keyCode: 48, isDown: true, modifiers: 0x08),
        ])
        XCTAssertEqual(translator.process(modifiers: 0x08, keys: []), [
            .key(keyCode: 48, isDown: false, modifiers: 0x08),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 55, isDown: false, modifiers: 0),
        ])
    }

    func testCommandSpaceDoesNotProduceExtraSpotlight() {
        var translator = TNTGoKeyboardTranslator()
        _ = translator.process(modifiers: 0x08, keys: [])
        _ = translator.process(modifiers: 0x08, keys: [0x2C])
        _ = translator.process(modifiers: 0x08, keys: [])
        let output = translator.process(modifiers: 0, keys: [])
        XCTAssertFalse(output.contains(.action(.spotlight)))
    }

    func testPrintScreenBecomesMacScreenshot() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x46]), [
            .action(.screenshot),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [])
    }

    func testDedicatedVoiceKeyEmitsDictationPressAndRelease() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0xAC]), [
            .action(.dictation),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0xAC]), [])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .action(.dictationRelease),
        ])
        XCTAssertEqual(translator.reset(), [])
    }

    func testResetReleasesHeldVoiceKey() {
        var translator = TNTGoKeyboardTranslator()
        _ = translator.process(modifiers: 0, keys: [0xAC])
        XCTAssertEqual(translator.reset(), [.action(.dictationRelease)])
        XCTAssertEqual(translator.reset(), [])
    }

    func testFnOffF1UsageBecomesSpotlight() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0xA6]), [
            .action(.spotlight),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [])
    }

    func testStandardEscapeIsPreservedAndFnOffF2SwitchesApplications() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x29]), [
            .key(keyCode: 53, isDown: true, modifiers: 0),
        ])
        _ = translator.process(modifiers: 0, keys: [])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0xA5]), [
            .action(.back),
        ])
        _ = translator.process(modifiers: 0, keys: [])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0xA7]), [
            .action(.applicationSwitcher),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [])
    }

    func testFnLampOnFunctionKeysAndShortcuts() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x3A]), [
            .action(.spotlight),
        ])
        _ = translator.process(modifiers: 0, keys: [])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x3B]), [
            .action(.applicationSwitcher),
        ])
        _ = translator.process(modifiers: 0, keys: [])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x43]), [
            .key(keyCode: 109, isDown: true, modifiers: 0),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 109, isDown: false, modifiers: 0),
        ])
        for (usage, keyCode) in [
            (UInt8(0x40), UInt16(98)),
            (UInt8(0x41), UInt16(100)),
            (UInt8(0x42), UInt16(101)),
        ] {
            XCTAssertEqual(translator.process(modifiers: 0, keys: [usage]), [
                .key(keyCode: keyCode, isDown: true, modifiers: 0),
            ])
            XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
                .key(keyCode: keyCode, isDown: false, modifiers: 0),
            ])
        }
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x44]), [
            .key(keyCode: 103, isDown: true, modifiers: 0),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 103, isDown: false, modifiers: 0),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x45]), [
            .key(keyCode: 111, isDown: true, modifiers: 0),
        ])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
            .key(keyCode: 111, isDown: false, modifiers: 0),
        ])
    }

    func testConsumerControlsAndAlternateBrightnessKeys() {
        var translator = TNTGoKeyboardTranslator()
        XCTAssertEqual(translator.processConsumerUsage(0x00E2), [.action(.mute)])
        XCTAssertEqual(translator.processConsumerUsage(0x00E9), [.action(.volumeUp)])
        XCTAssertEqual(translator.processConsumerUsage(0x00EA), [.action(.volumeDown)])
        XCTAssertEqual(translator.processConsumerUsage(0x006F), [.action(.brightnessUp)])
        XCTAssertEqual(translator.processConsumerUsage(0x0070), [.action(.brightnessDown)])
        XCTAssertEqual(translator.processConsumerUsage(0), [])
        XCTAssertEqual(translator.process(modifiers: 0, keys: [0x69]), [.action(.brightnessDown)])
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [])
    }

    func testF10AndF11RemainStandardKeys() {
        var translator = TNTGoKeyboardTranslator()
        for (usage, keyCode) in [
            (UInt8(0x43), UInt16(109)),
            (UInt8(0x44), UInt16(103)),
        ] {
            XCTAssertEqual(translator.process(modifiers: 0, keys: [usage]), [
                .key(keyCode: keyCode, isDown: true, modifiers: 0),
            ])
            XCTAssertEqual(translator.process(modifiers: 0, keys: []), [
                .key(keyCode: keyCode, isDown: false, modifiers: 0),
            ])
        }
    }

    func testResetReleasesOnlyForwardedKeys() {
        var translator = TNTGoKeyboardTranslator()
        _ = translator.process(modifiers: 0x0A, keys: [0x46, 0x04])
        let output = translator.reset()
        XCTAssertEqual(output, [
            .key(keyCode: 0, isDown: false, modifiers: 0x0A),
            .key(keyCode: 56, isDown: false, modifiers: 0),
            .key(keyCode: 55, isDown: false, modifiers: 0),
        ])
        XCTAssertEqual(translator.reset(), [])
    }

    func testResetThenCommandReleaseDoesNotProduceAction() {
        var translator = TNTGoKeyboardTranslator()
        _ = translator.process(modifiers: 0x08, keys: [])
        _ = translator.reset()
        XCTAssertEqual(translator.process(modifiers: 0, keys: []), [])
    }
}
