---
id: ollama
title: 使用 Ollama 本地模型
questions:
  - 怎么用本地模型
  - Ollama 怎么配置
  - Ollama 连不上
  - 不想把数据发给外部模型
  - 可以完全离线用吗
  - 局域网另一台电脑的 Ollama 怎么连
keywords: Ollama, 本地模型, 离线, localhost, 11434, qwen, llama, 局域网
actions: open_settings:api
---
Ollama 可以在你自己的电脑上运行模型，问题和资料不会发给外部服务商。

1. 安装 Ollama，下载一个模型，例如在终端运行 `ollama pull qwen2.5:7b`；
2. 运行 `ollama serve` 启动服务；
3. 在 **设置 → API 配置** 里服务商选择 **Ollama**；
4. API URL 填 `http://localhost:11434/v1`，选择已下载的模型，API Key 留空；
5. 点 **测试连接**，成功后点 **保存**。

连接另一台电脑上的 Ollama 时，URL 填那台电脑的局域网 IP（例如 `http://192.168.1.10:11434/v1`），并在那台电脑上用 `OLLAMA_HOST=0.0.0.0 ollama serve` 启动。只在可信网络里这样做。

连不上时：用 `ollama list` 确认模型已下载，确认 `ollama serve` 正在运行，检查防火墙；macOS 还要允许「本地网络」权限。
