using System.Net;
using System.Text;
using System.Text.Json;
using InterviewAssistant.Models;
using InterviewAssistant.Services;

namespace InterviewAssistant.Rag.Tests;

/// <summary>
/// Covers the byte[] image-understanding entry point added for the Settings vision test.
/// Tests only what the app sends to each provider and how responses/errors are handled;
/// the PNG generator itself lives in the WPF project and is verified separately.
/// </summary>
public sealed class VisionTestTests
{
    private static readonly byte[] FakePng = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3];
    private const string Instruction = "Read the single large digit in this image and reply with only that digit.";

    private sealed class JsonHandler(Func<HttpRequestMessage, string> respond) : HttpMessageHandler
    {
        public List<string> Bodies { get; } = [];
        public List<Uri> Uris { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Uris.Add(request.RequestUri!);
            Bodies.Add(request.Content is null ? "" : await request.Content.ReadAsStringAsync(cancellationToken));
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(respond(request), Encoding.UTF8, "application/json") };
        }
    }

    private static string OpenAI(string content) =>
        JsonSerializer.Serialize(new { choices = new[] { new { message = new { content } } } });

    [Fact]
    public async Task OpenAI_compatible_request_carries_the_base64_image_url()
    {
        var handler = new JsonHandler(_ => OpenAI("7"));
        var ai = new AIService(handler);
        var answer = await ai.TestImageAsync(new AIConfig(AIProvider.OpenAI, "https://api.openai.com/v1", "k", "gpt-4.1-mini"), FakePng, Instruction);

        Assert.Equal("7", answer);
        var body = JsonDocument.Parse(Assert.Single(handler.Bodies)).RootElement;
        Assert.Equal("gpt-4.1-mini", body.GetProperty("model").GetString());
        var part = body.GetProperty("messages")[0].GetProperty("content")[1];
        Assert.Equal("image_url", part.GetProperty("type").GetString());
        Assert.StartsWith("data:image/png;base64,", part.GetProperty("image_url").GetProperty("url").GetString());
        Assert.Equal("https://api.openai.com/v1/chat/completions", Assert.Single(handler.Uris).ToString());
    }

    [Fact]
    public async Task DeepSeek_image_request_disables_thinking()
    {
        var handler = new JsonHandler(_ => OpenAI("7"));
        var ai = new AIService(handler);
        await ai.TestImageAsync(new AIConfig(AIProvider.DeepSeek, "https://api.deepseek.com", "k", "deepseek-flash"), FakePng, Instruction);
        var body = JsonDocument.Parse(Assert.Single(handler.Bodies)).RootElement;
        Assert.Equal("disabled", body.GetProperty("thinking").GetProperty("type").GetString());
    }

    [Fact]
    public async Task Claude_request_uses_an_image_content_block()
    {
        var handler = new JsonHandler(_ => JsonSerializer.Serialize(new { content = new[] { new { type = "text", text = "7" } } }));
        var ai = new AIService(handler);
        var answer = await ai.TestImageAsync(new AIConfig(AIProvider.Claude, "https://api.anthropic.com/v1/messages", "k", "claude-sonnet-4-5"), FakePng, Instruction);

        Assert.Equal("7", answer);
        var content = JsonDocument.Parse(Assert.Single(handler.Bodies)).RootElement.GetProperty("messages")[0].GetProperty("content");
        Assert.Equal("image", content[1].GetProperty("type").GetString());
        Assert.Equal("base64", content[1].GetProperty("source").GetProperty("type").GetString());
        Assert.Equal(Convert.ToBase64String(FakePng), content[1].GetProperty("source").GetProperty("data").GetString());
    }

    [Fact]
    public async Task Gemini_request_uses_inline_data_and_model_url()
    {
        var handler = new JsonHandler(_ => JsonSerializer.Serialize(new { candidates = new[] { new { content = new { parts = new[] { new { text = "7" } } } } } }));
        var ai = new AIService(handler);
        var answer = await ai.TestImageAsync(new AIConfig(AIProvider.Gemini, "https://generativelanguage.googleapis.com/v1beta", "k", "gemini-2.0-flash"), FakePng, Instruction);

        Assert.Equal("7", answer);
        var parts = JsonDocument.Parse(Assert.Single(handler.Bodies)).RootElement.GetProperty("contents")[0].GetProperty("parts");
        Assert.Equal("image/png", parts[1].GetProperty("inlineData").GetProperty("mimeType").GetString());
        Assert.Contains("models/gemini-2.0-flash:generateContent", Assert.Single(handler.Uris).ToString());
    }

    [Fact]
    public async Task Missing_key_is_reported_without_a_request()
    {
        var handler = new JsonHandler(_ => OpenAI("7"));
        var ai = new AIService(handler);
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            ai.TestImageAsync(new AIConfig(AIProvider.OpenAI, "https://api.openai.com/v1", "", "gpt-4.1-mini"), FakePng, Instruction));
        Assert.Contains("API key", error.Message);
        Assert.Empty(handler.Bodies);
    }

    [Fact]
    public async Task Empty_reply_fails_instead_of_succeeding()
    {
        var handler = new JsonHandler(_ => OpenAI("   "));
        var ai = new AIService(handler);
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            ai.TestImageAsync(new AIConfig(AIProvider.OpenAI, "https://api.openai.com/v1", "k", "gpt-4.1-mini"), FakePng, Instruction));
    }
}
