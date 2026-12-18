# frozen_string_literal: true

require_relative '../fastlane/delivery'

def expect_error(message)
  yield
rescue RuntimeError => e
  raise unless e.message.include?(message)
else
  abort "Expected error containing #{message}"
end

profiles = {
  Delivery::APP => 'match AppStore xyz.depollsoft.monkeykeyboard',
  Delivery::KEYBOARD => 'match AppStore xyz.depollsoft.monkeykeyboard.keyboard'
}
args = Shellwords.split(Delivery.signing_arguments(profiles, '12345'))
abort 'App profile did not survive quoting' unless args.include?("MK_APP_PROFILE=#{profiles[Delivery::APP]}")
abort 'Keyboard profile did not survive quoting' unless args.include?("MK_KEYBOARD_PROFILE=#{profiles[Delivery::KEYBOARD]}")
abort 'Build number was not applied' unless args.include?('CURRENT_PROJECT_VERSION=12345')
expect_error('Invalid build number') { Delivery.signing_arguments(profiles, 'bad value') }
expect_error(Delivery::KEYBOARD) { Delivery.signing_arguments({ Delivery::APP => 'App' }, '123') }

# Fake credentials only. These checks run in a short-lived process with no Apple access.
(Delivery::API_KEYS + %w[MATCH_PASSWORD MATCH_GIT_BASIC_AUTHORIZATION MATCH_GIT_WRITE_BASIC_AUTHORIZATION]).each do |key|
  ENV.delete(key)
end
expect_error('APP_STORE_CONNECT_API_KEY_ID') { Delivery.check_credentials! }
Delivery::API_KEYS.each { |key| ENV[key] = 'test' }
ENV['MATCH_PASSWORD'] = 'test'
ENV['MATCH_GIT_WRITE_BASIC_AUTHORIZATION'] = 'test'
Delivery.check_credentials!(write: true)
expect_error('MATCH_GIT_BASIC_AUTHORIZATION') { Delivery.check_credentials! }
ENV['MATCH_GIT_BASIC_AUTHORIZATION'] = 'test'
Delivery.check_credentials!
puts 'Verified signing arguments and missing-credential checks.'

ENV.delete('MATCH_PASSWORD')
ENV.delete('MATCH_GIT_BASIC_AUTHORIZATION')
ENV.delete('IOS_SIGNING_MODE')
abort 'Match must be the default' unless Delivery.signing_mode == 'match'
ENV['IOS_SIGNING_MODE'] = 'cloud'
abort 'Expected Xcode cloud signing' unless Delivery.signing_mode == 'cloud'
Delivery.check_credentials!(match: false)
ENV['IOS_SIGNING_MODE'] = 'other'
expect_error('IOS_SIGNING_MODE') { Delivery.signing_mode }

stub = { key_id: 'TEST123456', issuer_id: 'test-team', key: 'mock-private-data' }
key_path = nil
expect_error('simulate export failure') do
  Delivery.with_cloud_export('/tmp/test.xcarchive', '/tmp/test-export', stub) do |args|
    key_path = args[args.index('-authenticationKeyPath') + 1]
    abort 'Key data on command line' if args.join(' ').include?(stub[:key])
    abort 'Missing key' unless File.read(key_path) == stub[:key]
    abort 'Private key permissions too broad' unless (File.stat(key_path).mode & 0o077).zero?
    abort 'Wrong export options' unless File.file?(args[args.index('-exportOptionsPlist') + 1])
    raise 'simulate export failure'
  end
end
abort 'Key survived export failure' if File.exist?(key_path)
puts 'Verified cloud export and temporary key cleanup.'
