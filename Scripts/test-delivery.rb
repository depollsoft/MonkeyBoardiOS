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
