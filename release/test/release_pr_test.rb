require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/release_pr"

class ReleasePrTest < Minitest::Test
  NOVEMBER = Time.utc(2026, 11, 22, 12, 0)

  def test_last_release_sorts_the_numbers
    assert_equal "2026.11.10", ReleasePr.last_release([ "2026.11.9", "2026.11.10", "v1.0.0", "2026.10.30" ])
  end

  def test_no_last_release_with_no_version_tag
    assert_nil ReleasePr.last_release([ "v1.0.0", "test" ])
  end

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

  def test_changelog_is_written_again_from_all_the_tags
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        calls = []
        # git-cliff writes the whole file: the section of 2026.11.2 gets a commit that came late.
        run = lambda do |command|
          calls << command
          File.write("CHANGELOG.md", "# Changelog\n## [2026.11.2]\n- a\n- late commit\n## [2026.11.1]\n- b")
          ""
        end

        ReleasePr.write_changelog("2026.11.3", config: "/tmp/cliff.toml", run: run)

        assert_equal [ [ "git", "cliff", "--config", "/tmp/cliff.toml", "--tag", "2026.11.3", "--output", "CHANGELOG.md" ] ], calls
        assert_equal "# Changelog\n\n## [2026.11.2]\n- a\n- late commit\n\n## [2026.11.1]\n- b\n", File.read("CHANGELOG.md")
      end
    end
  end
end
