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

  def setup
    @runner = FakeRunner.new
  end

  def test_notes_give_the_section_of_the_version_and_the_image
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.2", image: IMAGE)

    assert_equal "### Features\n\n- add the menu\n\nDocker image: `ghcr.io/owpac/example:2026.11.2` (linux/amd64, linux/arm64)", notes
  end

  def test_notes_of_the_last_section_stop_at_the_end
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.1", image: IMAGE)

    assert notes.start_with?("### Bug fixes\n\n- correct the list\n\n")
  end

  def test_notes_of_a_release_with_no_image_give_only_the_section
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.2", image: "")

    assert_equal "### Features\n\n- add the menu", notes
  end

  def test_notes_of_a_version_with_no_section
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.9", image: IMAGE)

    assert notes.start_with?("Release 2026.11.9.\n\n")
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

  def release
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail([ "gh", "release", "view" ], "release not found")
    @output = standard_output do
      PublishRelease.release(version: "2026.11.2", commit: "a1b2c3", image: IMAGE, changelog: CHANGELOG, config: CONFIG, run: @runner)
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

  def test_failed_git_cliff_gives_the_section_of_the_changelog
    @runner.fail(GIT_CLIFF, "git-cliff: command not found")

    notes = release

    assert notes.start_with?("### Features\n\n- add the menu\n\n")
    assert_includes @output, "::warning::git-cliff did not write the changes of the release"
  end

  def test_git_cliff_with_no_section_of_the_version_gives_the_section_of_the_changelog
    @runner.respond(GIT_CLIFF, "## [2026.11.1](https://example.com/2026.11.1) - 2026-11-21\n\n### Bug fixes\n\n- correct the list")

    notes = release

    assert notes.start_with?("### Features\n\n- add the menu\n\n")
    assert_includes @output, "::warning::git-cliff gave no section for 2026.11.2"
  end
end
