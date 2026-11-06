// PromptEnhancer.swift
// Prompt enhancement service using LLM APIs

import Foundation
import SwiftUI
import GenStationCore

// MARK: - Enhancement Models

// Model choices verified against the providers' documentation on 2026-11-05
// (docs/maintenance/2026-11-05-prompt-enhancer-models.md). Every model is a fast/cheap tier with
// reasoning switched off or kept minimal: rewriting one prompt does not need deep reasoning, and
// reasoning tokens add latency and cost.
//
// Replaced: gemini-2.0-flash (shut down 2026-06-01), gemini-2.5-flash (deprecated; redirected from
// 2026-12-01), gpt-4o-mini (superseded), claude-3-5-haiku-20241022 and grok-3-mini (no longer served).
enum EnhancementModel: String, CaseIterable, Identifiable {
    case geminiFlashLite = "gemini-3.5-flash-lite"
    case geminiFlash = "gemini-3.8-flash"
    case gptMini = "gpt-5.4-mini"
    case claudeHaiku = "claude-haiku-5-5"
    case grokFast = "grok-4.3"

    var id: String { rawValue }

    /// Resolves a persisted selection, including the model ids stored before the 2026-11 update,
    /// so a saved choice moves to its successor instead of silently resetting.
    init?(storedValue: String) {
        switch storedValue {
        case "gemini-2.0-flash": self = .geminiFlashLite
        case "gemini-2.5-flash": self = .geminiFlash
        case "gpt-4o-mini": self = .gptMini
        case "claude-3-5-haiku-20241022": self = .claudeHaiku
        case "grok-3-mini": self = .grokFast
        default: self.init(rawValue: storedValue)
        }
    }

    var displayName: String {
        switch self {
        case .geminiFlashLite: return "Gemini 3.5 Flash-Lite"
        case .geminiFlash: return "Gemini 3.8 Flash"
        case .gptMini: return "GPT-5.4 Mini"
        case .claudeHaiku: return "Claude Haiku 5.5"
        case .grokFast: return "Grok 4.3"
        }
    }

    /// Model ID for xAI direct API (OpenAI-compatible)
    var xaiModelId: String { rawValue }

    /// Model ID for AIML API (its canonical ids; the bare ids above are also accepted as aliases,
    /// except Grok, whose AI/ML spelling is different).
    var aimlModelId: String {
        switch self {
        case .geminiFlashLite: return "google/gemini-3.5-flash-lite"
        case .geminiFlash: return "google/gemini-3.8-flash"
        case .gptMini: return "openai/gpt-5.4-mini"
        case .claudeHaiku: return "anthropic/claude-haiku-5.5"
        case .grokFast: return "x-ai/grok-4-3"
        }
    }

    /// Providers that support this model (in preference order)
    var supportedProviders: [EnhancementProvider] {
        switch self {
        case .geminiFlashLite, .geminiFlash:
            return [.gemini, .aimlapi]  // Prefer native Gemini, fallback to AI/ML
        case .gptMini, .claudeHaiku:
            return [.aimlapi]
        case .grokFast:
            return [.xai, .aimlapi]  // Prefer native xAI, fallback to AI/ML
        }
    }

    /// Display string showing available API providers
    var providerLabel: String {
        switch self {
        case .geminiFlashLite, .geminiFlash:
            return "Gemini / AI·ML"
        case .gptMini, .claudeHaiku:
            return "AI·ML API"
        case .grokFast:
            return "xAI / AI·ML"
        }
    }

    var speedIndicator: String {
        switch self {
        case .geminiFlashLite, .gptMini, .claudeHaiku, .grokFast: return "Fast"
        case .geminiFlash: return "Balanced"
        }
    }

    // MARK: Request settings
    //
    // Output limits leave room for reasoning tokens, which count toward the limit on Gemini and on
    // the AI/ML-routed Grok (whose reasoning cannot be set to "none" there). Only tokens actually
    // generated are billed. No temperature is sent: Google recommends the default for all Gemini 3.x
    // models, Claude Haiku 5.5's schema has no temperature, and reasoning-capable GPT models only
    // guarantee the default.

    static let singlePromptMaxTokens = 2048
    static let batchMaxTokens = 8192

    /// `generationConfig` for Gemini's native `generateContent`. Gemini 3.x uses `thinkingLevel`
    /// (never together with the legacy `thinkingBudget`, which is a 400). 3.8 Flash does not support
    /// "minimal", so it uses "low".
    func geminiGenerationConfig(maxOutputTokens: Int) -> [String: Any] {
        var config: [String: Any] = ["maxOutputTokens": maxOutputTokens]
        switch self {
        case .geminiFlashLite: config["thinkingConfig"] = ["thinkingLevel": "minimal"]
        case .geminiFlash: config["thinkingConfig"] = ["thinkingLevel": "low"]
        default: break
        }
        return config
    }

    /// OpenAI-compatible chat body for the AI/ML API and xAI. Reasoning keys follow each model's
    /// published request schema (AI/ML API docs-json and docs.x.ai, checked 2026-11-05).
    func chatRequestBody(provider: EnhancementProvider, system: String, user: String, maxTokens: Int) -> [String: Any] {
        var body: [String: Any] = [
            "model": provider == .xai ? xaiModelId : aimlModelId,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ],
            "max_tokens": maxTokens
        ]
        switch (self, provider) {
        case (.geminiFlash, .aimlapi): body["reasoning_effort"] = "low"
        case (.gptMini, .aimlapi): body["reasoning_effort"] = "none"
        case (.grokFast, .xai): body["reasoning_effort"] = "none"
        default: break  // Flash-Lite thinks minimally by default; Claude only thinks when asked;
                        // the AI/ML Grok schema offers no "none" (its default is "low").
        }
        return body
    }

    /// Determine which provider to use based on available API keys
    func selectProvider(geminiKey: String, aimlKey: String, grokKey: String = "") -> EnhancementProvider? {
        for provider in supportedProviders {
            switch provider {
            case .gemini where !geminiKey.isEmpty:
                return .gemini
            case .aimlapi where !aimlKey.isEmpty:
                return .aimlapi
            case .xai where !grokKey.isEmpty:
                return .xai
            default:
                continue
            }
        }
        return nil
    }

    /// Human-readable description of which keys are needed
    var requiredKeysDescription: String {
        switch self {
        case .geminiFlashLite, .geminiFlash:
            return "Requires Gemini API key or AI/ML API key"
        case .gptMini, .claudeHaiku:
            return "Requires AI/ML API key"
        case .grokFast:
            return "Requires Grok API key or AI/ML API key"
        }
    }
}

enum EnhancementProvider {
    case gemini
    case aimlapi
    case xai

    var privacyService: PrivacyService {
        switch self {
        case .gemini: return .gemini
        case .aimlapi: return .aimlapi
        case .xai: return .grok
        }
    }
}

// MARK: - Response Structures

private struct GeminiTextResponse: Codable {
    let candidates: [GeminiTextCandidate]?
    let error: GeminiError?
    let promptFeedback: GeminiTextPromptFeedback?
}

private struct GeminiTextCandidate: Codable {
    let content: GeminiTextContent?
    let finishReason: String?
    let safetyRatings: [GeminiTextSafetyRating]?
}

private struct GeminiTextContent: Codable {
    let parts: [GeminiTextPart]?
}

private struct GeminiTextPart: Codable {
    let text: String?
    let thought: Bool?
}

private struct GeminiError: Codable {
    let message: String?
    let code: Int?
}

private struct GeminiTextPromptFeedback: Codable {
    let blockReason: String?
    let safetyRatings: [GeminiTextSafetyRating]?
}

private struct GeminiTextSafetyRating: Codable {
    let category: String
    let probability: String
}

private struct AIMLChatResponse: Codable {
    let choices: [AIMLChoice]?
    let error: AIMLError?
}

private struct AIMLChoice: Codable {
    let message: AIMLMessage
}

private struct AIMLMessage: Codable {
    let content: String
}

private struct AIMLError: Codable {
    let message: String?
}

// MARK: - PromptEnhancer

class PromptEnhancer: ObservableObject {
    static let shared = PromptEnhancer()

    @Published var isEnhancing: Bool = false
    @Published var lastError: String? = nil

    // Last used model (persisted)
    @AppStorage("lastEnhancementModel", store: AppStorageContext.defaults) private var lastModelRaw: String = EnhancementModel.geminiFlashLite.rawValue

    var lastModel: EnhancementModel {
        get { EnhancementModel(storedValue: lastModelRaw) ?? .geminiFlashLite }
        set { lastModelRaw = newValue.rawValue }
    }

    private let systemPrompt = """
You are PromptStation, an expert prompt enhancer for AI image generation.

INPUT: A user's base prompt and zero or more style descriptors.

TASK: Create a single, cohesive enhanced prompt that:
1. Preserves the user's core subject and intent as the primary focus
2. Naturally integrates style descriptors into flowing prose
3. Adds relevant technical terms (lighting, composition, camera, mood)
4. Removes redundancy if user's prompt already contains style elements
5. Aims for 40-120 words—descriptive but not bloated

RULES:
- Never change the fundamental subject or scene
- Never add NSFW, violent, or inappropriate content
- Never mention artist names or copyrighted properties
- Never use phrases like "I enhanced" or explain what you did
- Return ONLY the enhanced prompt text, nothing else
"""

    private init() {}

    // MARK: - Batch Generation System Prompt

    private let batchSystemPrompt = """
You are a creative prompt generator for AI image generation.

INPUT: A description of what to generate and a target count.

TASK: Generate exactly the requested number of unique, detailed image prompts based on the description.

RULES:
- Each prompt should be self-contained and detailed (30-80 words)
- Vary perspectives, compositions, lighting, and moods across prompts
- Never include NSFW, violent, or inappropriate content
- Never mention artist names or copyrighted properties
- Return ONLY the prompts, one per line, numbered 1. 2. 3. etc.
- No explanations, headers, or other text
"""

    // MARK: - Public API

    /// Generate multiple batch prompts from a description
    /// - Parameters:
    ///   - description: Natural language description of what to generate
    ///   - count: Number of prompts to generate (1-50)
    ///   - model: The LLM model to use
    ///   - geminiKey: Gemini API key
    ///   - aimlKey: AI/ML API key
    ///   - grokKey: Grok/xAI API key
    /// - Returns: Array of generated prompt strings
    func generateBatch(
        description: String,
        count: Int,
        model: EnhancementModel,
        geminiKey: String,
        aimlKey: String,
        grokKey: String = ""
    ) async throws -> [String] {
        await MainActor.run {
            isEnhancing = true
            lastError = nil
        }

        defer {
            Task { @MainActor in
                isEnhancing = false
            }
        }

        // Build the user message for batch generation
        let userMessage = buildBatchUserMessage(description: description, count: count)

        // Select provider based on available API keys
        guard let provider = model.selectProvider(geminiKey: geminiKey, aimlKey: aimlKey, grokKey: grokKey) else {
            throw EnhancementError.missingAPIKey(model.requiredKeysDescription)
        }

        // Call selected API with batch system prompt
        let result: String
        switch provider {
        case .gemini:
            result = try await callGeminiForBatch(userMessage: userMessage, model: model, apiKey: geminiKey)
        case .aimlapi:
            result = try await callAIMLAPIForBatch(userMessage: userMessage, model: model, apiKey: aimlKey)
        case .xai:
            result = try await callXAIForBatch(userMessage: userMessage, model: model, apiKey: grokKey)
        }

        // Remember last used model
        lastModel = model

        // Parse the response into individual prompts
        return parseBatchResponse(result)
    }

    private func buildBatchUserMessage(description: String, count: Int) -> String {
        return "Generate \(count) unique image prompts for: \(description)"
    }

    private func parseBatchResponse(_ response: String) -> [String] {
        let lines = response.components(separatedBy: .newlines)
        return lines.compactMap { line -> String? in
            var cleaned = line.trimmingCharacters(in: .whitespaces)
            guard !cleaned.isEmpty else { return nil }

            // Remove numbering prefixes like "1.", "1)", "1:", etc.
            let numberPattern = #"^\d+[\.\)\:\-]\s*"#
            if let regex = try? NSRegularExpression(pattern: numberPattern, options: []) {
                let range = NSRange(location: 0, length: cleaned.utf16.count)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
            }

            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    private func callGeminiForBatch(userMessage: String, model: EnhancementModel, apiKey: String) async throws -> String {
        let url = GeminiClient.generateContentURL(model: model.rawValue, apiKey: apiKey)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        let generationConfig = model.geminiGenerationConfig(maxOutputTokens: EnhancementModel.batchMaxTokens)

        let requestBody: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": batchSystemPrompt + "\n\n" + userMessage]
                    ]
                ]
            ],
            "generationConfig": generationConfig
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EnhancementError.networkError("Invalid response")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            let bodyString = String(data: data, encoding: .utf8) ?? "No body"
            Log.debug("Gemini batch generation error: \(httpResponse.statusCode) - \(bodyString)")
            throw EnhancementError.apiError("API error: \(httpResponse.statusCode)")
        }

        let decoded = try JSONDecoder().decode(GeminiTextResponse.self, from: data)

        if let error = decoded.error {
            throw EnhancementError.apiError(error.message ?? "Unknown Gemini error")
        }

        if let feedback = decoded.promptFeedback, let blockReason = feedback.blockReason {
            throw EnhancementError.apiError(formatEnhancementBlockReason(blockReason, safetyRatings: feedback.safetyRatings))
        }

        if let candidate = decoded.candidates?.first, let finishReason = candidate.finishReason,
           ["SAFETY", "RECITATION", "OTHER", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].contains(finishReason) {
            throw EnhancementError.apiError(formatEnhancementBlockReason(finishReason, safetyRatings: candidate.safetyRatings))
        }

        // Extract the non-thought text part
        guard let parts = decoded.candidates?.first?.content?.parts else {
            throw EnhancementError.emptyResponse
        }
        let textPart = parts.first(where: { $0.thought != true && $0.text != nil })
            ?? parts.first(where: { $0.text != nil })
        guard let text = textPart?.text else {
            throw EnhancementError.emptyResponse
        }

        return text
    }

    private func callAIMLAPIForBatch(userMessage: String, model: EnhancementModel, apiKey: String) async throws -> String {
        let url = AIMLEndpoints.chatCompletionsURL

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let requestBody = model.chatRequestBody(provider: .aimlapi, system: batchSystemPrompt, user: userMessage,
                                                maxTokens: EnhancementModel.batchMaxTokens)

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EnhancementError.networkError("Invalid response")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            let bodyString = String(data: data, encoding: .utf8) ?? "No body"
            Log.debug("AIML batch generation error: \(httpResponse.statusCode) - \(bodyString)")
            throw EnhancementError.apiError("API error: \(httpResponse.statusCode)")
        }

        let decoded = try JSONDecoder().decode(AIMLChatResponse.self, from: data)

        if let error = decoded.error {
            throw EnhancementError.apiError(error.message ?? "Unknown API error")
        }

        guard let text = decoded.choices?.first?.message.content else {
            throw EnhancementError.emptyResponse
        }

        return text
    }

    private func callXAIForBatch(userMessage: String, model: EnhancementModel, apiKey: String) async throws -> String {
        var request = URLRequest(url: GrokClient.chatCompletionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        let auth = GrokClient.authorizationHeader(apiKey: apiKey)
        request.addValue(auth.value, forHTTPHeaderField: auth.name)

        let requestBody = model.chatRequestBody(provider: .xai, system: batchSystemPrompt, user: userMessage,
                                                maxTokens: EnhancementModel.batchMaxTokens)

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EnhancementError.networkError("Invalid response")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            let bodyString = String(data: data, encoding: .utf8) ?? "No body"
            Log.debug("xAI batch generation error: \(httpResponse.statusCode) - \(bodyString)")
            throw EnhancementError.apiError("API error: \(httpResponse.statusCode)")
        }

        let decoded = try JSONDecoder().decode(AIMLChatResponse.self, from: data)

        if let error = decoded.error {
            throw EnhancementError.apiError(error.message ?? "Unknown xAI error")
        }

        guard let text = decoded.choices?.first?.message.content else {
            throw EnhancementError.emptyResponse
        }

        return text
    }

    /// Enhance a prompt with optional styles
    /// - Parameters:
    ///   - prompt: The user's base prompt
    ///   - styles: Selected styles to integrate
    ///   - model: The LLM model to use
    ///   - geminiKey: Gemini API key (required for Gemini models)
    ///   - aimlKey: AI/ML API key (required for AIML models)
    ///   - grokKey: Grok/xAI API key (required for Grok models via xAI)
    /// - Returns: Enhanced prompt string
    func enhance(
        prompt: String,
        styles: [PromptStyle],
        model: EnhancementModel,
        geminiKey: String,
        aimlKey: String,
        grokKey: String = ""
    ) async throws -> String {
        await MainActor.run {
            isEnhancing = true
            lastError = nil
        }

        defer {
            Task { @MainActor in
                isEnhancing = false
            }
        }

        // Build the user message
        let userMessage = buildUserMessage(prompt: prompt, styles: styles)

        // Select provider based on available API keys
        guard let provider = model.selectProvider(geminiKey: geminiKey, aimlKey: aimlKey, grokKey: grokKey) else {
            throw EnhancementError.missingAPIKey(model.requiredKeysDescription)
        }

        // Call selected API
        let result: String
        switch provider {
        case .gemini:
            result = try await callGemini(userMessage: userMessage, model: model, apiKey: geminiKey)
        case .aimlapi:
            result = try await callAIMLAPI(userMessage: userMessage, model: model, apiKey: aimlKey)
        case .xai:
            result = try await callXAI(userMessage: userMessage, model: model, apiKey: grokKey)
        }

        // Remember last used model
        lastModel = model

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Methods

    private func buildUserMessage(prompt: String, styles: [PromptStyle]) -> String {
        var message = "Base prompt: \(prompt)"

        if !styles.isEmpty {
            let styleDescriptions = styles.map { style -> String in
                // Extract just the style keywords (remove {prompt} placeholder)
                var description = style.prompt
                    .replacingOccurrences(of: "{prompt}", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if description.hasPrefix(". ") {
                    description = String(description.dropFirst(2))
                }
                return "\(style.name): \(description)"
            }
            message += "\n\nStyles to integrate:\n" + styleDescriptions.joined(separator: "\n")
        }

        return message
    }

    private func callGemini(userMessage: String, model: EnhancementModel, apiKey: String) async throws -> String {
        let url = GeminiClient.generateContentURL(model: model.rawValue, apiKey: apiKey)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        let generationConfig = model.geminiGenerationConfig(maxOutputTokens: EnhancementModel.singlePromptMaxTokens)

        let requestBody: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": systemPrompt + "\n\n" + userMessage]
                    ]
                ]
            ],
            "generationConfig": generationConfig
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EnhancementError.networkError("Invalid response")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            let bodyString = String(data: data, encoding: .utf8) ?? "No body"
            Log.debug("Gemini enhancement error: \(httpResponse.statusCode) - \(bodyString)")
            throw EnhancementError.apiError("API error: \(httpResponse.statusCode)")
        }

        let decoded = try JSONDecoder().decode(GeminiTextResponse.self, from: data)

        if let error = decoded.error {
            throw EnhancementError.apiError(error.message ?? "Unknown Gemini error")
        }

        // Check for prompt-level blocking
        if let feedback = decoded.promptFeedback, let blockReason = feedback.blockReason {
            throw EnhancementError.apiError(formatEnhancementBlockReason(blockReason, safetyRatings: feedback.safetyRatings))
        }

        // Check for candidate-level blocking
        if let candidate = decoded.candidates?.first, let finishReason = candidate.finishReason,
           ["SAFETY", "RECITATION", "OTHER", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].contains(finishReason) {
            throw EnhancementError.apiError(formatEnhancementBlockReason(finishReason, safetyRatings: candidate.safetyRatings))
        }

        // Extract the non-thought text part (2.5 models may return thought parts)
        guard let parts = decoded.candidates?.first?.content?.parts else {
            throw EnhancementError.emptyResponse
        }
        let textPart = parts.first(where: { $0.thought != true && $0.text != nil })
            ?? parts.first(where: { $0.text != nil })
        guard let text = textPart?.text else {
            throw EnhancementError.emptyResponse
        }

        return text
    }

    private func formatEnhancementBlockReason(_ reason: String, safetyRatings: [GeminiTextSafetyRating]?) -> String {
        var message: String

        switch reason {
        case "SAFETY":
            message = "Blocked for safety reasons"
        case "BLOCKLIST":
            message = "Blocked due to blocklist match"
        case "PROHIBITED_CONTENT":
            message = "Blocked: prohibited content"
        case "SPII":
            message = "Blocked: sensitive personal info"
        case "RECITATION":
            message = "Blocked: copyright concern"
        default:
            message = "Blocked: \(reason)"
        }

        if let ratings = safetyRatings {
            let high = ratings.filter { ["HIGH", "MEDIUM"].contains($0.probability) }
            if !high.isEmpty {
                let cats = high.map { $0.category.replacingOccurrences(of: "HARM_CATEGORY_", with: "").lowercased() }
                message += " (\(cats.joined(separator: ", ")))"
            }
        }

        return message
    }

    private func callAIMLAPI(userMessage: String, model: EnhancementModel, apiKey: String) async throws -> String {
        let url = AIMLEndpoints.chatCompletionsURL

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let requestBody = model.chatRequestBody(provider: .aimlapi, system: systemPrompt, user: userMessage,
                                                maxTokens: EnhancementModel.singlePromptMaxTokens)

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EnhancementError.networkError("Invalid response")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            let bodyString = String(data: data, encoding: .utf8) ?? "No body"
            Log.debug("AIML enhancement error: \(httpResponse.statusCode) - \(bodyString)")
            throw EnhancementError.apiError("API error: \(httpResponse.statusCode)")
        }

        let decoded = try JSONDecoder().decode(AIMLChatResponse.self, from: data)

        if let error = decoded.error {
            throw EnhancementError.apiError(error.message ?? "Unknown API error")
        }

        guard let text = decoded.choices?.first?.message.content else {
            throw EnhancementError.emptyResponse
        }

        return text
    }

    private func callXAI(userMessage: String, model: EnhancementModel, apiKey: String) async throws -> String {
        var request = URLRequest(url: GrokClient.chatCompletionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        let auth = GrokClient.authorizationHeader(apiKey: apiKey)
        request.addValue(auth.value, forHTTPHeaderField: auth.name)

        let requestBody = model.chatRequestBody(provider: .xai, system: systemPrompt, user: userMessage,
                                                maxTokens: EnhancementModel.singlePromptMaxTokens)

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EnhancementError.networkError("Invalid response")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            let bodyString = String(data: data, encoding: .utf8) ?? "No body"
            Log.debug("xAI enhancement error: \(httpResponse.statusCode) - \(bodyString)")
            throw EnhancementError.apiError("API error: \(httpResponse.statusCode)")
        }

        // xAI uses OpenAI-compatible response format
        let decoded = try JSONDecoder().decode(AIMLChatResponse.self, from: data)

        if let error = decoded.error {
            throw EnhancementError.apiError(error.message ?? "Unknown xAI error")
        }

        guard let text = decoded.choices?.first?.message.content else {
            throw EnhancementError.emptyResponse
        }

        return text
    }
}

// MARK: - Errors

enum EnhancementError: LocalizedError {
    case missingAPIKey(String)
    case invalidURL
    case networkError(String)
    case apiError(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let msg): return msg
        case .invalidURL: return "Invalid API URL"
        case .networkError(let msg): return "Network error: \(msg)"
        case .apiError(let msg): return msg
        case .emptyResponse: return "Empty response from API"
        }
    }
}
