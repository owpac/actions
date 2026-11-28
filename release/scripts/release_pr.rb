# Update the pull request "chore: release <version>".
#
# The workflow release-pr runs this script on main, after each push to main and each day. The
# script finds the commits of main after the last release. If there are commits, it writes the
# next version in VERSION. Then git-cliff writes all of CHANGELOG.md again, from the release tags
# (the configuration of release/cliff.toml, see cliff.rb). Then the script pushes the branch
# release, and opens or updates its pull request.
#
# A merge of the release pull request before its update can put a new commit of main into the
# release. The next pull request puts this commit into the section of this release. Each section
# also gets the date of its release commit.
#
# The version is YYYY.M.N (CalVer): the month in UTC, and the number of the release in this month.
# The month has no leading zero.
#
# The script pushes and opens the pull request with the token of a GitHub App (GH_TOKEN, and the
# credentials of the checkout). GitHub starts the checks of this pull request, like for a person.
# APP_SLUG gives the slug of the App: the commit has the name of the App. REPOSITORY, PROJECT_NAME
# and FIRST_RELEASE_AFTER_SHA give the configuration of git-cliff (cliff.rb).
#
# GitHub refuses the body of a pull request with more than 65536 characters. If the notes make the
# body too long, the body gives a link to CHANGELOG.md of the branch release.
#
#   RELEASE_PR_DRY_RUN=1   print the version and the changelog, and change nothing
require "time"
require_relative "actions"
require_relative "cliff"

module ReleasePr
  UNRELEASED_VERSION = "0.0.0"
  RELEASE_COMMIT_PREFIX = "chore: release "
  RELEASE_BRANCH = "release"
  VERSION_PATTERN = /\A(\d{4})\.(\d+)\.(\d+)\z/
  # The limit of GitHub for the body of a pull request, in characters. The script compares the
  # bytes: a character has 1 byte or more.
  PULL_REQUEST_BODY_LIMIT = 65_536
  RECOVERY_HELP = "https://github.com/owpac/actions#recover-a-failed-release"
  PULL_REQUEST_HELP = <<~TEXT.strip
    Merge this pull request to release %<version>s. The workflow release-pr updates it after each push to main, and each day.
    The workflow release-merge merges it each day at 19:00 UTC, if all the checks pass. To stop the release, convert it to a draft.
  TEXT

  module_function

  # Writes a line of the log, with the name of the script.
  def say(message)
    Actions.log("release-pr: #{message}")
  end

  # The numbers of a version YYYY.M.N, to sort the versions. Raises ArgumentError for another text.
  def version_key(version)
    match = VERSION_PATTERN.match(version)
    raise ArgumentError, "Not a version YYYY.M.N: #{version.inspect}" if match.nil?

    match.captures.map(&:to_i)
  end

  # The highest version in the tags, or nil. The other tags have no effect.
  def last_release(tags)
    tags.grep(VERSION_PATTERN).max_by { |tag| version_key(tag) }
  end

  # The lowest version in the tags, or nil.
  def first_release(tags)
    tags.grep(VERSION_PATTERN).min_by { |tag| version_key(tag) }
  end

  # Raises ArgumentError if the commit after_sha is not before the first release tag (or before
  # HEAD, with no release tag). The range after_sha..HEAD must have all the releases: the commit of
  # the first release must come after after_sha. A commit is its own ancestor: the function also
  # refuses the commit of the limit.
  def check_first_release_after_sha(after_sha, tags, run:)
    limit = first_release(tags) || "HEAD"
    error = "The commit #{after_sha} of the input first-release-after-sha is not before #{limit}: give a commit before the first release."
    begin
      run.call([ "git", "merge-base", "--is-ancestor", after_sha, limit ])
    rescue Actions::CommandError
      raise ArgumentError, error
    end
    raise ArgumentError, error if run.call([ "git", "rev-parse", "#{limit}^{commit}" ]).casecmp?(after_sha)
  end

  # The version of the next release: the month in UTC, and the next number in this month.
  def next_version(tags, now:)
    utc_now = now.getutc
    month = "#{utc_now.year}.#{utc_now.month}"
    numbers_of_month = tags.grep(VERSION_PATTERN).select { |tag| tag.start_with?("#{month}.") }.map { |tag| version_key(tag).last }
    "#{month}.#{(numbers_of_month.max || 0) + 1}"
  end

  # True if a commit is not a release commit.
  def commits_to_release?(subjects)
    subjects.any? { |subject| !subject.start_with?(RELEASE_COMMIT_PREFIX) }
  end

  # The changelog with a blank line before each title of a release: git-cliff puts no blank line
  # between 2 releases.
  def add_blank_lines(changelog)
    lines = []
    previous_line = ""
    changelog.each_line(chomp: true) do |line|
      lines << "" if line.start_with?("## ") && !previous_line.empty?
      lines << line
      previous_line = line
    end
    "#{lines.join("\n")}\n"
  end

  # The number of the open release pull request, or an empty text. A pull request from a fork can
  # also have a branch named release: the script never edits it.
  def open_pull_request_number(run:)
    run.call([
      "gh", "pr", "list", "--head", RELEASE_BRANCH, "--base", "main", "--state", "open",
      "--json", "number,isCrossRepository", "--jq", "map(select(.isCrossRepository | not)) | .[0].number // empty"
    ])
  end

  # True if the branch release already releases this version, and its pull request is open: the
  # branch is then main and one release commit of this version. A new push would only change the
  # date of the changelog, and start all the checks again. If the pull request is not open (an
  # error of gh pr create, or a person closed it), the script opens it again.
  def up_to_date?(version, run:)
    release_parent = run.call([ "git", "rev-parse", "origin/#{RELEASE_BRANCH}^" ])
    head = run.call([ "git", "rev-parse", "HEAD" ])
    release_version = run.call([ "git", "show", "origin/#{RELEASE_BRANCH}:VERSION" ])
    return false unless release_parent == head && release_version.strip == version

    !open_pull_request_number(run: run).empty?
  rescue Actions::CommandError
    false
  end

  # Writes all of CHANGELOG.md again, from the release tags, with the configuration of git-cliff at
  # the path config, and the commits of range (all the commits if range is empty). The commits after
  # the last release go into the section of version. A manual change of the file does not stay.
  def write_changelog(version, config:, range:, run:)
    run.call(Cliff.command(config, *range, "--tag", version, "--output", "CHANGELOG.md"))
    File.write("CHANGELOG.md", add_blank_lines(File.read("CHANGELOG.md")))
  end

  # Commits VERSION and CHANGELOG.md, then pushes the branch release.
  def push_release_branch(version, run:)
    # The noreply address with the ID of the bot user: GitHub shows the avatar of the App.
    app_slug = Actions.read_environment("APP_SLUG")
    bot = "#{app_slug}[bot]"
    bot_id = run.call([ "gh", "api", "users/#{app_slug}%5Bbot%5D", "--jq", ".id" ])
    run.call([ "git", "config", "user.name", bot ])
    run.call([ "git", "config", "user.email", "#{bot_id}+#{bot}@users.noreply.github.com" ])
    run.call([ "git", "checkout", "--quiet", "-B", RELEASE_BRANCH ])
    run.call([ "git", "add", "VERSION", "CHANGELOG.md" ])
    run.call([ "git", "commit", "--quiet", "-m", "#{RELEASE_COMMIT_PREFIX}#{version}" ])
    # The branch release belongs to this script: each run writes it again from main.
    run.call([ "git", "push", "--quiet", "--force", "origin", RELEASE_BRANCH ])
  end

  # The body of the release pull request: the help, then the notes. If the body is too long for
  # GitHub, the notes become a link to CHANGELOG.md of the branch release.
  def pull_request_body(version, notes, repository:)
    help = format(PULL_REQUEST_HELP, version: version)
    body = "#{help}\n\n#{notes}\n"
    return body if body.bytesize <= PULL_REQUEST_BODY_LIMIT

    say("the body has #{body.bytesize} bytes, more than #{PULL_REQUEST_BODY_LIMIT}: the pull request gives a link to CHANGELOG.md")
    changelog_url = "https://github.com/#{repository}/blob/#{RELEASE_BRANCH}/CHANGELOG.md"
    "#{help}\n\nThe notes are too long for the pull request: read [CHANGELOG.md](#{changelog_url}) of the branch #{RELEASE_BRANCH}.\n"
  end

  # Opens the release pull request, or updates the open one.
  def open_or_update_pull_request(version, notes, repository:, run:)
    title = "#{RELEASE_COMMIT_PREFIX}#{version}"
    body = pull_request_body(version, notes, repository: repository)
    number = open_pull_request_number(run: run)
    if number.empty?
      run.call([ "gh", "pr", "create", "--base", "main", "--head", RELEASE_BRANCH, "--title", title, "--body", body ])
    else
      run.call([ "gh", "pr", "edit", number, "--title", title, "--body", body ])
    end
  end

  def main
    run = Actions.runner
    current = File.read("VERSION").strip
    tags = run.call([ "git", "tag", "--list" ]).lines(chomp: true)
    # The merge of the release pull request: the workflow release publishes this version now.
    if current != UNRELEASED_VERSION && !tags.include?(current)
      say("the release #{current} has no tag yet: the workflow release publishes it. If the release failed, read #{RECOVERY_HELP}")
      return 0
    end

    after_sha = Cliff.first_release_after_sha_from_environment
    check_first_release_after_sha(after_sha, tags, run: run) unless after_sha.empty?
    # All of CHANGELOG.md starts after after_sha. The commits of a release come after the previous
    # release tag: after_sha changes only the first release.
    changelog_range = Cliff.range_after(after_sha, "HEAD")
    last = last_release(tags)
    last_name = last.nil? ? "(none)" : last
    commit_range = last.nil? ? changelog_range : [ "#{last}..HEAD" ]
    subjects = run.call([ "git", "log", "--format=%s", *commit_range ]).lines(chomp: true)
    unless commits_to_release?(subjects)
      say("no commit after the release #{last_name}: no release pull request")
      return 0
    end

    version = next_version(tags, now: Time.now)
    config = Cliff.config_from_environment
    notes = run.call(Cliff.command(config, *commit_range, "--tag", version, "--unreleased", "--strip", "all"))
    if up_to_date?(version, run: run)
      say("the pull request of #{version} is up to date")
      return 0
    end
    if ENV["RELEASE_PR_DRY_RUN"] == "1"
      say("the next release is #{version}, after #{last_name}")
      Actions.log(notes)
      return 0
    end

    File.write("VERSION", "#{version}\n")
    write_changelog(version, config: config, range: changelog_range, run: run)

    push_release_branch(version, run: run)
    open_or_update_pull_request(version, notes, repository: Actions.read_environment("REPOSITORY"), run: run)
    say("the pull request releases #{version}")
    0
  end
end

exit ReleasePr.main if $PROGRAM_NAME == __FILE__
