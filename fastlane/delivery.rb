# frozen_string_literal: true

require 'shellwords'
require 'tmpdir'

module Delivery
  ROOT = File.expand_path('..', __dir__)
  TEAM_ID = '43AWMS3YJX'
  APP = 'xyz.depollsoft.monkeykeyboard'
  KEYBOARD = "#{APP}.keyboard"
  IDENTIFIERS = { APP => 'Monkey Keyboard', KEYBOARD => 'Monkey Keyboard Extension' }.freeze
  API_KEYS = %w[APP_STORE_CONNECT_API_KEY_ID APP_STORE_CONNECT_API_ISSUER_ID APP_STORE_CONNECT_API_KEY_CONTENT].freeze

  def self.signing_mode
    mode = ENV.fetch('IOS_SIGNING_MODE', 'match')
    raise 'IOS_SIGNING_MODE must be match or cloud' unless %w[match cloud].include?(mode)
    mode
  end

  def self.check_credentials!(write: false, match: true)
    required = API_KEYS.dup
    if match
      required << 'MATCH_PASSWORD'
      required << 'MATCH_GIT_BASIC_AUTHORIZATION' unless write && !ENV['MATCH_GIT_WRITE_BASIC_AUTHORIZATION'].to_s.empty?
    end
    missing = required.select { |key| ENV[key].to_s.strip.empty? }
    raise "Missing signing configuration: #{missing.join(', ')}" unless missing.empty?
  end

  # The p8 is available to Xcode only during export. Never put key data on
  # the command line or leave it in the workspace or exported products.
  def self.with_cloud_export(archive, output, key)
    raise 'Invalid Apple key ID' unless key.fetch(:key_id).match?(/\A[A-Za-z0-9]+\z/)

    Dir.mktmpdir('keyboard-signing-') do |directory|
      path = File.join(directory, "AuthKey_#{key[:key_id]}.p8")
      File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(key.fetch(:key)) }
      yield [
        'xcodebuild', '-exportArchive', '-archivePath', archive, '-exportPath', output,
        '-exportOptionsPlist', File.join(ROOT, 'fastlane/CloudExport.plist'),
        '-allowProvisioningUpdates', '-authenticationKeyPath', path,
        '-authenticationKeyID', key.fetch(:key_id), '-authenticationKeyIssuerID', key.fetch(:issuer_id)
      ]
    end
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
