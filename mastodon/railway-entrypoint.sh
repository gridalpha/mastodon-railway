#!/bin/bash
# Entrypoint for every Ruby role of Mastodon on Railway.
#
# One image serves three services; MASTODON_ROLE picks which. Anything a Railway
# variable cannot express is computed here, at boot, from values the deployment
# already has.
set -euo pipefail

ROLE="${MASTODON_ROLE:-web}"
log() { printf 'railway: %s\n' "$*" >&2; }

# --- Web Push keypair -------------------------------------------------------
# Derived rather than generated: the container is recreated on every deploy and
# a fresh keypair would invalidate every existing push subscription.
if [ -z "${VAPID_PRIVATE_KEY:-}" ] || [ -z "${VAPID_PUBLIC_KEY:-}" ]; then
  eval "$(ruby /usr/local/lib/railway/vapid.rb)"
  export VAPID_PRIVATE_KEY VAPID_PUBLIC_KEY
  log 'derived the Web Push VAPID keypair from SECRET_KEY_BASE'
fi

# --- Federation identity ----------------------------------------------------
# LOCAL_DOMAIN is baked into every ActivityPub identifier this server emits and
# cannot be changed later, so default it to the service's own public domain
# rather than letting it be empty on a first deploy.
if [ -z "${LOCAL_DOMAIN:-}" ]; then
  export LOCAL_DOMAIN="${RAILWAY_PUBLIC_DOMAIN:-localhost}"
  log "LOCAL_DOMAIN defaulted to ${LOCAL_DOMAIN}"
fi

case "$ROLE" in
  web)
    # Bounded, because Railway has no service ordering and Postgres may still be
    # starting. Ending in `exec` either way keeps a real failure visible.
    for attempt in $(seq 1 30); do
      if bundle exec rails db:prepare; then
        log 'database is prepared'
        break
      fi
      log "db:prepare failed (attempt ${attempt}); retrying in 10s"
      sleep 10
    done

    bundle exec rails runner /usr/local/lib/railway/bootstrap_owner.rb || \
      log 'owner bootstrap failed; continuing so the server still starts'

    exec bundle exec puma -C config/puma.rb
    ;;

  sidekiq)
    ruby /usr/local/lib/railway/wait_for_schema.rb
    # Every queue except `scheduler`, which is a singleton and lives in its own
    # service. `:listened_queues_only: true` in config/sidekiq.yml means a process
    # that does not listen to `scheduler` also does not enqueue for it, so this
    # tier is safe to run at more than one replica.
    exec bundle exec sidekiq -q default -q push -q ingress -q mailers -q pull -q fasp
    ;;

  sidekiq-scheduler)
    ruby /usr/local/lib/railway/wait_for_schema.rb
    # Exactly one replica, forever: these are cron-shaped jobs and a second
    # process would run every one of them twice.
    exec bundle exec sidekiq -q scheduler
    ;;

  *)
    log "unknown MASTODON_ROLE '${ROLE}'; running the arguments verbatim"
    exec "$@"
    ;;
esac
