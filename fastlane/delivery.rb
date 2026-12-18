# frozen_string_literal: true

require 'shellwords'

module Delivery
  ROOT = File.expand_path('..', __dir__)
  TEAM_ID = '43AWMS3YJX'
  APP = 'xyz.depollsoft.monkeykeyboard'
  KEYBOARD = "#{APP}.keyboard"
  IDENTIFIERS = { APP => 'Monkey Keyboard', KEYBOARD => 'Monkey Keyboard Extension' }.freeze
  API_KEYS = %w[APP_STORE_CONNECT_API_KEY_ID APP_STORE_CONNECT_API_ISSUER_ID APP_STORE_CONNECT_API_KEY_CONTENT].freeze

  def self.check_credentials!(write: false)
    required = API_KEYS + %w[MATCH_PASSWORD]
    required << 'MATCH_GIT_BASIC_AUTHORIZATION' unless write && !ENV['MATCH_GIT_WRITE_BASIC_AUTHORIZATION'].to_s.empty?
    missing = required.select { |key| ENV[key].to_s.strip.empty? }
    raise "Missing signing configuration: #{missing.join(', ')}" unless missing.empty?
  end

  # Pass distinct profile names through the target-specific Release settings.
  # The checked-in project can still use automatic signing in Xcode.
  def self.signing_arguments(profiles, build_number)
    raise 'Invalid build number' unless build_number.match?(/\A[1-9]\d{0,9}\z/)

    IDENTIFIERS.each_key do |identifier|
      raise "Match returned no profile for #{identifier}" if profiles[identifier].to_s.empty?
    end
    Shellwords.join([
      "DEVELOPMENT_TEAM=#{TEAM_ID}",
      'CODE_SIGN_STYLE=Manual',
      'CODE_SIGN_IDENTITY=Apple Distribution',
      "MK_APP_PROFILE=#{profiles.fetch(APP)}",
      "MK_KEYBOARD_PROFILE=#{profiles.fetch(KEYBOARD)}",
      "CURRENT_PROJECT_VERSION=#{build_number}"
    ])
  end
end
