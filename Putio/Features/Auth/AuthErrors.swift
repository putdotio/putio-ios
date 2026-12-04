import Foundation
import PutioSDK

struct AuthErrors {
    static func localizeTwoFactorAuthError(error: PutioSDKError) -> PutioLocalizedError {
        let invalidCode = PutioLocalizedError(
            message: NSLocalizedString("The code you entered is invalid", comment: ""),
            recoverySuggestion: .instruction(description: NSLocalizedString("Please check your code and try again.", comment: ""))
        )

        return api.localizeError(
            error: error,
            localizers: ["invalid_code", "INVALID_VALUE", "code_not_found"].map { errorType in
                APIErrorLocalizer(matcher: .errorType(errorType), localize: { _ in invalidCode })
            }
        )
    }
}
