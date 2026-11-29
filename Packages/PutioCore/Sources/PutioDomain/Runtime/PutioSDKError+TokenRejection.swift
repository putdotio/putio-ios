import PutioSDK

extension PutioSDKError {
  static let tokenRejectionTypes: Set<String> = ["invalid_grant", "invalid_token"]

  var rejectsToken: Bool {
    switch statusCode {
    case 401: true
    case 403: apiErrorType.map(Self.tokenRejectionTypes.contains) ?? false
    default: false
    }
  }
}
