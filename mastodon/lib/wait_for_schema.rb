# frozen_string_literal: true

# Blocks until the web role has finished `db:prepare`.
#
# Railway has no service ordering, so the Sidekiq tiers boot alongside the web
# service and against an empty database. Sidekiq would crash-loop until the
# schema appeared; this waits instead, using the `pg` gem directly so the check
# costs a connection rather than a full Rails boot. It is bounded and falls
# through, so a genuine database fault still surfaces as a Sidekiq failure.

require 'pg'

ATTEMPTS = 90
INTERVAL = 10

def connection_options
  {
    host: ENV['DB_HOST'],
    port: (ENV['DB_PORT'] || '5432').to_i,
    dbname: ENV['DB_NAME'] || 'mastodon_production',
    user: ENV['DB_USER'] || 'mastodon',
    password: ENV['DB_PASS'],
    sslmode: (ENV['DB_SSLMODE'].to_s.empty? ? 'prefer' : ENV['DB_SSLMODE']),
    connect_timeout: 10,
  }
end

ATTEMPTS.times do |attempt|
  begin
    conn = PG.connect(**connection_options)
    ready = conn.exec("SELECT to_regclass('public.accounts') IS NOT NULL AS ready").first['ready']
    conn.close
    if ready == 't'
      warn 'railway: database schema is present'
      exit 0
    end
    warn "railway: waiting for the web service to run migrations (attempt #{attempt + 1})"
  rescue StandardError => e
    warn "railway: waiting for the database (attempt #{attempt + 1}): #{e.class}: #{e.message}"
  end
  sleep INTERVAL
end

warn 'railway: schema never appeared; starting anyway so the failure is visible'
