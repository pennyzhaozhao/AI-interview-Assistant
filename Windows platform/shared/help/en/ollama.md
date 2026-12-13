---
id: ollama
title: Use a local model with Ollama
questions:
  - How do I use a local model
  - How do I set up Ollama
  - Ollama won't connect
  - I don't want my data sent to an external model
  - Can I use it fully offline
  - How do I connect to Ollama on another computer
keywords: Ollama, local model, offline, localhost, 11434, qwen, llama, LAN
actions: open_settings:api
---
Ollama runs models on your own computer, so questions and materials are not sent to an outside provider.

1. Install Ollama and download a model, e.g. `ollama pull qwen2.5:7b`;
2. Start it with `ollama serve`;
3. In **Settings → API Configure**, choose **Ollama**;
4. Set the API URL to `http://localhost:11434/v1`, pick a downloaded model and leave the API key empty;
5. Click **Test Connection**, then **Save**.

For Ollama on another computer, use that computer's LAN address (e.g. `http://192.168.1.10:11434/v1`) and start it there with `OLLAMA_HOST=0.0.0.0 ollama serve`. Only do this on a trusted network.

Can't connect? Check `ollama list`, make sure `ollama serve` is running, and check the firewall; on macOS also allow Local Network access.
