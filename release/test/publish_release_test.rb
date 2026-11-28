require_relative "test_helper"
require_relative "../scripts/publish_release"

class PublishReleaseTest < Minitest::Test
  include CaptureOutput

  CHANGELOG = <<~MARKDOWN
    # Changelog

    The changes of each release of Example.

    ## [2026.11.2](https://example.com/2026.11.2) - 2026-11-22

    ### Features

    - add the menu

    ## [2026.11.1](https://example.com/2026.11.1) - 2026-11-21

    ### Bug fixes

    - correct the list
  MARKDOWN
  IMAGE = "ghcr.io/owpac/example"
  REPOSITORY = "owpac/example"

  def setup
    @runner = FakeRunner.new
  end

  def test_notes_give_the_section_of_the_version_and_the_image
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.2", image: IMAGE, repository: REPOSITORY)

    assert_equal "### Features\n\n- add the menu\n\nDocker image: `ghcr.io/owpac/example:2026.11.2` (linux/amd64, linux/arm64)", notes
  end

  def test_notes_of_the_last_section_stop_at_the_end
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.1", image: IMAGE, repository: REPOSITORY)

    assert notes.start_with?("### Bug fixes\n\n- correct the list\n\n")
  end

  def test_notes_of_a_release_with_no_image_give_only_the_section
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.2", image: "", repository: REPOSITORY)

    assert_equal "### Features\n\n- add the menu", notes
  end

  def test_notes_of_a_version_with_no_section
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.9", image: IMAGE, repository: REPOSITORY)

    assert notes.start_with?("Release 2026.11.9.\n\n")
  end

  # GitHub refuses the body of a release with more than 125000 characters.
  def test_notes_that_are_too_long_give_a_link_to_the_changelog
    changelog = "## [2026.11.1](https://example.com/2026.11.1) - 2026-11-21\n\n### Features\n\n#{"- add a page\n" * 10_000}"
    notes = nil
    output = standard_output { notes = PublishRelease.release_notes(changelog, version: "2026.11.1", image: IMAGE, repository: REPOSITORY) }

    assert_equal "The notes are too long for a GitHub release: read the section 2026.11.1 of " \
                 "[CHANGELOG.md](https://github.com/owpac/example/blob/2026.11.1/CHANGELOG.md).\n\n" \
                 "Docker image: `ghcr.io/owpac/example:2026.11.1` (linux/amd64, linux/arm64)", notes
    assert_includes output, "::warning::The notes of 2026.11.1 have"
  end

  # The limit counts the bytes: a character with 2 bytes counts 2 times.
  def test_notes_at_the_limit_stay
    section = "a" * (PublishRelease::RELEASE_BODY_LIMIT - 1)
    changelog = "## [2026.11.1]\n\n#{section}é"

    notes = nil
    standard_output { notes = PublishRelease.release_notes(changelog, version: "2026.11.1", image: "", repository: REPOSITORY) }

    assert_equal PublishRelease::RELEASE_BODY_LIMIT + 1, "#{section}é".bytesize
    assert notes.start_with?("The notes are too long")
    assert_equal section, PublishRelease.release_notes("## [2026.11.1]\n\n#{section}", version: "2026.11.1", image: "", repository: REPOSITORY)
  end

  def test_new_tag_is_pushed
    @runner.fail([ "git", "rev-parse" ])

    standard_output { PublishRelease.tag_commit("2026.11.2", "a1b2c3", run: @runner) }

    assert_equal [ [ "git", "tag", "2026.11.2", "a1b2c3" ], [ "git", "push", "origin", "refs/tags/2026.11.2" ] ], @runner.calls.last(2)
  end

  def test_existing_tag_is_kept
    standard_output { PublishRelease.tag_commit("2026.11.2", "a1b2c3", run: @runner) }

    assert_equal [ [ "git", "rev-parse", "-q", "--verify", "refs/tags/2026.11.2" ] ], @runner.calls
  end

  def test_existing_release_is_kept
    standard_output { PublishRelease.publish("2026.11.2", "notes", run: @runner) }

    assert_equal [ [ "gh", "release", "view", "2026.11.2" ] ], @runner.calls
  end

  def test_new_release_is_published
    @runner.fail([ "gh", "release", "view" ], "release not found")

    standard_output { PublishRelease.publish("2026.11.2", "notes", run: @runner) }

    assert_equal [ "gh", "release", "create", "2026.11.2", "--verify-tag", "--title", "2026.11.2", "--notes", "notes" ], @runner.calls.last
  end

  CONFIG = "/tmp/cliff.toml"
  GIT_CLIFF = [ "git", "cliff", "--config", CONFIG, "--latest", "--strip", "all" ]
  AFTER_SHA = "0123456789abcdef0123456789abcdef01234567"
  CHANGELOG_OF_THE_COMMIT = [ "git", "show", "a1b2c3:CHANGELOG.md" ]

  def release(after_sha: "")
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail([ "gh", "release", "view" ], "release not found")
    @runner.respond(CHANGELOG_OF_THE_COMMIT, CHANGELOG)
    @output = standard_output do
      PublishRelease.release(version: "2026.11.2", commit: "a1b2c3", image: IMAGE, repository: REPOSITORY, after_sha: after_sha, config: CONFIG, run: @runner)
    end
    @runner.calls.last.last
  end

  def test_notes_come_from_git_cliff_after_the_tag
    # A commit that came to main after the last update of the release pull request.
    @runner.respond(GIT_CLIFF, "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n### Features\n\n- add the menu\n- add the late page")

    notes = release

    assert_includes notes, "- add the menu\n- add the late page\n\nDocker image:"
    tag_push = @runner.calls.index([ "git", "push", "origin", "refs/tags/2026.11.2" ])
    assert_operator tag_push, :<, @runner.calls.index(GIT_CLIFF)
  end

  # The checkout of the job publish can be a newer commit of main: the notes use CHANGELOG.md of
  # the release commit.
  def test_failed_git_cliff_gives_the_section_of_the_changelog_of_the_release_commit
    @runner.fail(GIT_CLIFF, "git-cliff: command not found")

    notes = release

    assert notes.start_with?("### Features\n\n- add the menu\n\n")
    assert_includes @output, "::warning::git-cliff did not write the changes of the release"
    assert_includes @runner.calls, CHANGELOG_OF_THE_COMMIT
  end

  # The tag is already pushed: the release must complete, also with no notes.
  def test_release_commit_with_no_changelog_gives_the_default_notes
    @runner.fail(GIT_CLIFF, "git-cliff: command not found")
    @runner.fail(CHANGELOG_OF_THE_COMMIT, "fatal: path 'CHANGELOG.md' does not exist in 'a1b2c3'")
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail([ "gh", "release", "view" ], "release not found")
    output = standard_output do
      PublishRelease.release(version: "2026.11.2", commit: "a1b2c3", image: IMAGE, repository: REPOSITORY, after_sha: "", config: CONFIG, run: @runner)
    end

    assert @runner.calls.last.last.start_with?("Release 2026.11.2.\n\nDocker image:")
    assert_includes output, "::warning::The release commit has no CHANGELOG.md"
  end

  def test_notes_with_git_cliff_do_not_read_the_changelog
    @runner.respond(GIT_CLIFF, "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n### Features\n\n- add the menu")

    release

    refute_includes @runner.calls, CHANGELOG_OF_THE_COMMIT
  end

  # --latest replaces a range: with the input first-release-after-sha, git-cliff gets the range up
  # to the tag of the version.
  def test_first_release_after_sha_gives_the_range_up_to_the_version
    range_command = [ "git", "cliff", "--config", CONFIG, "#{AFTER_SHA}..2026.11.2", "--strip", "all" ]
    @runner.respond(range_command, "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n- b\n\n## [2026.11.1](https://example.com/2026.11.1) - 2026-11-21\n\n- a")

    notes = release(after_sha: AFTER_SHA)

    assert_includes @runner.calls, range_command
    assert notes.start_with?("- b\n\nDocker image:")
  end

  def test_git_cliff_with_no_section_of_the_version_gives_the_section_of_the_changelog
    @runner.respond(GIT_CLIFF, "## [2026.11.1](https://example.com/2026.11.1) - 2026-11-21\n\n### Bug fixes\n\n- correct the list")

    notes = release

    assert notes.start_with?("### Features\n\n- add the menu\n\n")
    assert_includes @output, "::warning::git-cliff gave no section for 2026.11.2"
  end
end
