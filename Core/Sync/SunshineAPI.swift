import CryptoKit
import Foundation

// MARK: - Errors

enum APIError: Error, Equatable {
    /// 401. On an authorized call the client has already reported it through `onUnauthorized`.
    case unauthorized
    /// Any other non-2xx. `code` is the server's `{error}` string when present.
    case http(status: Int, code: String?)
    /// No response, or a response that couldn't be decoded.
    case transport
}

// MARK: - Models (field names match the server contract exactly)

struct ServerInfo: Decodable, Equatable {
    let mode: String // "managed" | "self"
    let auth: String // "workos" | "local"
    let version: String
}

struct DeviceInfo: Encodable, Equatable {
    #if os(macOS)
    var platform = "macos"
    #else
    var platform = "ios"
    #endif
    var name: String
    /// `Keychain.installId()`: the server reuses the device row for the same install.
    var installId: String?

    enum CodingKeys: String, CodingKey {
        case platform
        case name
        case installId = "install_id"
    }
}

struct ServerSettings: Codable, Equatable {
    var name: String
    var tz: String
    var digestFreq: String // "daily" | "weekly"
    var digestHour: Int
    var thresholds: Thresholds
    var testUntil: Date?
    /// True only for the accounts the server lists in `DEVELOPER_EMAILS` (1.7.13): Settings → Developer.
    var developer: Bool?
    /// "adult" | "teen", once the age question is answered.
    var age: String?
    /// While a teen's reports are held: "needed" until a parent or guardian confirms, "region" where teens can't join yet.
    var guardian: String?

    enum CodingKeys: String, CodingKey {
        case name
        case tz
        case digestFreq = "digest_freq"
        case digestHour = "digest_hour"
        case thresholds
        case testUntil = "test_until"
        case developer
        case age
        case guardian
    }
}

/// `GET /v1/model`: the stage 2 model the server offers. The app downloads
/// `url` with its device token and checks `sha256` before installing it.
struct ModelDescriptor: Codable, Equatable {
    var name: String
    var version: String
    var url: URL
    var sha256: String
    var bytes: Int
}

/// `PUT /v1/settings`. Nil fields are omitted and left unchanged on the server.
struct SettingsUpdate: Encodable, Equatable {
    var name: String? = nil
    var tz: String? = nil
    var digestFreq: String? = nil
    var digestHour: Int? = nil
    var thresholds: Thresholds? = nil

    enum CodingKeys: String, CodingKey {
        case name
        case tz
        case digestFreq = "digest_freq"
        case digestHour = "digest_hour"
        case thresholds
    }
}

struct Heartbeat: Encodable, Equatable {
    let at: Date
    let sharing: Bool
    let os: String
    let appVersion: String

    enum CodingKeys: String, CodingKey {
        case at
        case sharing
        case os
        case appVersion = "app_version"
    }
}

/// Nil fields are omitted. The Safari extension sends no heartbeat.
struct SyncBody: Encodable, Equatable {
    let heartbeat: Heartbeat?
    let events: [OutgoingEvent]
    var safariSeenAt: Date? = nil

    enum CodingKeys: String, CodingKey {
        case heartbeat
        case events
        case safariSeenAt = "safari_seen_at"
    }
}

struct Partner: Decodable, Equatable, Identifiable {
    let id: String
    let email: String
    let status: String // "pending" | "active" | "stopped"
}

/// One alert from `GET /v1/reports`, worded by the server as the partner emails word it.
struct AlertReport: Decodable, Equatable, Identifiable {
    let id: String
    let at: Date
    /// "Safari — example.com", "Windows — Chrome", or the site or app.
    let place: String
    let what: String
    /// "" when the app didn't say.
    let evidence: String
    /// "" unless it's a model's score.
    let confidence: String
    let tier: String // "digest" | "urgent"
    let test: Bool
    let status: String // "emailed" | "next_report" | "reported"
    let reportedAt: Date?
    /// The user marked it as a false alarm; nil from a server before Nov 5.
    var falseAlarm: Bool?
    /// A report has shown the mark to the partners, so it can't be taken back.
    var falseAlarmLocked: Bool?

    enum CodingKeys: String, CodingKey {
        case id, at, what, evidence, confidence, tier, test, status
        case place = "where"
        case reportedAt = "reported_at"
        case falseAlarm = "false_alarm"
        case falseAlarmLocked = "false_alarm_locked"
    }
}

struct ServerDevice: Decodable, Equatable, Identifiable {
    let id: String
    let platform: String
    let name: String
    let sharing: Bool
    let lastSyncAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case platform
        case name
        case sharing
        case lastSyncAt = "last_sync_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        platform = try container.decode(String.self, forKey: .platform)
        name = try container.decode(String.self, forKey: .name)
        // The server stores this as a SQLite integer, so accept 0/1 as well as a bool.
        if let flag = try? container.decode(Bool.self, forKey: .sharing) {
            sharing = flag
        } else {
            sharing = (try container.decode(Int.self, forKey: .sharing)) != 0
        }
        lastSyncAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncAt)
    }
}

private struct TokenResponse: Decodable { let token: String }
private struct ErrorBody: Decodable { let error: String }
private struct Items<T: Decodable>: Decodable { let items: [T] }
private struct SyncResponse: Decodable { let settings: ServerSettings }

private struct TestModeResponse: Decodable {
    let testUntil: Date?
    enum CodingKeys: String, CodingKey { case testUntil = "test_until" }
}

private struct RegisterBody: Encodable {
    let username: String
    let password: String
    let name: String
    let email: String? // omitted when nil; the server rejects null
    let device: DeviceInfo
}

private struct LoginBody: Encodable {
    let username: String
    let password: String
    let device: DeviceInfo
}

private struct WorkOSTokenBody: Encodable {
    let code: String
    let verifier: String
}

private struct EmailBody: Encodable { let email: String }
private struct AgeBody: Encodable { let group: String }
private struct AgeRules: Decodable { let teens: Bool }

private struct MonitoringBody: Encodable {
    let source: String
    let state: String
    let count: Int? // "apps" only (required there); nil is omitted
    let previous: Int?
}

private struct MonitoringResponse: Decodable {
    let ok: Bool
    let emailed: Bool
}

// MARK: - JSON

/// One date format for everything sent, stored or read: ISO-8601 UTC with
/// fractional seconds and `Z`. Reads accept timestamps without fractions too.
enum SunshineJSON {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(CaptureDateCoding.string(from: date))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = CaptureDateCoding.date(from: string) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Expected an ISO-8601 date"
                )
            }
            return date
        }
        return decoder
    }()
}

// MARK: - PKCE

enum PKCE {
    /// 32 random bytes, base64url. `SystemRandomNumberGenerator` is the OS CSPRNG.
    static func verifier() -> String {
        base64url(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Client

/// Async client for the Sunshine server. Every call with a token sends
/// `Authorization: Bearer`. A 401 on such a call invokes `onUnauthorized`
/// (AuthSession signs out) and throws `.unauthorized`. Responses carrying
/// settings update the cached thresholds and test-mode end in `CaptureDefaults`.
final class SunshineAPI {
    let baseURL: URL
    private let token: () -> String?
    private let onUnauthorized: () -> Void

    private static let session = URLSession(configuration: .ephemeral)

    init(
        baseURL: URL,
        token: @escaping () -> String? = { nil },
        onUnauthorized: @escaping () -> Void = {}
    ) {
        self.baseURL = baseURL
        self.token = token
        self.onUnauthorized = onUnauthorized
    }

    // MARK: Auth

    func info() async throws -> ServerInfo {
        try await call("GET", "v1/info")
    }

    /// Returns the new device token.
    func register(
        username: String,
        password: String,
        name: String,
        email: String?,
        device: DeviceInfo
    ) async throws -> String {
        let body = RegisterBody(
            username: username,
            password: password,
            name: name,
            email: email,
            device: device
        )
        let response: TokenResponse = try await call("POST", "v1/auth/register", body: encode(body))
        return response.token
    }

    /// Public, no token: this install lost its sign-in without the user choosing it (a refused or wiped token). The
    /// server treats it as a sign-out (Dec 16).
    func reportLostSignIn(installId: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["install_id": installId, "platform": DeviceInfo(name: "").platform])
        _ = try await send("POST", "v1/devices/lost-sign-in", body: body)
    }

    /// Returns the new device token.
    func login(username: String, password: String, device: DeviceInfo) async throws -> String {
        let body = LoginBody(username: username, password: password, device: device)
        let response: TokenResponse = try await call("POST", "v1/auth/login", body: encode(body))
        return response.token
    }

    /// The page `ASWebAuthenticationSession` opens for managed sign-in.
    func workosStartURL(challenge: String, device: DeviceInfo) -> URL {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/auth/workos/start"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "challenge", value: challenge),
            URLQueryItem(name: "platform", value: device.platform),
            URLQueryItem(name: "name", value: device.name)
        ] + (device.installId.map { [URLQueryItem(name: "install_id", value: $0)] } ?? [])
        return components.url!
    }

    /// Returns the new device token.
    func workosToken(code: String, verifier: String) async throws -> String {
        let body = WorkOSTokenBody(code: code, verifier: verifier)
        let response: TokenResponse = try await call("POST", "v1/auth/workos/token", body: encode(body))
        return response.token
    }

    // MARK: Age

    /// Public, before sign-in: whether 13 to 17 can join from here. A server from before the question has no such route
    /// and takes everyone.
    func teensCanJoin() async throws -> Bool {
        do {
            let rules: AgeRules = try await call("GET", "v1/age-rules")
            return rules.teens
        } catch APIError.http(404, _) {
            return true
        } catch APIError.unauthorized {
            return true // the same, on a server that asks every unknown route for a token
        }
    }

    /// `PUT /v1/age`. The server never turns a teen account back into an adult one.
    func setAge(_ group: AgeGroup) async throws {
        do {
            _ = try await send("PUT", "v1/age", body: encode(AgeBody(group: group.rawValue)))
        } catch APIError.http(404, _) {
            // A server from before the question.
        }
    }

    // MARK: Sync and settings

    @discardableResult
    func sync(_ body: SyncBody) async throws -> ServerSettings {
        let response: SyncResponse = try await call("POST", "v1/sync", body: encode(body))
        Self.cache(response.settings)
        return response.settings
    }

    func settings() async throws -> ServerSettings {
        let settings: ServerSettings = try await call("GET", "v1/settings")
        Self.cache(settings)
        return settings
    }

    /// `GET /v1/config?client=ios` with `If-None-Match`: this client's tuning
    /// JSON (the server's `tuning-ios.json`, else the shared `tuning.json`) and
    /// its ETag, or nil when it hasn't changed (304). 404 (`no_config`) when
    /// there's none. A few hundred bytes, asked once per launch.
    func tuning(etag: String?) async throws -> (data: Data, etag: String?)? {
        // The Mac has its own file (`tuning-macos.json`, the server's README "Detection tuning").
        #if os(macOS)
        let client = "macos"
        #else
        let client = "ios"
        #endif
        var request = authorizedRequest(for: Self.url(baseURL, "v1/config?client=\(client)"))
        request.timeoutInterval = 15
        // Our own If-None-Match, so the 304 comes back as itself.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let result: (Data, URLResponse)
        do {
            result = try await Self.session.data(for: request)
        } catch {
            throw APIError.transport
        }
        let response = result.1 as? HTTPURLResponse
        switch response?.statusCode ?? 0 {
        case 304:
            return nil
        case 200..<300:
            return (result.0, response?.value(forHTTPHeaderField: "ETag"))
        case 401:
            throw APIError.unauthorized
        case let status:
            let code = (try? JSONDecoder().decode(ErrorBody.self, from: result.0))?.error
            throw APIError.http(status: status, code: code)
        }
    }

    /// 404 (`APIError.http(404, "no_model")`) when the server offers none.
    /// A server older than model slots ignores `slot` and answers with Freepik;
    /// `Stage2ModelStore` checks the name.
    /// Settings → Developer → Upload flagged captures (`FlaggedUpload`). 403 for any account but a developer's.
    func uploadFlagged(_ capture: FlaggedCapture) async throws {
        _ = try await send("POST", "v1/dev/captures", body: try encode(capture))
    }

    /// `features=1`: this app can run the Freepik that also outputs its features (`FreepikHead`). A server without
    /// one answers as before.
    func model(_ model: Stage2Model) async throws -> ModelDescriptor {
        let features = model == .freepik ? "&features=1" : ""
        return try await call("GET", "v1/model?slot=\(model.serverSlot)\(features)")
    }

    /// A GET with the device token, for a download task on another session.
    func authorizedRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if let token = token() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    @discardableResult
    func updateSettings(_ update: SettingsUpdate) async throws -> ServerSettings {
        let settings: ServerSettings = try await call("PUT", "v1/settings", body: encode(update))
        Self.cache(settings)
        return settings
    }

    /// Returns when test mode ends.
    @discardableResult
    func startTestMode() async throws -> Date? {
        let response: TestModeResponse = try await call("POST", "v1/test-mode")
        CaptureDefaults.testUntil = response.testUntil
        return response.testUntil
    }

    func endTestMode() async throws {
        let _: TestModeResponse = try await call("DELETE", "v1/test-mode")
        CaptureDefaults.testUntil = nil
    }

    // MARK: Partners, devices, account

    func partners() async throws -> [Partner] {
        let response: Items<Partner> = try await call("GET", "v1/partners")
        return response.items
    }

    /// 409 `too_many_partners` and 502 `email_failed` arrive as `.http`.
    func addPartner(email: String) async throws -> Partner {
        try await call("POST", "v1/partners", body: encode(EmailBody(email: email)))
    }

    /// 404 `not_found`, or 502 `email_failed` (an active partner couldn't be told,
    /// so the server keeps them), arrive as `.http`.
    func removePartner(id: String) async throws {
        _ = try await send("DELETE", "v1/partners/\(id)")
    }

    func devices() async throws -> [ServerDevice] {
        let response: Items<ServerDevice> = try await call("GET", "v1/devices")
        return response.items
    }

    func removeDevice(id: String) async throws {
        _ = try await send("DELETE", "v1/devices/\(id)")
    }

    /// The user's alerts of the last `days`, newest first, as their partners were sent them.
    func reports() async throws -> (items: [AlertReport], days: Int) {
        let response: ReportsResponse = try await call("GET", "v1/reports")
        return (response.items, response.days)
    }

    private struct ReportsResponse: Decodable {
        let items: [AlertReport]
        let days: Int
    }

    /// Marks one of the user's alerts as a false alarm, or takes the mark back,
    /// before its report goes out; the report shows the mark to the partners.
    /// 409 once the report has gone out; 404 for a test event.
    func setFalseAlarm(id: String, _ falseAlarm: Bool) async throws {
        let body = try SunshineJSON.encoder.encode(FalseAlarmBody(falseAlarm: falseAlarm))
        _ = try await send("POST", "v1/reports/\(id)/false-alarm", body: body)
    }

    private struct FalseAlarmBody: Encodable {
        let falseAlarm: Bool

        enum CodingKeys: String, CodingKey {
            case falseAlarm = "false_alarm"
        }
    }

    /// Sends the next report now. 409 without a confirmed partner, 429 within 10 minutes of the last one.
    func sendReportNow() async throws {
        _ = try await send("POST", "v1/reports/send-now")
    }

    func deleteAccount() async throws {
        _ = try await send("DELETE", "v1/account")
    }

    /// `POST /v1/monitoring`. `source` is "screen" | "safari" | "account" | "apps", `state` "off" | "on".
    /// "apps" must send `count` (and `previous` when it's known); the others send neither.
    /// Returns whether partners were emailed.
    func setMonitoring(source: String, state: String, count: Int? = nil, previous: Int? = nil) async throws -> Bool {
        let body = MonitoringBody(source: source, state: state, count: count, previous: previous)
        let response: MonitoringResponse = try await call("POST", "v1/monitoring", body: encode(body))
        return response.emailed
    }

    // MARK: Transport

    private static func cache(_ settings: ServerSettings) {
        CaptureDefaults.thresholds = settings.thresholds
        CaptureDefaults.testUntil = settings.testUntil
    }

    /// `path` may carry a query ("v1/model?slot=mobilenet"), which
    /// `appendingPathComponent` alone would percent-encode into the path.
    static func url(_ base: URL, _ path: String) -> URL {
        let parts = path.split(separator: "?", maxSplits: 1)
        let url = base.appendingPathComponent(String(parts.first ?? ""))
        guard parts.count == 2, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.percentEncodedQuery = String(parts[1])
        return components.url ?? url
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        try SunshineJSON.encoder.encode(value)
    }

    private func call<T: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> T {
        let data = try await send(method, path, body: body)
        do {
            return try SunshineJSON.decoder.decode(T.self, from: data)
        } catch {
            CaptureLog.line("api-decode-failed \(method) \(path)")
            throw APIError.transport
        }
    }

    private func send(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: Self.url(baseURL, path))
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let token = self.token()
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let result: (Data, URLResponse)
        do {
            result = try await Self.session.data(for: request)
        } catch {
            throw APIError.transport
        }
        let (data, response) = result
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            if token != nil {
                onUnauthorized()
            }
            throw APIError.unauthorized
        }
        guard (200..<300).contains(status) else {
            let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw APIError.http(status: status, code: code)
        }
        return data
    }
}
