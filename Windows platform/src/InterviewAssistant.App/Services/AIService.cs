using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using InterviewAssistant.Models;

namespace InterviewAssistant.Services;

public sealed class AIService
{
    private readonly HttpClient _httpClient;

    public AIService() : this(null)
    {
    }

    /// <summary>Tests pass a handler that records the outgoing request instead of calling a provider.</summary>
    internal AIService(HttpMessageHandler? handler)
    {
        _httpClient = handler is null ? new HttpClient() : new HttpClient(handler);
        _httpClient.Timeout = TimeSpan.FromSeconds(120);
    }

    /// <summary>
    /// Raised when a model request made for the user fails (not cancellations, not connection tests).
    /// Jomi turns it into an error explanation; the exception is still thrown to the caller.
    /// </summary>
    public static event Action<Exception, bool>? RequestFailed;

    private static async Task<T> Observed<T>(Func<Task<T>> request, CancellationToken cancellationToken)
    {
        try
        {
            return await request();
        }
        catch (Exception error) when (Notify(error, cancellationToken.IsCancellationRequested))
        {
            throw;   // unreachable: Notify returns false so the original exception propagates untouched
        }
    }

    private static bool Notify(Exception error, bool cancelledByCaller)
    {
        try { RequestFailed?.Invoke(error, cancelledByCaller); } catch { /* observers must never change the request outcome */ }
        return false;
    }

    public Task<string> CompleteAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        int maxTokens = 900,
        CancellationToken cancellationToken = default,
        bool reportsFailure = true) =>
        reportsFailure
            ? Observed(() => CompleteCoreAsync(config, systemPrompt, question, maxTokens, cancellationToken), cancellationToken)
            : CompleteCoreAsync(config, systemPrompt, question, maxTokens, cancellationToken);

    private async Task<string> CompleteCoreAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        Validate(config);
        return config.Provider switch
        {
            AIProvider.Claude => await CompleteClaudeAsync(config, systemPrompt, question, maxTokens, cancellationToken),
            AIProvider.Gemini => await CompleteGeminiAsync(config, systemPrompt, question, maxTokens, cancellationToken),
            _ => await CompleteOpenAICompatibleAsync(config, systemPrompt, question, maxTokens, cancellationToken)
        };
    }

    /// <summary>
    /// Streams the accumulated answer to <paramref name="onUpdate"/>. Providers without a
    /// compatible SSE endpoint still complete normally and publish once, so callers can use one
    /// code path for every provider.
    /// </summary>
    public Task<string> StreamAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        Action<string> onUpdate,
        int maxTokens = 900,
        CancellationToken cancellationToken = default) =>
        Observed(() => StreamCoreAsync(config, systemPrompt, question, onUpdate, maxTokens, cancellationToken), cancellationToken);

    private async Task<string> StreamCoreAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        Action<string> onUpdate,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        Validate(config);
        if (config.Provider == AIProvider.Gemini)
        {
            var completed = await CompleteGeminiAsync(config, systemPrompt, question, maxTokens, cancellationToken);
            onUpdate(completed);
            return completed;
        }

        return config.Provider == AIProvider.Claude
            ? await StreamClaudeAsync(config, systemPrompt, question, onUpdate, maxTokens, cancellationToken)
            : await StreamOpenAICompatibleAsync(config, systemPrompt, question, onUpdate, maxTokens, cancellationToken);
    }

    public Task<string> TestConnectionAsync(AIConfig config, CancellationToken cancellationToken = default) =>
        CompleteCoreAsync(config, "Reply briefly and clearly.", "Reply with OK.", 32, cancellationToken);

    public Task<string> AnalyzeImageAsync(
        AIConfig config,
        string imagePath,
        string instruction,
        CancellationToken cancellationToken = default) =>
        Observed(async () =>
        {
            var bytes = await File.ReadAllBytesAsync(imagePath, cancellationToken);
            return await AnalyzeImageBytesAsync(config, bytes, instruction, cancellationToken);
        }, cancellationToken);

    /// <summary>
    /// Image-understanding test from Settings. Like <see cref="AnalyzeImageAsync(string, string, string, CancellationToken)"/>
    /// but failures are not reported through <see cref="RequestFailed"/>: connection tests are user-initiated and
    /// must not raise Jomi's error badge (matches <see cref="TestConnectionAsync"/>).
    /// </summary>
    public Task<string> TestImageAsync(
        AIConfig config,
        byte[] imageBytes,
        string instruction,
        CancellationToken cancellationToken = default) =>
        AnalyzeImageBytesAsync(config, imageBytes, instruction, cancellationToken);

    private async Task<string> AnalyzeImageBytesAsync(
        AIConfig config,
        byte[] imageBytes,
        string instruction,
        CancellationToken cancellationToken)
    {
        Validate(config);
        var base64 = Convert.ToBase64String(imageBytes);
        return config.Provider switch
        {
            AIProvider.Claude => await AnalyzeClaudeImageAsync(config, base64, instruction, cancellationToken),
            AIProvider.Gemini => await AnalyzeGeminiImageAsync(config, base64, instruction, cancellationToken),
            _ => await AnalyzeOpenAIImageAsync(config, base64, instruction, cancellationToken)
        };
    }

    private async Task<string> AnalyzeOpenAIImageAsync(AIConfig config, string base64, string instruction, CancellationToken cancellationToken)
    {
        var baseUrl = NormalizeBaseUrl(config.ApiUrl);
        using var request = new HttpRequestMessage(HttpMethod.Post, $"{baseUrl}/chat/completions");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(config.ApiKey) ? "ollama" : config.ApiKey);
        var body = new JsonObject
        {
            ["model"] = config.Model,
            ["stream"] = false,
            ["max_tokens"] = 1200,
            ["messages"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = new JsonArray
                    {
                        new JsonObject { ["type"] = "text", ["text"] = instruction },
                        new JsonObject { ["type"] = "image_url", ["image_url"] = new JsonObject { ["url"] = $"data:image/png;base64,{base64}" } }
                    }
                }
            }
        };
        // DeepSeek is a reasoning model: without this the transcription ends up in reasoning_content
        // and content comes back empty (see CompleteOpenAICompatibleAsync / StreamOpenAICompatibleAsync).
        if (config.Provider == AIProvider.DeepSeek)
            body["thinking"] = new JsonObject { ["type"] = "disabled" };
        request.Content = JsonContent.Create(body);
        using var response = await _httpClient.SendAsync(request, cancellationToken);
        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        EnsureSuccess(response, responseBody);
        using var document = JsonDocument.Parse(responseBody);
        return RequireText(document.RootElement.GetProperty("choices")[0].GetProperty("message").GetProperty("content").GetString());
    }

    private async Task<string> AnalyzeClaudeImageAsync(AIConfig config, string base64, string instruction, CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, config.ApiUrl);
        request.Headers.Add("x-api-key", config.ApiKey);
        request.Headers.Add("anthropic-version", "2023-06-01");
        request.Content = JsonContent.Create(new
        {
            model = config.Model,
            max_tokens = 1200,
            messages = new[] { new { role = "user", content = new object[] { new { type = "text", text = instruction }, new { type = "image", source = new { type = "base64", media_type = "image/png", data = base64 } } } } }
        });
        using var response = await _httpClient.SendAsync(request, cancellationToken);
        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        EnsureSuccess(response, responseBody);
        using var document = JsonDocument.Parse(responseBody);
        return RequireText(document.RootElement.GetProperty("content")[0].GetProperty("text").GetString());
    }

    private async Task<string> AnalyzeGeminiImageAsync(AIConfig config, string base64, string instruction, CancellationToken cancellationToken)
    {
        var baseUrl = config.ApiUrl.Trim().TrimEnd('/');
        var url = $"{baseUrl}/models/{Uri.EscapeDataString(config.Model)}:generateContent?key={Uri.EscapeDataString(config.ApiKey)}";
        var body = new { contents = new[] { new { parts = new object[] { new { text = instruction }, new { inlineData = new { mimeType = "image/png", data = base64 } } } } } };
        using var response = await _httpClient.PostAsJsonAsync(url, body, cancellationToken);
        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        EnsureSuccess(response, responseBody);
        using var document = JsonDocument.Parse(responseBody);
        return RequireText(document.RootElement.GetProperty("candidates")[0].GetProperty("content").GetProperty("parts")[0].GetProperty("text").GetString());
    }

    private async Task<string> CompleteOpenAICompatibleAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        var baseUrl = NormalizeBaseUrl(config.ApiUrl);
        using var request = new HttpRequestMessage(HttpMethod.Post, $"{baseUrl}/chat/completions");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(config.ApiKey) ? "ollama" : config.ApiKey);

        var body = new JsonObject
        {
            ["model"] = config.Model,
            ["stream"] = false,
            ["max_tokens"] = maxTokens,
            ["messages"] = new JsonArray
            {
                new JsonObject { ["role"] = "system", ["content"] = systemPrompt },
                new JsonObject { ["role"] = "user", ["content"] = question }
            }
        };
        if (config.Provider == AIProvider.DeepSeek)
        {
            body["thinking"] = new JsonObject { ["type"] = "disabled" };
        }

        request.Content = JsonContent.Create(body);
        using var response = await _httpClient.SendAsync(request, cancellationToken);
        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        EnsureSuccess(response, responseBody);

        using var document = JsonDocument.Parse(responseBody);
        var text = document.RootElement
            .GetProperty("choices")[0]
            .GetProperty("message")
            .GetProperty("content")
            .GetString();
        return RequireText(text);
    }

    private async Task<string> StreamOpenAICompatibleAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        Action<string> onUpdate,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        var baseUrl = NormalizeBaseUrl(config.ApiUrl);
        using var request = new HttpRequestMessage(HttpMethod.Post, $"{baseUrl}/chat/completions");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(config.ApiKey) ? "ollama" : config.ApiKey);
        var body = new JsonObject
        {
            ["model"] = config.Model,
            ["stream"] = true,
            ["max_tokens"] = maxTokens,
            ["messages"] = new JsonArray
            {
                new JsonObject { ["role"] = "system", ["content"] = systemPrompt },
                new JsonObject { ["role"] = "user", ["content"] = question }
            }
        };
        if (config.Provider == AIProvider.DeepSeek) body["thinking"] = new JsonObject { ["type"] = "disabled" };
        request.Content = JsonContent.Create(body);

        using var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        if (!response.IsSuccessStatusCode)
        {
            var error = await response.Content.ReadAsStringAsync(cancellationToken);
            EnsureSuccess(response, error);
        }
        await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
        using var reader = new StreamReader(stream);
        var result = new StringBuilder();
        while (true)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var line = await reader.ReadLineAsync(cancellationToken);
            if (line is null) break;
            if (string.IsNullOrWhiteSpace(line) || !line.StartsWith("data:", StringComparison.OrdinalIgnoreCase)) continue;
            var data = line[5..].Trim();
            if (data == "[DONE]") break;
            try
            {
                using var json = JsonDocument.Parse(data);
                // Some OpenAI-compatible providers emit a final usage/metadata event with an
                // empty choices array after all answer tokens. It is a valid trailing event,
                // not a failed answer, so ignore it instead of indexing choices[0].
                if (json.RootElement.ValueKind != JsonValueKind.Object ||
                    !json.RootElement.TryGetProperty("choices", out var choices) ||
                    choices.ValueKind != JsonValueKind.Array ||
                    choices.GetArrayLength() == 0)
                {
                    continue;
                }
                var choice = choices[0];
                if (choice.ValueKind != JsonValueKind.Object ||
                    !choice.TryGetProperty("delta", out var delta) ||
                    !delta.TryGetProperty("content", out var content) ||
                    content.ValueKind != JsonValueKind.String) continue;
                var token = content.GetString();
                if (string.IsNullOrEmpty(token)) continue;
                result.Append(token);
                onUpdate(result.ToString());
            }
            catch (JsonException) { }
        }
        return RequireText(result.ToString());
    }

    private async Task<string> CompleteClaudeAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, config.ApiUrl);
        request.Headers.Add("x-api-key", config.ApiKey);
        request.Headers.Add("anthropic-version", "2023-06-01");
        request.Content = JsonContent.Create(new
        {
            model = config.Model,
            max_tokens = maxTokens,
            system = systemPrompt,
            messages = new[] { new { role = "user", content = question } }
        });

        using var response = await _httpClient.SendAsync(request, cancellationToken);
        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        EnsureSuccess(response, responseBody);

        using var document = JsonDocument.Parse(responseBody);
        var text = document.RootElement.GetProperty("content")[0].GetProperty("text").GetString();
        return RequireText(text);
    }

    private async Task<string> StreamClaudeAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        Action<string> onUpdate,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, config.ApiUrl);
        request.Headers.Add("x-api-key", config.ApiKey);
        request.Headers.Add("anthropic-version", "2023-06-01");
        request.Content = JsonContent.Create(new
        {
            model = config.Model,
            max_tokens = maxTokens,
            stream = true,
            system = systemPrompt,
            messages = new[] { new { role = "user", content = question } }
        });
        using var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        if (!response.IsSuccessStatusCode)
        {
            var error = await response.Content.ReadAsStringAsync(cancellationToken);
            EnsureSuccess(response, error);
        }
        await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
        using var reader = new StreamReader(stream);
        var result = new StringBuilder();
        while (true)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var line = await reader.ReadLineAsync(cancellationToken);
            if (line is null) break;
            if (string.IsNullOrWhiteSpace(line) || !line.StartsWith("data:", StringComparison.OrdinalIgnoreCase)) continue;
            try
            {
                using var json = JsonDocument.Parse(line[5..].Trim());
                var root = json.RootElement;
                if (!root.TryGetProperty("type", out var type) || type.GetString() != "content_block_delta" ||
                    !root.TryGetProperty("delta", out var delta) || !delta.TryGetProperty("text", out var text) ||
                    text.ValueKind != JsonValueKind.String) continue;
                var token = text.GetString();
                if (string.IsNullOrEmpty(token)) continue;
                result.Append(token);
                onUpdate(result.ToString());
            }
            catch (JsonException) { }
        }
        return RequireText(result.ToString());
    }

    private async Task<string> CompleteGeminiAsync(
        AIConfig config,
        string systemPrompt,
        string question,
        int maxTokens,
        CancellationToken cancellationToken)
    {
        var baseUrl = config.ApiUrl.Trim().TrimEnd('/');
        var url = $"{baseUrl}/models/{Uri.EscapeDataString(config.Model)}:generateContent?key={Uri.EscapeDataString(config.ApiKey)}";
        var body = new
        {
            systemInstruction = new { parts = new[] { new { text = systemPrompt } } },
            contents = new[] { new { role = "user", parts = new[] { new { text = question } } } },
            generationConfig = new { maxOutputTokens = maxTokens }
        };

        using var response = await _httpClient.PostAsJsonAsync(url, body, cancellationToken);
        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        EnsureSuccess(response, responseBody);

        using var document = JsonDocument.Parse(responseBody);
        var text = document.RootElement
            .GetProperty("candidates")[0]
            .GetProperty("content")
            .GetProperty("parts")[0]
            .GetProperty("text")
            .GetString();
        return RequireText(text);
    }

    // ───────────────────────── Model catalog & balance ─────────────────────────

    /// <summary>
    /// Fetches the provider's current model list (its /models endpoint), so new models appear without an app
    /// update. Non-chat models are filtered out; newest names first. Port of macOS AIService.refreshModels.
    /// </summary>
    public async Task<IReadOnlyList<string>> FetchModelsAsync(AIConfig config, CancellationToken cancellationToken = default)
    {
        HttpRequestMessage request;
        switch (config.Provider)
        {
            case AIProvider.Claude:
            {
                var baseUrl = config.ApiUrl.Trim().TrimEnd('/');
                if (baseUrl.EndsWith("/messages", StringComparison.OrdinalIgnoreCase)) baseUrl = baseUrl[..^"/messages".Length];
                request = new HttpRequestMessage(HttpMethod.Get, $"{baseUrl}/models?limit=100");
                request.Headers.Add("x-api-key", config.ApiKey);
                request.Headers.Add("anthropic-version", "2023-06-01");
                break;
            }
            case AIProvider.Gemini:
                request = new HttpRequestMessage(HttpMethod.Get, $"{config.ApiUrl.Trim().TrimEnd('/')}/models?pageSize=200&key={Uri.EscapeDataString(config.ApiKey)}");
                break;
            default:
                request = new HttpRequestMessage(HttpMethod.Get, $"{NormalizeBaseUrl(config.ApiUrl)}/models");
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(config.ApiKey) ? "ollama" : config.ApiKey);
                break;
        }
        using (request)
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(TimeSpan.FromSeconds(20));
            using var response = await _httpClient.SendAsync(request, timeout.Token);
            var body = await response.Content.ReadAsStringAsync(timeout.Token);
            if (!response.IsSuccessStatusCode) throw new HttpRequestException($"HTTP {(int)response.StatusCode}", null, response.StatusCode);
            using var document = JsonDocument.Parse(body);
            var names = new List<string>();
            if (config.Provider == AIProvider.Gemini)
            {
                if (document.RootElement.TryGetProperty("models", out var models))
                {
                    foreach (var model in models.EnumerateArray())
                    {
                        var methods = model.TryGetProperty("supportedGenerationMethods", out var list)
                            ? list.EnumerateArray().Select(item => item.GetString()).ToList()
                            : [];
                        var name = model.TryGetProperty("name", out var value) ? value.GetString() ?? "" : "";
                        if (methods.Contains("generateContent") && name.Length > 0) names.Add(name.StartsWith("models/", StringComparison.Ordinal) ? name["models/".Length..] : name);
                    }
                }
            }
            else if (document.RootElement.TryGetProperty("data", out var data))
            {
                foreach (var model in data.EnumerateArray())
                    if (model.TryGetProperty("id", out var id) && id.GetString() is { Length: > 0 } name) names.Add(name);
            }
            return names.Where(name => IsChatModel(name, config.Provider)).Distinct().OrderByDescending(name => name, StringComparer.Ordinal).ToList();
        }
    }

    /// <summary>Drops embedding, image, audio and other non-chat models from a provider's list.</summary>
    public static bool IsChatModel(string id, AIProvider provider)
    {
        var name = id.ToLowerInvariant();
        string[] excluded = ["embed", "embedding", "tts", "whisper", "transcribe", "audio", "realtime", "moderation",
            "dall-e", "image", "imagen", "davinci", "babbage", "search", "computer-use", "rerank", "aqa"];
        if (excluded.Any(name.Contains)) return false;
        return provider switch
        {
            AIProvider.OpenAI => new[] { "gpt-", "chatgpt-", "o1", "o3", "o4" }.Any(prefix => name.StartsWith(prefix, StringComparison.Ordinal)),
            AIProvider.Claude => name.StartsWith("claude", StringComparison.Ordinal),
            AIProvider.Gemini => name.StartsWith("gemini", StringComparison.Ordinal),
            _ => true
        };
    }

    /// <summary>
    /// A short balance line for the connection test, or null when the provider has no balance API that works with
    /// an API key (OpenAI, Anthropic, Gemini and Volcano Ark only show it in their consoles).
    /// </summary>
    public async Task<string?> BalanceSummaryAsync(AIConfig config, bool chinese, CancellationToken cancellationToken = default)
    {
        if (config.Provider != AIProvider.DeepSeek) return null;
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, $"{NormalizeBaseUrl(config.ApiUrl)}/user/balance");
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", config.ApiKey);
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(TimeSpan.FromSeconds(15));
            using var response = await _httpClient.SendAsync(request, timeout.Token);
            if (!response.IsSuccessStatusCode) return null;
            using var document = JsonDocument.Parse(await response.Content.ReadAsStringAsync(timeout.Token));
            if (!document.RootElement.TryGetProperty("balance_infos", out var infos) || infos.GetArrayLength() == 0) return null;
            static string Text(JsonElement item, string name) =>
                item.TryGetProperty(name, out var value) ? (value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : value.ToString()) : "";
            var parts = infos.EnumerateArray().Select(info =>
            {
                var currency = Text(info, "currency");
                var symbol = currency == "CNY" ? "¥" : currency == "USD" ? "$" : currency + " ";
                var line = symbol + Text(info, "total_balance");
                var toppedUp = Text(info, "topped_up_balance");
                var granted = Text(info, "granted_balance");
                if (toppedUp.Length > 0 && granted.Length > 0)
                    line += chinese ? $"（充值 {symbol}{toppedUp} + 赠送 {symbol}{granted}）" : $" (top-up {symbol}{toppedUp} + granted {symbol}{granted})";
                return line;
            });
            var summary = (chinese ? "账户余额：" : "Account balance: ") + string.Join("; ", parts);
            if (document.RootElement.TryGetProperty("is_available", out var available) && available.ValueKind == JsonValueKind.False)
                summary += chinese ? " —— 余额不足" : " — insufficient balance";
            return summary;
        }
        catch
        {
            return null;
        }
    }

    private static string NormalizeBaseUrl(string value)
    {
        var result = value.Trim().TrimEnd('/');
        foreach (var suffix in new[] { "/chat/completions", "/responses", "/messages" })
        {
            if (result.EndsWith(suffix, StringComparison.OrdinalIgnoreCase))
            {
                result = result[..^suffix.Length];
                break;
            }
        }
        return result;
    }

    private static void Validate(AIConfig config)
    {
        if (!Uri.TryCreate(config.ApiUrl, UriKind.Absolute, out _))
        {
            throw new InvalidOperationException("The API URL is empty or invalid.");
        }
        if (string.IsNullOrWhiteSpace(config.Model))
        {
            throw new InvalidOperationException("Choose an AI model first.");
        }
        if (ProviderCatalog.Get(config.Provider).RequiresApiKey && string.IsNullOrWhiteSpace(config.ApiKey))
        {
            throw new InvalidOperationException("Enter the API key for this provider.");
        }
    }

    private static void EnsureSuccess(HttpResponseMessage response, string responseBody)
    {
        if (!response.IsSuccessStatusCode)
        {
            var detail = responseBody.Length > 800 ? responseBody[..800] : responseBody;
            throw new HttpRequestException($"AI request failed ({(int)response.StatusCode}): {detail}", null, response.StatusCode);
        }
    }

    private static string RequireText(string? text)
    {
        var result = text?.Trim() ?? "";
        return result.Length == 0
            ? throw new InvalidOperationException("The AI provider returned an empty response.")
            : result;
    }
}
