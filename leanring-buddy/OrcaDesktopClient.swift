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
    private var audioPlayer: AVAudioPlayer?

    var isPlaying: Bool {
        audioPlayer?.isPlaying == true
    }

    init(
        baseURLString: String = AppBundleConfiguration.stringValue(forKey: "OrcaBaseURL")
            ?? "https://orca.revopsglobal.com"
    ) {
        self.baseURL = URL(string: baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))!

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 90
        configuration.waitsForConnectivity = true
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        self.session = URLSession(configuration: configuration)
    }

    func sendVoiceTurn(
        transcript: String,
        screenImages: [LabeledImage],
        playAudio: Bool = true
    ) async throws -> String {
        let selectedImage = screenImages.first
        let promptText = makePromptText(transcript: transcript, screenImages: screenImages)
        var request = try makeRequest(path: "/api/voice-turn")
        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Orca-Desktop-Fast-Path")
        request.httpBody = makeVoiceTurnMultipartBody(
            boundary: boundary,
            message: promptText,
            image: selectedImage
        )

        let requestStartedAt = Date()
        let (data, response) = try await session.data(for: request)
        let requestDurationMs = Int(Date().timeIntervalSince(requestStartedAt) * 1000)
        let httpStatusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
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
        var request = try makeRequest(path: "/api/realtime-session")
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await session.data(for: request)
        let httpStatusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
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

    private func makeRequest(path: String) throws -> URLRequest {
        let url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let bearerToken = Self.sessionBearerToken() {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }

        return request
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

    private static func sessionBearerToken() -> String? {
        if let token = UserDefaults.standard.string(forKey: "OrcaSessionBearerToken")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty {
            return token
        }

        return AppBundleConfiguration.stringValue(forKey: "OrcaSessionBearerToken")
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
