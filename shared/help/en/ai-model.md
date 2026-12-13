---
id: ai-model
title: Configure the AI model
questions:
  - How do I set up the API
  - Where do I enter my API key
  - How do I change the model
  - How do I switch providers
  - Test connection failed
  - Which model am I using
  - It says my API key is invalid
  - How do I use DeepSeek / OpenAI / Claude / Gemini
keywords: API, key, model, provider, test connection, DeepSeek, OpenAI, Claude, Gemini, Volcano Ark, Doubao
actions: open_settings:api
---
Jomi uses one **global model configuration** for live interviews, screenshot questions, company research and mock interviews.

1. Open **Settings → API Configure**;
2. Pick a provider: Ollama, DeepSeek, OpenAI, Claude, Gemini or Volcano Ark;
3. Pick a model under "Current model";
4. Check the API URL and enter that provider's API key (Ollama usually needs none);
5. Click **Test Connection**, then **Save**.

Each provider's settings are stored separately; the last one you saved is the active one. API keys stay on this device (macOS Keychain / Windows Credential Manager) and are only sent to the provider you chose.

If the test fails: make sure the key matches the provider, the account has credit, and the account can use that model.
