---
id: ai-model
title: 配置 AI 模型
questions:
  - 怎么配置 API
  - API Key 填在哪里
  - 怎么换模型
  - 怎么切换服务商
  - 测试连接失败怎么办
  - 当前用的是哪个模型
  - 提示 API Key 无效
  - 怎么用 DeepSeek / OpenAI / Claude / Gemini
keywords: API, Key, 密钥, 模型, 服务商, 测试连接, DeepSeek, OpenAI, Claude, Gemini, 火山方舟, 豆包
actions: open_settings:api
---
Jomi 用一套**全局模型配置**，正式面试、截图问答、公司资料解析和模拟面试都用它。

1. 打开 **设置 → API 配置**；
2. 在「服务商」里选择 Ollama、DeepSeek、OpenAI、Claude、Gemini 或火山方舟；
3. 在「当前模型」里选择具体模型；
4. 检查 API URL，填写这个服务商的 API Key（Ollama 一般不用填）；
5. 点 **测试连接**，成功后点 **保存**。

每个服务商的配置分开保存，最后点保存的那个就是当前生效的服务商。API Key 只保存在本机（macOS 钥匙串 / Windows 凭据管理器），只会发给你选的服务商。

如果测试连接失败：确认 Key 和服务商对应、账户余额充足、账号有这个模型的调用权限。
