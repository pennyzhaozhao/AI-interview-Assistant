# Support log service

This Worker accepts user feedback from the macOS and Windows apps, optionally stores privacy-redacted diagnostic logs and one compressed image, and returns a short tracking code plus a private tracking token. Each report also contains a private user/developer conversation (up to 100 messages). Reports and image objects are stored under separate Workers KV keys for 30 days. `/admin` is protected by HTTP Basic authentication using the `ADMIN_TOKEN` secret.

Deployment:

1. Run `wrangler login` in an interactive terminal.
2. From this directory, run `npm install` and `npm run types`.
3. Set the admin password with `wrangler secret put ADMIN_TOKEN` (enter a long random value at the prompt).
4. Run `npm run deploy`.
5. The production endpoint is `https://interview-assistant-log-upload.zhaopeiyu1507288.workers.dev`; keep the centralized endpoints in `SupportLogUploader.swift` and `SupportLogUploader.cs` in sync if it changes.

Open `https://<worker-url>/admin`; the browser asks for a username and password. The username can be anything and the password is `ADMIN_TOKEN`. The dashboard lists real submissions and supports issue/log search, status filtering, detail inspection, protected image preview/download, log copy/download, CSV export, and status updates.

Public app API:

- `POST /v1/feedback` creates feedback with optional logs.
- `GET /v1/feedback/:code` requires `X-Feedback-Token` and returns the current status and conversation.
- `POST /v1/feedback/:code/messages` requires `X-Feedback-Token` and appends a user reply.
- `POST /v1/logs` remains available for older app builds.
- `GET /v1/jomi/content?format=1` serves Jomi's help articles and spec (anonymous, read-only). It returns an `ETag`;
  the apps send `If-None-Match` and get `304` when nothing changed.

Jomi help content:

The apps update Jomi's answers from this Worker without a new release. `npm run deploy` (and `npm run check`/`dev`)
first runs `npm run jomi`, which packs `../shared/help/{zh,en}/*.md` and `../shared/jomi/{strings,errors,intents}.json`
into `src/jomi-content.generated.ts` (not committed). So to publish edited help: edit `shared/`, commit, then
`npm run deploy` here — or let `.github/workflows/jomi-content.yml` deploy on push to `main` once the
`CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` repository secrets are set.

Apps check at start-up and whenever the Jomi chat opens (at most every 10 minutes), keep the last good copy on the
device and fall back to the copy bundled with the app. A package is ignored by an app when it lacks any text that
app version shows, so removing a key from `strings.json` only takes effect for apps released without it.

Admin API:

- `GET /admin/logs` lists/searches reports.
- `GET /admin/logs/:code` returns full details.
- `PATCH /admin/logs/:code` updates `new`, `review`, or `resolved` status.
- `POST /admin/logs/:code/messages` appends a developer reply.
