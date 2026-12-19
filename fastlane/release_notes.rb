# frozen_string_literal: true

module ReleaseNotes
  DEFAULT_TESTFLIGHT = 'Try swipe typing, hold for punctuation, and switch between split and compact layouts.'
  FIREBASE_MAX_LENGTH = 16_000
  TESTFLIGHT_MAX_LENGTH = 4000

  module_function

  def firebase(env = ENV)
    explicit = normalize(env['FIREBASE_RELEASE_NOTES'])
    return enforce_limit(explicit, FIREBASE_MAX_LENGTH) if explicit

    current(env, max_length: FIREBASE_MAX_LENGTH)
  end

  def testflight(env = ENV)
    explicit = normalize(env['TESTFLIGHT_NOTES'])
    return enforce_limit(explicit, TESTFLIGHT_MAX_LENGTH) if explicit

    current(env, max_length: TESTFLIGHT_MAX_LENGTH) || DEFAULT_TESTFLIGHT
  end

  def current(env = ENV, max_length: nil)
    pr_number = normalize(env['MB_PR_NUMBER'])
    pr_title = normalize(env['MB_PR_TITLE'])
    branch_name = normalize(env['MB_BRANCH_NAME'])
    build_name = normalize(env['MB_BUILD_NAME'])
    build_number = normalize(env['MB_BUILD_NUMBER'] || env['BUILD_NUMBER'])
    source_sha = normalize(env['MB_SOURCE_SHA'])
    repository = normalize(env['GITHUB_REPOSITORY'])
    server_url = normalize(env['GITHUB_SERVER_URL']) || 'https://github.com'
    pr_commits = normalize(env['MB_PR_COMMITS'])
    last_commit = normalize(env['MB_LAST_COMMIT']) ||
                  first_commit(pr_commits) ||
                  source_sha&.slice(0, 7)

    return nil if pr_number.nil? && pr_title.nil? && branch_name.nil? && last_commit.nil?

    identity = if pr_number || pr_title
                 headline(pr_number: pr_number, pr_title: pr_title)
               else
                 "Branch: #{branch_name}"
               end
    identity = "Main build: #{identity}" if branch_name == 'main' && (pr_number || pr_title)

    required_lines = [identity]
    required_lines << "Last commit: #{last_commit}" if last_commit
    lines = fit_required_lines(required_lines, max_length)

    lines << "Branch: #{branch_name}" if branch_name && (pr_number || pr_title)
    version_line = format_version(build_name: build_name, build_number: build_number)
    lines << version_line if version_line
    lines << "PR: #{server_url}/#{repository}/pull/#{pr_number}" if repository && pr_number

    header = lines.join("\n")
    result = append_commits(header, pr_commits, max_length: max_length)
    enforce_limit(result, max_length)
  end

  def headline(pr_number:, pr_title:)
    return "PR ##{pr_number}: #{pr_title}" if pr_number && pr_title
    return "PR ##{pr_number}" if pr_number

    pr_title
  end

  def format_version(build_name:, build_number:)
    return nil if build_name.nil? && build_number.nil?
    return "Version: #{build_name} (#{build_number})" if build_name && build_number
    return "Version: #{build_name}" if build_name

    "Build: #{build_number}"
  end

  def first_commit(raw_commits)
    raw_commits&.split("\n")&.find { |line| !line.empty? }
  end

  def fit_required_lines(lines, max_length)
    return lines if max_length.nil? || lines.join("\n").length <= max_length

    line_limit = [(max_length - lines.length + 1) / lines.length, 1].max
    lines.map { |line| line.length <= line_limit ? line : line[0, line_limit] }
  end

  def append_commits(header, raw_commits, max_length:)
    return header if raw_commits.nil?

    commit_lines = raw_commits.split("\n").reject(&:empty?)
    return header if commit_lines.empty?

    result = "#{header}\n\nCommits:"
    included = 0

    commit_lines.each_with_index do |line, index|
      entry = "\n- #{line}"
      remaining = commit_lines.length - index - 1
      suffix = remaining.positive? ? "\n... and #{remaining} more" : ''

      candidate = result + entry
      if max_length.nil? || (candidate + suffix).length <= max_length
        result = candidate
        included += 1
      else
        break
      end
    end

    return header if included.zero?

    result += "\n... and #{commit_lines.length - included} more" if included < commit_lines.length
    result
  end

  def enforce_limit(text, max_length)
    return text if max_length.nil? || text.length <= max_length

    truncated = text[0, max_length]
    last_newline = truncated.rindex("\n")
    last_newline ? truncated[0, last_newline] : truncated
  end

  def normalize(value)
    trimmed = value.to_s.strip
    trimmed.empty? ? nil : trimmed
  end
end
