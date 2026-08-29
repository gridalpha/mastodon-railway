# frozen_string_literal: true

# Creates the first Owner account, once, on an empty instance.
#
# Mastodon has no environment variable for a first admin — upstream expects
# `tootctl accounts create`, which generates a password nobody can predict. A
# template deploy has no manual steps, so this runs through Mastodon's own models
# instead of restating its schema, and is guarded so it can never revert
# something the operator has since changed.
#
# `User`'s own `before_create :set_approved` overwrites whatever `approved:` is
# passed, from `Setting.registrations_mode` — which ships as `none` — so a
# freshly created owner is *pending* and every route bounces it back to the
# settings page. `approve!` after the save is what makes the account usable.
#
# Run with `bin/rails runner`, which evaluates this file — so no top-level
# `return`.

username = ENV.fetch('MASTODON_ADMIN_USERNAME', 'admin')
email = ENV['MASTODON_ADMIN_EMAIL'].presence || "admin@#{ENV.fetch('LOCAL_DOMAIN', 'localhost')}"
password = ENV['MASTODON_ADMIN_PASSWORD'].presence
existing = User.joins(:account).find_by(account: { username: username })

if password.nil?
  warn 'railway: MASTODON_ADMIN_PASSWORD is unset — skipping owner bootstrap'
elsif existing
  # Only ever repairs the account this script created, and only while it is
  # still pending — an operator's own moderation decisions are untouched.
  if existing.approved?
    warn 'railway: the owner account already exists — skipping owner bootstrap'
  else
    existing.approve!
    warn "railway: approved the pending owner account @#{username}"
  end
elsif User.exists?
  warn 'railway: another account already exists — skipping owner bootstrap'
else
  role = UserRole.find_by(name: 'Owner')
  user = User.new(
    email: email,
    password: password,
    password_confirmation: password,
    agreement: true,
    role_id: role&.id,
    confirmed_at: Time.now.utc,
    bypass_registration_checks: true
  )
  user.account = Account.new(username: username)

  if user.save
    user.approve!
    warn "railway: created owner account @#{username} (#{email})"
    # A brand new server on a public domain should not accept anonymous signups
    # before its operator has looked at it, but `none` would leave no way in at
    # all. Set only on the boot that creates the owner, so the admin UI stays
    # authoritative afterwards.
    Setting.registrations_mode = 'approved'
  else
    warn "railway: could not create the owner account: #{user.errors.full_messages.join(', ')}"
  end
end
