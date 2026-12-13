---
id: speech-recognition
title: 语音识别服务
questions:
  - 语音识别怎么设置
  - 豆包语音怎么配置
  - Apple 语音识别不可用
  - Windows 语音识别用不了
  - 语音转文字不准
  - App ID 和 Access Token 填哪里
keywords: 语音识别, ASR, 豆包, 火山, Apple, Windows, 转写, App ID, Access Token
actions: open_settings:api
---
语音识别和回答问题的模型是分开配置的：**设置 → API 配置 → 语音识别**。

- **Apple 本地识别**（macOS）：不需要凭证，需要麦克风和语音识别权限；支持的语言取决于系统。
- **Windows 本地语音识别**：不需要凭证，要先在 Windows 设置 → 时间和语言 → 语音 中安装对应语言包；只支持麦克风。
- **豆包语音识别 2.0**：在[火山引擎控制台](https://console.volcengine.com/speech/app)这个网站进入，在左侧的“API 服务中心”找到“豆包流式语音识别模型 2.0”，复制 App ID 和 Access Token 填进来，选择和控制台一致的识别模型，测试连接后保存, 用旧版的。
