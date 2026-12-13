---
id: privacy
title: Privacy and data storage
questions:
  - Where is my data stored
  - How do I change the data folder
  - Is my data uploaded
  - Is my API key safe
  - How do I delete all data
  - Are Jomi chats uploaded
keywords: privacy, data, storage, folder, upload, security, clear, delete, migrate
actions: open_settings:storage
---
- Interview history, knowledge bases and screenshots are stored on this device; view, move or clear them in **Settings → Data Storage**.
- API keys live in the macOS Keychain / Windows Credential Manager and are only sent to the provider you chose.
- Only when an external model is called are the relevant question and passages sent to that provider. Use Ollama to stay fully local.
- Chats with Jomi are stored only on this device and never uploaded.
- Diagnostic logs are uploaded only if you submit feedback with "Include diagnostic logs" ticked; they are redacted first and deleted after 30 days.

After moving the data folder, quit and reopen the app. Don't move database files while the app is running.
