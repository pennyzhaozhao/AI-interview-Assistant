# Jomi shared spec

The macOS and Windows apps both bundle this folder and `shared/help/`, so the
two Jomi implementations answer with the same text, rules and help articles.

| File | What it holds |
|---|---|
| `strings.json` | Every chat and panel string, `zh` and `en`. Placeholders are `{0}`, `{1}`. |
| `intents.json` | Offline intent rules, checked in order before help retrieval. |
| `errors.json` | Error catalog: code → where, cause, steps, actions, related help article. |
| `actions.json` | Action ids a message button can carry, and the confirmation cards. |

## Help articles (`shared/help/<lang>/*.md`)

```
---
id: ai-model
title: 配置 AI 模型
questions:
  - 怎么配置 API
keywords: API, Key, 模型
actions: open_settings:api, feedback_draft
---
Markdown body (bold, `code`, numbered and bulleted lists).
```

Only these keys are read; `questions` is a `  - ` list, `keywords` and `actions`
are comma-separated. Keep `id` identical across languages.

## Answering a message (phase 2, no model)

1. Intent rules (`intents.json`), first match wins:
   - `exact` intents match only when the whole message is one of the patterns;
   - `skipWhenHowQuestion` intents are skipped when the message contains a
     `howWords` entry (so "怎么反馈" goes to the help article, "我要反馈" to the draft);
   - `requiresUnreadError` intents only match while an error is unread;
   - `needsAI` intents reply with `needsAI` and their `fallbackActions`.
2. Help retrieval over title + questions + keywords: CJK character bigrams and
   Latin words, Dice overlap against each question, plus keyword hits.
   - score ≥ 0.45 and ahead of the runner-up → answer with the article;
   - otherwise up to 3 articles with score ≥ 0.18 → "did you mean";
   - otherwise `nomatch` with a `feedback_draft` button.
3. Nothing is written or sent without a confirmation card the user clicked.

## Errors

The app reports `JomiCenter.report(code)` (macOS) / `JomiCenter.Report(code)`
(Windows). Jomi switches to the oops sprite and shows a red dot; it never opens
the chat by itself. Opening the chat explains the latest unread error.

AI errors are mapped from HTTP status: 401/403 → `ai.401`, 402/429 → `ai.429`,
5xx → `ai.server`, timeouts and unreachable hosts → `ai.timeout`.

## Conversation

Stored locally only (≤ 200 messages, oldest dropped). "New chat" clears it.

## Online updates

These files are also served by the support Worker (`GET /v1/jomi/content`, see `support-log-worker/README.md`),
so edits reach users without a new app release once the Worker is deployed. Keep every key in `strings.json`:
an app ignores downloaded content that lacks a text it shows. New action ids, new error codes reported by the
apps, and new `strings.json` keys used by new UI still need an app release.
