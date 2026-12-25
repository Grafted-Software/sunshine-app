import Foundation

// Foundation only, so the Mac app (mac/) shares the same error copy.

/// Short, kind, specific copy for errors. Nil means stay quiet (a cancelled sign-in).
enum ErrorCopy {
    static func message(for error: Error) -> String? {
        if let auth = error as? AuthError {
            switch auth {
            case .cancelled: return nil
            case .failed: return "Sign-in didn't complete. Please try again."
            }
        }
        guard let api = error as? APIError else {
            return "Something went wrong. Please try again."
        }
        switch api {
        case .transport:
            return "Can't reach the server. Check your connection and try again."
        case .unauthorized:
            return "That username and password don't match. Please try again."
        case .http(let status, let code):
            switch code ?? "" {
            case "signup_closed":
                return "This server isn't taking new accounts. Ask its owner, or sign in instead."
            case "username_taken":
                return "That username is taken. Please try another one."
            case "too_many_devices":
                return "Your account is on as many devices as it can be. Remove one in Settings → Devices on another device, then try again."
            case "too_many_partners":
                return "You can have up to 5 partners. Remove one before inviting someone new."
            case "guardian_first":
                return "A parent or guardian has to confirm first. To invite someone else instead, remove the first invite in Settings."
            case "own_email":
                return "That's your own email. Enter a parent or guardian's."
            case "region":
                return "Sunshine isn't open to teens in your country yet."
            case "invite_throttled":
                return "You can re-send an invite once a day. Please try again tomorrow."
            case "email_failed":
                return "We couldn't send the email just now. Please try again in a little while."
            case "rate_limited":
                return "That was a lot of tries. Please wait a minute and try again."
            case "not_found":
                return "That's already gone."
            default:
                break
            }
            switch status {
            case 400: return "Something in that didn't look right. Please check it and try again."
            case 429, 503: return "The server is busy. Please try again in a minute."
            case 500...599: return "The server had a problem. Please try again in a little while."
            default: return "Something went wrong. Please try again."
            }
        }
    }
}
