---
id: speech-recognition
title: Speech recognition services
questions:
  - How do I set up speech recognition
  - How do I configure Doubao speech
  - Apple speech recognition is unavailable
  - Windows speech recognition doesn't work
  - Transcription is inaccurate
  - Where do I enter App ID and Access Token
keywords: speech recognition, ASR, Doubao, Volcano, Apple, Windows, transcription, App ID, Access Token
actions: open_settings:api
---
Speech recognition is configured separately from the answering model: **Settings → API Configure → Speech Recognition**.

- **Apple on-device** (macOS): no credentials; needs microphone and speech recognition permission; languages depend on the system.
- **Windows on-device**: no credentials; install the language's speech pack under Windows Settings → Time & language → Speech; microphone only.
- **Doubao Speech 2.0**: create an app in the Volcano Engine console, enable streaming recognition, copy the App ID and Access Token here, pick the matching model, test and save.

With Doubao, audio is sent directly to that provider.
