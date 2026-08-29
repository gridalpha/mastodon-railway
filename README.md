# mastodon-railway

Deployment sources for running [Mastodon](https://github.com/mastodon/mastodon)
on [Railway](https://railway.com).

Two build contexts, six services:

| Directory | Railway services | What it is |
|---|---|---|
| `mastodon/` | `web`, `sidekiq`, `sidekiq-scheduler` | `ghcr.io/mastodon/mastodon:v4.7.0` plus a boot-time entrypoint; `MASTODON_ROLE` picks the role |
| `media-gateway/` | `media` | A dependency-free Node service that serves Mastodon's public media out of Railway's managed bucket |

The `streaming` service runs the upstream `ghcr.io/mastodon/mastodon-streaming`
image unmodified and needs nothing from this repo.

## Why the entrypoint exists

* **Web Push VAPID keys are a matched P-256 keypair.** Railway's `${{secret(N)}}`
  emits unrelated random strings, so the pair is derived from `SECRET_KEY_BASE`
  at boot — deterministically, because a regenerated key on every deploy would
  invalidate every push subscription. Set `VAPID_PRIVATE_KEY` and
  `VAPID_PUBLIC_KEY` to override.
* **A template deploy has no manual steps.** The web role runs `db:prepare` and,
  on an empty instance only, creates the first Owner account from
  `MASTODON_ADMIN_PASSWORD` and switches registrations to *approved*.
* **Railway has no service ordering.** The Sidekiq roles wait for the schema
  instead of crash-looping against an empty database.

## Why the media gateway exists

Railway's managed object storage has no anonymous read and no `PutBucketPolicy`,
but Mastodon hands browsers and federated peers plain `https://<host>/<key>`
media URLs. The gateway signs those reads with SigV4 and streams them back. It
accepts only `GET`/`HEAD` under Mastodon's public attachment prefixes — never
`backups/`, which Mastodon serves itself through a short-lived presigned URL.

## Variables

Both services take their configuration from Railway variables; see the
deployment profile in the pipeline repo for the full list. Nothing in this repo
contains a secret.
