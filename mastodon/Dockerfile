# Mastodon on Railway.
#
# The published image already contains everything Mastodon needs, so this is a
# single thin layer on top of it. What it adds is boot-time work that no Railway
# variable can express:
#
#   * the Web Push VAPID keypair, which is a matched P-256 pair — `${{secret(N)}}`
#     emits two unrelated random strings and every push subscription then fails
#   * `db:prepare` and the first-owner bootstrap, so a template deploy has no
#     manual steps
#   * a role switch, so web, the Sidekiq worker tier and the Sidekiq scheduler
#     all build from one image and differ only by `MASTODON_ROLE`
#
# The tag is pinned because the streaming service runs a *different* image that
# has to stay in lockstep with this one.
FROM ghcr.io/mastodon/mastodon:v4.7.0

# The base image ends on `USER mastodon`; RUN and COPY inherit that.
USER root

COPY railway-entrypoint.sh /usr/local/bin/railway-entrypoint
COPY lib/ /usr/local/lib/railway/

RUN set -eux; \
    chmod 0755 /usr/local/bin/railway-entrypoint; \
    # Fail the build, not a container, on a typo in anything committed here.
    bash -n /usr/local/bin/railway-entrypoint; \
    for f in /usr/local/lib/railway/*.rb; do ruby -c "$f"; done

USER mastodon

# The base image declares an ENTRYPOINT and no CMD, so Railway cannot start it
# unmodified. `tini -s` registers as a subreaper because Railway's own init holds
# PID 1; TINI_KILL_PROCESS_GROUP makes a redeploy's SIGTERM reach Puma/Sidekiq.
ENV TINI_KILL_PROCESS_GROUP=1
ENTRYPOINT ["/usr/bin/tini", "-s", "--", "/usr/local/bin/railway-entrypoint"]
