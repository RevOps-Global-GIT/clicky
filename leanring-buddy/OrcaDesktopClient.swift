//
//  OrcaDesktopClient.swift
//  leanring-buddy
//
//  RevOps Orca API client for the desktop companion surface.
//

import AVFoundation
import Foundation

@MainActor
final class OrcaDesktopClient {
    struct LabeledImage {
        let data: Data
        let label: String
    }

    struct RealtimeSession {
        let clientSecret: String
        let openAISessionID: String?
        let model: String?
        let sessionUpdate: [String: Any]
    }

    private struct VoiceTurnResponse: Decodable {
        struct AudioPayload: Decodable {
            let contentType: String?
            let base64: String
        }

        let ok: Bool?
        let reply: String?
        let replyText: String?
        let audio: AudioPayload?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case ok
            case reply
            case replyText = "reply_text"
            case audio
            case error
        }
    }

    private let baseURL: URL
    private let session: URLSession
    private let userDefaults: UserDefaults
    private var audioPlayer: AVAudioPlayer?

    var isPlaying: Bool {
        audioPlayer?.isPlaying == true
    }

    init(
        baseURLString: String = AppBundleConfiguration.stringValue(forKey: "OrcaBaseURL")
            ?? "https://orca.revopsglobal.com",
        session: URLSession? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.baseURL = URL(string: baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))!
        self.userDefaults = userDefaults

        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 45
            configuration.timeoutIntervalForResource = 90
            configuration.waitsForConnectivity = true
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            self.session = URLSession(configuration: configuration)
        }
    }

    func sendVoiceTurn(
        transcript: String,
        screenImages: [LabeledImage],
        playAudio: Bool = true
    ) async throws -> String {
        let selectedImage = screenImages.first
        let promptText = makePromptText(transcript: transcript, screenImages: screenImages)
        let boundary = "Boundary-\(UUID().uuidString)"

        let requestStartedAt = Date()
        let (data, httpResponse) = try await performAuthenticatedRequest {
            var request = try makeRequest(path: "/api/voice-turn")
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "X-Orca-Desktop-Fast-Path")
            request.httpBody = makeVoiceTurnMultipartBody(
                boundary: boundary,
                message: promptText,
                image: selectedImage
            )
            return request
        }
        let requestDurationMs = Int(Date().timeIntervalSince(requestStartedAt) * 1000)
        let httpStatusCode = httpResponse.statusCode
        let payload = try? JSONDecoder().decode(VoiceTurnResponse.self, from: data)
        print("⏱️ Orca voice turn API: \(requestDurationMs)ms HTTP \(httpStatusCode)")

        guard (200...299).contains(httpStatusCode), payload?.ok != false else {
            let message = payload?.error
                ?? String(data: data, encoding: .utf8)
                ?? "Orca returned HTTP \(httpStatusCode)."
            throw NSError(
                domain: "OrcaDesktopClient",
                code: httpStatusCode,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }

        guard let responseText = (payload?.replyText ?? payload?.reply)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !responseText.isEmpty else {
            throw NSError(
                domain: "OrcaDesktopClient",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Orca returned an empty reply."]
            )
        }

        if playAudio, let audioPayload = payload?.audio {
            try playAudioPayload(audioPayload)
        }

        return responseText
    }

    func fetchRealtimeSession() async throws -> RealtimeSession {
        let (data, httpResponse) = try await performAuthenticatedRequest {
            var request = try makeRequest(path: "/api/realtime-session")
            request.httpBody = Data("{}".utf8)
            return request
        }
        let httpStatusCode = httpResponse.statusCode
        guard (200...299).contains(httpStatusCode) else {
            let responseText = String(data: data, encoding: .utf8) ?? "Orca returned HTTP \(httpStatusCode)."
            throw NSError(
                domain: "OrcaDesktopClient",
                code: httpStatusCode,
                userInfo: [NSLocalizedDescriptionKey: responseText]
            )
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientSecret = json["client_secret"] as? String,
              let sessionUpdate = json["session_update"] as? [String: Any] else {
            throw NSError(
                domain: "OrcaDesktopClient",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Orca realtime session response was missing required fields."]
            )
        }

        return RealtimeSession(
            clientSecret: clientSecret,
            openAISessionID: json["openai_session_id"] as? String,
            model: json["model"] as? String,
            sessionUpdate: sessionUpdate
        )
    }

    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
    }

    private func performAuthenticatedRequest(_ requestBuilder: () throws -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        _ = try await ensureSessionBearerToken()

        var request = try requestBuilder()
        var (data, response) = try await session.data(for: request)
        var httpResponse = try Self.httpResponse(from: response)

        if httpResponse.statusCode == 401, try await refreshSessionBearerTokenForRetry() {
            request = try requestBuilder()
            (data, response) = try await session.data(for: request)
            httpResponse = try Self.httpResponse(from: response)
        }

        return (data, httpResponse)
    }

    private func ensureSessionBearerToken() async throws -> String? {
        if let token = Self.sessionBearerToken(userDefaults: userDefaults) {
            return token
        }

        return try await signInWithSharedPIN()
    }

    private func refreshSessionBearerTokenForRetry() async throws -> Bool {
        userDefaults.removeObject(forKey: "OrcaSessionBearerToken")
        return try await signInWithSharedPIN() != nil
    }

    private func signInWithSharedPIN() async throws -> String? {
        guard let sharedPIN = Self.sharedPIN(userDefaults: userDefaults) else {
            return nil
        }

        var request = URLRequest(url: endpointURL(path: "/api/auth/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "pin": sharedPIN,
            "trustedDevice": true,
        ])

        let (data, response) = try await session.data(for: request)
        let httpStatusCode = try Self.httpResponse(from: response).statusCode
        guard (200...299).contains(httpStatusCode) else {
            let responseText = String(data: data, encoding: .utf8) ?? "Orca login returned HTTP \(httpStatusCode)."
            throw NSError(
                domain: "OrcaDesktopClient",
                code: httpStatusCode,
                userInfo: [NSLocalizedDescriptionKey: responseText]
            )
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionToken = (json["sessionToken"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !sessionToken.isEmpty else {
            throw NSError(
                domain: "OrcaDesktopClient",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "Orca login response was missing a session token."]
            )
        }

        userDefaults.set(sessionToken, forKey: "OrcaSessionBearerToken")
        return sessionToken
    }

    private func makeRequest(path: String) throws -> URLRequest {
        let url = endpointURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let bearerToken = Self.sessionBearerToken(userDefaults: userDefaults) {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }

        return request
    }

    private func endpointURL(path: String) -> URL {
        baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    private func makePromptText(transcript: String, screenImages: [LabeledImage]) -> String {
        let labels = screenImages.map(\.label).joined(separator: "\n")
        guard !labels.isEmpty else { return transcript }

        return """
        \(transcript)

        desktop screen context:
        \(labels)
        """
    }

    private func makeVoiceTurnMultipartBody(
        boundary: String,
        message: String,
        image: LabeledImage?
    ) -> Data {
        var body = Data()

        body.appendOrcaMultipartTextPart(
            name: "message",
            value: message,
            boundary: boundary
        )
        body.appendOrcaMultipartTextPart(
            name: "response_mode",
            value: "desktop_fast_text",
            boundary: boundary
        )

        if let image {
            body.appendOrcaUTF8("--\(boundary)\r\n")
            body.appendOrcaUTF8("Content-Disposition: form-data; name=\"media\"; filename=\"desktop-screen.jpg\"\r\n")
            body.appendOrcaUTF8("Content-Type: image/jpeg\r\n\r\n")
            body.append(image.data)
            body.appendOrcaUTF8("\r\n")
        }

        body.appendOrcaUTF8("--\(boundary)--\r\n")
        return body
    }

    private func playAudioPayload(_ audioPayload: VoiceTurnResponse.AudioPayload) throws {
        guard let audioData = Data(base64Encoded: audioPayload.base64) else {
            throw NSError(
                domain: "OrcaDesktopClient",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Orca returned invalid audio data."]
            )
        }

        audioPlayer = try AVAudioPlayer(data: audioData)
        audioPlayer?.prepareToPlay()
        audioPlayer?.play()
        print("🔊 Orca audio: playing \(audioData.count / 1024)KB")
    }

    private static func httpResponse(from response: URLResponse) throws -> HTTPURLResponse {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(
                domain: "OrcaDesktopClient",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: "Orca returned a non-HTTP response."]
            )
        }

        return httpResponse
    }

    private static func sessionBearerToken(userDefaults: UserDefaults) -> String? {
        if let token = userDefaults.string(forKey: "OrcaSessionBearerToken")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty {
            return token
        }

        return AppBundleConfiguration.stringValue(forKey: "OrcaSessionBearerToken")
    }

    private static func sharedPIN(userDefaults: UserDefaults) -> String? {
        if let sharedPIN = userDefaults.string(forKey: "OrcaSharedPIN")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !sharedPIN.isEmpty {
            return sharedPIN
        }

        if let sharedPIN = userDefaults.string(forKey: "OrcaSessionPIN")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !sharedPIN.isEmpty {
            return sharedPIN
        }

        return AppBundleConfiguration.stringValue(forKey: "OrcaSharedPIN")
            ?? AppBundleConfiguration.stringValue(forKey: "OrcaSessionPIN")
    }
}

private extension Data {
    mutating func appendOrcaUTF8(_ string: String) {
        append(Data(string.utf8))
    }

    mutating func appendOrcaMultipartTextPart(name: String, value: String, boundary: String) {
        appendOrcaUTF8("--\(boundary)\r\n")
        appendOrcaUTF8("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        appendOrcaUTF8(value)
        appendOrcaUTF8("\r\n")
    }
}
