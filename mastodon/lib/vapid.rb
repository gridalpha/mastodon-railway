# frozen_string_literal: true

# Prints `KEY='value'` lines for Mastodon's Web Push VAPID keypair.
#
# The two variables are halves of one P-256 keypair: Mastodon signs push
# requests with the private half and hands browsers the public half, so a
# mismatched pair deploys green and then fails every push subscription. Railway's
# `${{secret(N)}}` cannot express that relationship, so the pair is derived here
# from a seed the deployment already has.
#
# Deriving rather than generating matters: the container is recreated on every
# deploy, and a freshly generated key would invalidate every existing push
# subscription each time.

require 'openssl'
require 'base64'

seed = ENV['VAPID_KEY_SEED'].to_s
seed = ENV['SECRET_KEY_BASE'].to_s if seed.empty?
abort 'railway: cannot derive VAPID keys — set SECRET_KEY_BASE or VAPID_KEY_SEED' if seed.empty?

group = OpenSSL::PKey::EC::Group.new('prime256v1')
order = group.order

# A private key is any scalar in [1, order-1]. SHA-256 of a domain-separated
# seed is uniformly distributed well below the order, so the reduction is safe.
digest = OpenSSL::Digest::SHA256.digest("mastodon-railway/vapid/v1\n#{seed}")
scalar = (OpenSSL::BN.new(digest.unpack1('H*'), 16) % (order - 1)) + 1

private_octets = scalar.to_s(2).rjust(32, "\x00")
public_octets = group.generator.mul(scalar).to_octet_string(:uncompressed)

encode = ->(bytes) { Base64.urlsafe_encode64(bytes, padding: false) }

puts "VAPID_PRIVATE_KEY='#{encode.call(private_octets)}'"
puts "VAPID_PUBLIC_KEY='#{encode.call(public_octets)}'"
