import Testing
@testable import TelegramSupport

@Suite struct TelegramSignInTests {
    @Test func phoneNumbersAreSentInInternationalFormat() {
        #expect(TelegramAccount.phoneNumber("8613000000000") == "+8613000000000")
        #expect(TelegramAccount.phoneNumber("+44 7700-900 123") == "+447700900123")
        #expect(TelegramAccount.phoneNumber(" +1 (555) 010-0000 ") == "+15550100000")
    }

    @Test func telegramErrorsAreShownInWords() {
        #expect(TelegramFailure.telegram("PHONE_NUMBER_INVALID").errorDescription
                == "Telegram says this phone number is invalid. Enter it with the country code, starting with +.")
        #expect(TelegramFailure.telegram("FLOOD_WAIT_300").errorDescription
                == "Telegram has had too many sign-in attempts. Wait a while, then try again.")
        #expect(TelegramFailure.telegram("Too Many Requests: retry after 60").errorDescription
                == "Telegram has had too many sign-in attempts. Wait a while, then try again.")
        #expect(TelegramFailure.telegram("SOMETHING_NEW").errorDescription == "Telegram: SOMETHING_NEW")
    }
}
