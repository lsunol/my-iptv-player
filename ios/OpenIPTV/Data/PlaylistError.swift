import Foundation

enum NetworkFailure: Equatable {
    case timeout
    case unknownHost
    case connect
}

/// Every way a playlist or catalogue load can fail. Each case maps to an
/// actionable message; "unknown error" is a bug (AGENTS.md).
enum PlaylistError: Error, Equatable {
    case invalidUrl
    case http(Int)
    case html
    case empty
    case malformed
    case tooLarge(Int64)
    case network(NetworkFailure)
    case unknown

    /// The text to show, unresolved. Arguments are only numbers.
    var userMessage: UiText {
        switch self {
        case .invalidUrl: return UiText("err_invalid_url")
        case .http(let code):
            switch code {
            case 401, 403: return UiText("err_http_auth", .int(code))
            case 404: return UiText("err_http_not_found")
            case 500...599: return UiText("err_http_server", .int(code))
            default: return UiText("err_http_other", .int(code))
            }
        case .html: return UiText("err_html")
        case .empty: return UiText("err_empty")
        case .malformed: return UiText("err_malformed")
        case .tooLarge(let bytes):
            return UiText("err_too_large", .int(Int(bytes / 1_000_000)), .int(Int(PlaylistRepository.maxBytes / 1_000_000)))
        case .network(.timeout): return UiText("err_timeout")
        case .network(.unknownHost): return UiText("err_unknown_host")
        case .network(.connect): return UiText("err_connect")
        // Never project an arbitrary error description: the URL (and its
        // credentials) may be part of it.
        case .unknown: return UiText("err_load_failed")
        }
    }

    /// Maps a transport error. Cancellation is rethrown as `CancellationError`
    /// so it is never shown as a failure.
    static func from(_ error: Error) -> Error {
        if let error = error as? PlaylistError { return error }
        if error is CancellationError { return error }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCancelled: return CancellationError()
            case NSURLErrorTimedOut: return PlaylistError.network(.timeout)
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return PlaylistError.network(.unknownHost)
            case NSURLErrorBadURL, NSURLErrorUnsupportedURL: return PlaylistError.invalidUrl
            default: return PlaylistError.network(.connect)
            }
        }
        return PlaylistError.unknown
    }
}
