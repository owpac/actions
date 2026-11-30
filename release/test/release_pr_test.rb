require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/release_pr"

class ReleasePrTest < Minitest::Test
  include CaptureOutput

  NOVEMBER = Time.utc(2026, 11, 22, 12, 0)

  def test_next_version
    expected_versions = {
      [] => "2026.11.1",
      [ "2026.10.4" ] => "2026.11.1",
      [ "2026.11.1", "2026.11.2", "2026.1.7" ] => "2026.11.3",
      [ "2026.11.9", "2026.11.10" ] => "2026.11.11"
    }

    expected_versions.each do |tags, expected_version|
      assert_equal expected_version, ReleasePr.next_version(tags, now: NOVEMBER), "tags #{tags}"
    end
  end

  def test_next_version_uses_the_month_in_utc
    paris = Time.new(2026, 12, 1, 0, 30, 0, "+01:00")

    assert_equal "2026.11.1", ReleasePr.next_version([], now: paris)
  end

  def test_release_commits_are_not_commits_to_release
    refute ReleasePr.commits_to_release?([ "chore: release 2026.11.2", "chore: release 2026.11.1" ])
  end

  def test_other_commit_is_a_commit_to_release
    assert ReleasePr.commits_to_release?([ "chore: release 2026.11.2", "feat: add the menu" ])
  end

  def test_blank_line_before_each_title_of_a_release
    changelog = "# Changelog\n## [2026.11.2]\n- a\n## [2026.11.1]\n- b"

    assert_equal "# Changelog\n\n## [2026.11.2]\n- a\n\n## [2026.11.1]\n- b\n", ReleasePr.add_blank_lines(changelog)
  end

  # A runner with the branch release on the head of main, with the version 2026.11.2.
  def release_branch_runner(release_parent: "abc123", open_pull_request: "12")
    runner = FakeRunner.new
    runner.respond([ "git", "rev-parse", "origin/release^" ], release_parent)
    runner.respond([ "git", "rev-parse", "HEAD" ], "abc123")
    runner.respond([ "git", "show", "origin/release:VERSION" ], "2026.11.2\n")
    runner.respond([ "gh", "pr", "list" ], open_pull_request)
    runner
  end

  def test_branch_on_the_head_of_main_with_an_open_pull_request_is_up_to_date
    assert ReleasePr.up_to_date?("2026.11.2", run: release_branch_runner)
  end

  def test_pull_request_of_a_fork_is_not_the_release_pull_request
    runner = release_branch_runner
    ReleasePr.open_pull_request_number(run: runner)

    assert_equal "map(select(.isCrossRepository | not)) | .[0].number // empty", runner.calls.last.last
  end

  # The push passed, but gh pr create did not, or a person closed the pull request.
  def test_branch_with_no_open_pull_request_is_not_up_to_date
    refute ReleasePr.up_to_date?("2026.11.2", run: release_branch_runner(open_pull_request: ""))
  end

  def test_branch_on_an_older_main_is_not_up_to_date
    refute ReleasePr.up_to_date?("2026.11.2", run: release_branch_runner(release_parent: "old456"))
  end

  def test_branch_of_another_version_is_not_up_to_date
    refute ReleasePr.up_to_date?("2026.12.1", run: release_branch_runner)
  end

  def test_missing_branch_is_not_up_to_date
    runner = release_branch_runner
    runner.fail([ "git", "rev-parse", "origin/release^" ], "unknown revision")

    refute ReleasePr.up_to_date?("2026.11.2", run: runner)
  end

  # Runs write_changelog in a temporary folder. The fake git-cliff writes changelog. Returns the
  # calls and the file that the function writes.
  def write_changelog(version, range:, changelog:)
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        calls = []
        run = lambda do |command|
          calls << command
          File.write("CHANGELOG.md", changelog)
          ""
        end
        ReleasePr.write_changelog(version, config: "/tmp/cliff.toml", range: range, run: run)
        [ calls, File.read("CHANGELOG.md") ]
      end
    end
  end

  # git-cliff writes the whole file: the section of 2026.11.2 gets a commit that came late.
  def test_changelog_is_written_again_from_all_the_tags
    calls, changelog = write_changelog("2026.11.3", range: [], changelog: "# Changelog\n## [2026.11.2]\n- a\n- late commit\n## [2026.11.1]\n- b")

    assert_equal [ [ "git", "cliff", "--config", "/tmp/cliff.toml", "--tag", "2026.11.3", "--output", "CHANGELOG.md" ] ], calls
    assert_equal "# Changelog\n\n## [2026.11.2]\n- a\n- late commit\n\n## [2026.11.1]\n- b\n", changelog
  end

  # With the input first-release-after-sha, all of CHANGELOG.md starts after this commit.
  def test_changelog_with_a_range_gives_the_range_to_git_cliff
    calls, _changelog = write_changelog("2026.11.1", range: [ "#{AFTER_SHA}..HEAD" ], changelog: "# Changelog")

    assert_equal [ "git", "cliff", "--config", "/tmp/cliff.toml", "#{AFTER_SHA}..HEAD", "--tag", "2026.11.1", "--output", "CHANGELOG.md" ], calls.first
  end

  AFTER_SHA = "0123456789abcdef0123456789abcdef01234567"
  IS_ANCESTOR = [ "git", "merge-base", "--is-ancestor", AFTER_SHA ]

  def test_first_release_after_sha_must_be_before_the_first_release_tag
    runner = FakeRunner.new
    runner.respond([ "git", "rev-parse" ], "fedcba9876543210fedcba9876543210fedcba98")
    ReleasePr.check_first_release_after_sha(AFTER_SHA, [ "2026.11.10", "2026.11.9", "v1.0.0" ], run: runner)

    assert_equal [ IS_ANCESTOR + [ "2026.11.9" ], [ "git", "rev-parse", "2026.11.9^{commit}" ] ], runner.calls
  end

  def test_first_release_after_sha_with_no_tag_must_be_before_head
    runner = FakeRunner.new
    runner.respond([ "git", "rev-parse" ], "fedcba9876543210fedcba9876543210fedcba98")
    ReleasePr.check_first_release_after_sha(AFTER_SHA, [], run: runner)

    assert_equal IS_ANCESTOR + [ "HEAD" ], runner.calls.first
  end

  def test_first_release_after_sha_after_the_first_release_is_refused
    runner = FakeRunner.new
    runner.fail(IS_ANCESTOR, "")

    error = assert_raises(ArgumentError) { ReleasePr.check_first_release_after_sha(AFTER_SHA, [ "2026.11.1" ], run: runner) }
    assert_includes error.message, "is not before 2026.11.1"
  end

  # The range <commit of the tag>..HEAD has no commit of the first release: git-cliff drops it.
  def test_first_release_after_sha_on_the_first_release_is_refused
    runner = FakeRunner.new
    runner.respond([ "git", "rev-parse" ], AFTER_SHA.upcase)

    error = assert_raises(ArgumentError) { ReleasePr.check_first_release_after_sha(AFTER_SHA, [ "2026.11.1" ], run: runner) }
    assert_includes error.message, "is not before 2026.11.1"
  end

  def test_body_gives_the_help_and_the_notes
    body = ReleasePr.pull_request_body("2026.11.2", "### Features\n\n- add the menu", repository: "owpac/example")

    assert body.start_with?("Merge this pull request to release 2026.11.2.")
    assert body.end_with?("\n\n### Features\n\n- add the menu\n")
  end

  # Notes that make a body of size bytes: the help, 2 line breaks, the notes and 1 line break.
  def notes_for_a_body_of(size)
    help = format(ReleasePr::PULL_REQUEST_HELP, version: "2026.11.1")
    "a" * (size - help.bytesize - "\n\n\n".bytesize)
  end

  def test_body_at_the_limit_keeps_the_notes
    body = ReleasePr.pull_request_body("2026.11.1", notes_for_a_body_of(ReleasePr::PULL_REQUEST_BODY_LIMIT), repository: "owpac/example")

    assert_equal ReleasePr::PULL_REQUEST_BODY_LIMIT, body.bytesize
  end

  # GitHub refuses the body of a pull request with more than 65536 characters.
  def test_body_over_the_limit_gives_a_link_to_the_changelog
    notes = notes_for_a_body_of(ReleasePr::PULL_REQUEST_BODY_LIMIT + 1)
    body = nil
    output = standard_output { body = ReleasePr.pull_request_body("2026.11.1", notes, repository: "owpac/example") }

    assert body.start_with?("Merge this pull request to release 2026.11.1.")
    assert body.end_with?("\n\nThe notes are too long for the pull request: read " \
                          "[CHANGELOG.md](https://github.com/owpac/example/blob/release/CHANGELOG.md) of the branch release.\n")
    refute_includes body, notes
    assert_includes output, "the pull request gives a link to CHANGELOG.md"
  end

  def test_body_with_manual_test_tells_how_to_test_the_candidate
    body = ReleasePr.pull_request_body("2026.11.2", "- add the menu", repository: "owpac/example", manual_test: true)

    assert body.start_with?("This pull request releases 2026.11.2.")
    assert_includes body, "Then mark the pull request as ready for review."
    assert body.end_with?("\n\n- add the menu\n")
  end

  PR_LIST = [ "gh", "pr", "list", "--head", "release" ]
  PR_CREATE = [ "gh", "pr", "create" ]

  def test_new_pull_request_with_manual_test_is_a_draft
    runner = FakeRunner.new
    ReleasePr.open_or_update_pull_request("2026.11.2", "- add the menu", repository: "owpac/example", run: runner, manual_test: true)

    assert_equal "--draft", runner.calls_with(PR_CREATE).first.last
  end

  def test_new_pull_request_with_no_manual_test_is_not_a_draft
    runner = FakeRunner.new
    ReleasePr.open_or_update_pull_request("2026.11.2", "- add the menu", repository: "owpac/example", run: runner)

    refute_includes runner.calls_with(PR_CREATE).first, "--draft"
  end

  def test_open_pull_request_keeps_its_state
    runner = FakeRunner.new
    runner.respond(PR_LIST, "12")
    ReleasePr.open_or_update_pull_request("2026.11.2", "- add the menu", repository: "owpac/example", run: runner, manual_test: true)

    assert_empty runner.calls_with(PR_CREATE)
    refute_includes runner.calls_with([ "gh", "pr", "edit", "12" ]).first, "--draft"
  end

  def test_commit_adds_the_other_files_of_the_version
    runner = FakeRunner.new
    ENV["APP_SLUG"] = "example-releases"
    ReleasePr.push_release_branch("2026.11.2", [ "app/Cargo.toml", "app/Cargo.lock" ], run: runner)

    assert_equal [ "git", "add", "VERSION", "CHANGELOG.md", "app/Cargo.toml", "app/Cargo.lock" ], runner.calls_with([ "git", "add" ]).first
  ensure
    ENV.delete("APP_SLUG")
  end
end
