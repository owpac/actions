require "fileutils"
require "tmpdir"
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
    # A test can replace this response: the runner keeps the last response of a prefix.
    @runner.respond([ "git", "show", "a1b2c3:CHANGELOG.md" ], CHANGELOG)
  end

  def test_notes_give_the_section_of_the_version_and_the_image
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.2", image: IMAGE, repository: REPOSITORY)

    assert_equal "### Features\n\n- add the menu\n\nDocker image: `ghcr.io/owpac/example:2026.11.2` (linux/amd64, linux/arm64)", notes
  end

  # The title of the template: "v" before the version.
  def test_notes_read_the_title_with_a_v
    changelog = "## [v2026.11.10](https://example.com/2026.11.10)\n\n- b\n\n## [v2026.11.1](https://example.com/2026.11.1)\n\n- a\n"

    assert_equal "- a", PublishRelease.section_of_version(changelog, "2026.11.1")
    assert_equal "- b", PublishRelease.section_of_version(changelog, "2026.11.10")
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

  # The notes of a changelog with a section of the version of size bytes, and no image.
  def notes_of_a_section_of(section)
    notes = nil
    @output = standard_output { notes = PublishRelease.release_notes("## [2026.11.1]\n\n#{section}", version: "2026.11.1", image: "", repository: REPOSITORY) }
    notes
  end

  def test_notes_at_the_limit_stay
    section = "a" * PublishRelease::RELEASE_BODY_LIMIT

    assert_equal section, notes_of_a_section_of(section)
  end

  # GitHub refuses the body of a release with more than 125000 characters. The limit counts the
  # bytes: "é" has 2 bytes.
  def test_notes_over_the_limit_give_a_link_to_the_changelog
    section = "#{"a" * (PublishRelease::RELEASE_BODY_LIMIT - 1)}é"

    assert_equal "The notes are too long for a GitHub release: read the section 2026.11.1 of " \
                 "[CHANGELOG.md](https://github.com/owpac/example/blob/2026.11.1/CHANGELOG.md).", notes_of_a_section_of(section)
    assert_includes @output, "::warning::The notes of 2026.11.1 have #{PublishRelease::RELEASE_BODY_LIMIT + 1} bytes"
  end

  def test_link_of_notes_that_are_too_long_keeps_the_image
    changelog = "## [2026.11.1]\n\n#{"a" * PublishRelease::RELEASE_BODY_LIMIT}"
    notes = nil
    standard_output { notes = PublishRelease.release_notes(changelog, version: "2026.11.1", image: IMAGE, repository: REPOSITORY) }

    assert notes.start_with?("The notes are too long")
    assert notes.end_with?("\n\nDocker image: `ghcr.io/owpac/example:2026.11.1` (linux/amd64, linux/arm64)")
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

  # The message of GitHub of 2026-12-04, when a commit on main after the release commit changes a
  # workflow file.
  WORKFLOWS_REFUSAL = <<~TEXT
    To https://github.com/owpac/example
     ! [remote rejected] 2026.11.2 -> 2026.11.2 (refusing to allow a GitHub App to create or update workflow `.github/workflows/release.yml` without `workflows` permission)
    error: failed to push some refs to 'https://github.com/owpac/example'
  TEXT

  def test_tag_refused_for_the_permission_workflows_gives_the_recovery
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail([ "git", "push" ], WORKFLOWS_REFUSAL)

    output = standard_output do
      assert_raises(Actions::CommandError) { PublishRelease.tag_commit("2026.11.2", "a1b2c3", run: @runner) }
    end

    assert_includes output, "::error::GitHub refused the tag 2026.11.2: a commit on main after the release commit"
    assert_includes output, "git push origin a1b2c3:refs/tags/2026.11.2. Then run the failed jobs again."
    assert_includes output, "give release-app-client-id and the secret RELEASE_APP_PRIVATE_KEY"
    refute_includes output, "Tagged 2026.11.2."
  end

  def test_other_error_of_the_tag_push_stops_with_no_recovery
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail([ "git", "push" ], "fatal: unable to access 'https://github.com/owpac/example/': Could not resolve host")

    output = standard_output do
      assert_raises(Actions::CommandError) { PublishRelease.tag_commit("2026.11.2", "a1b2c3", run: @runner) }
    end

    refute_includes output, "::error::"
  end

  def test_tag_refused_for_the_permission_workflows_stops_the_release
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail([ "git", "push" ], WORKFLOWS_REFUSAL)
    @runner.respond(TAG_LIST, "2026.11.1")

    standard_output do
      assert_raises(Actions::CommandError) do
        PublishRelease.release(version: "2026.11.2", commit: "a1b2c3", image: IMAGE, repository: REPOSITORY,
                               after_sha: "", config: CONFIG, run: @runner)
      end
    end

    assert_empty @runner.calls_with([ "gh", "release" ])
  end

  VIEW_DRAFT = [ "gh", "release", "view", "2026.11.2", "--json", "isDraft", "--jq", ".isDraft" ].freeze
  CREATE_DRAFT = [ "gh", "release", "create", "2026.11.2", "--draft", "--verify-tag", "--title", "2026.11.2", "--notes", "notes" ].freeze
  PATHS = [ "/candidate/files/app.bin", "/candidate/files/SHA256SUMS" ].freeze
  UPLOAD = [ "gh", "release", "upload", "2026.11.2", *PATHS, "--clobber" ].freeze
  PUBLISH_DRAFT = [ "gh", "release", "edit", "2026.11.2", "--draft=false" ].freeze

  # Publishes the release 2026.11.2 with the notes "notes" and the files of paths.
  def publish(paths: [])
    standard_output { PublishRelease.publish("2026.11.2", "notes", run: @runner, paths: paths) }
  end

  # Each release has the same path: a draft, then the publication. A release with no files has no
  # upload.
  def test_new_release_starts_as_a_draft_then_is_published
    @runner.fail(VIEW_DRAFT, "release not found")

    publish

    assert_equal [ VIEW_DRAFT, CREATE_DRAFT, PUBLISH_DRAFT ], @runner.calls
  end

  def test_new_release_with_files_gets_the_files_before_the_publication
    @runner.fail(VIEW_DRAFT, "release not found")

    publish(paths: PATHS)

    assert_equal [ VIEW_DRAFT, CREATE_DRAFT, UPLOAD, PUBLISH_DRAFT ], @runner.calls
  end

  # A draft of an earlier run keeps its notes.
  def test_draft_of_an_earlier_run_is_published
    @runner.respond(VIEW_DRAFT, "true")

    publish

    assert_equal [ VIEW_DRAFT, PUBLISH_DRAFT ], @runner.calls
  end

  def test_draft_of_an_earlier_run_gets_the_files_then_the_publication
    @runner.respond(VIEW_DRAFT, "true")

    publish(paths: PATHS)

    assert_equal [ VIEW_DRAFT, UPLOAD, PUBLISH_DRAFT ], @runner.calls
  end

  def test_published_release_stays
    @runner.respond(VIEW_DRAFT, "false")

    publish(paths: PATHS)

    assert_equal [ VIEW_DRAFT ], @runner.calls
  end

  # Only "release not found" gives a new release.
  def test_error_of_the_api_stops_the_release
    @runner.fail(VIEW_DRAFT, "HTTP 502: Bad Gateway")

    assert_raises(Actions::CommandError) { publish }
    assert_equal [ VIEW_DRAFT ], @runner.calls
  end

  CONFIG = "/tmp/cliff.toml"
  # The commits between the previous release tag and the tag of the version.
  GIT_CLIFF = [ "git", "cliff", "--config", CONFIG, "2026.11.1..2026.11.2", "--strip", "all" ]
  AFTER_SHA = "0123456789abcdef0123456789abcdef01234567"
  CHANGELOG_OF_THE_COMMIT = [ "git", "show", "a1b2c3:CHANGELOG.md" ]
  TAG_LIST = [ "git", "tag", "--list" ]

  # Releases 2026.11.2: a new tag, then a new GitHub release. Returns the notes of the release: the
  # last argument of gh release create.
  def release(after_sha: "", tags: "2026.11.1\n2026.11.2")
    @runner.fail([ "git", "rev-parse" ])
    @runner.fail(VIEW_DRAFT, "release not found")
    @runner.respond(TAG_LIST, tags)
    @output = standard_output do
      PublishRelease.release(version: "2026.11.2", commit: "a1b2c3", image: IMAGE, repository: REPOSITORY, after_sha: after_sha, config: CONFIG, run: @runner)
    end
    @runner.calls_with([ "gh", "release", "create" ]).first.last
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

    notes = release

    assert notes.start_with?("Release 2026.11.2.\n\nDocker image:")
    assert_includes @output, "::warning::The release commit has no CHANGELOG.md"
  end

  def test_notes_with_git_cliff_do_not_read_the_changelog
    @runner.respond(GIT_CLIFF, "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n### Features\n\n- add the menu")

    release

    refute_includes @runner.calls, CHANGELOG_OF_THE_COMMIT
  end

  # The first release with the input first-release-after-sha: the commits after this commit.
  def test_first_release_after_sha_gives_the_range_up_to_the_version
    range_command = [ "git", "cliff", "--config", CONFIG, "#{AFTER_SHA}..2026.11.2", "--strip", "all" ]
    @runner.respond(range_command, "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n- b")

    notes = release(after_sha: AFTER_SHA, tags: "2026.11.2")

    assert_includes @runner.calls, range_command
    assert notes.start_with?("- b\n\nDocker image:")
  end

  # The first release with no input: all the commits of the history.
  def test_first_release_gives_no_range
    @runner.respond([ "git", "cliff", "--config", CONFIG, "--strip" ], "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n- b\n- a")

    notes = release(tags: "2026.11.2")

    assert notes.start_with?("- b\n- a\n\nDocker image:")
  end

  # The tag never gets a version that is not YYYY.M.N.
  def test_version_that_is_not_calver_stops_before_the_tag
    @runner.fail([ "git", "rev-parse" ])
    @runner.respond(TAG_LIST, "2026.11.1")

    error = assert_raises(ArgumentError) do
      PublishRelease.release(version: "1.0.0", commit: "a1b2c3", image: IMAGE, repository: REPOSITORY, after_sha: "", config: CONFIG, run: @runner)
    end
    assert_includes error.message, "Not a version YYYY.M.N"
    assert_empty @runner.calls_with([ "git", "push" ])
  end

  # A new run of an older release: the range ends at its tag, not at the newest tag.
  def test_new_run_of_an_older_release_gives_its_own_range
    release(tags: "2026.11.3\n2026.11.1\n2026.11.2")

    assert_includes @runner.calls, GIT_CLIFF
  end

  def test_git_cliff_with_no_section_of_the_version_gives_the_section_of_the_changelog
    @runner.respond(GIT_CLIFF, "## [2026.11.1](https://example.com/2026.11.1) - 2026-11-21\n\n### Bug fixes\n\n- correct the list")

    notes = release

    assert notes.start_with?("### Features\n\n- add the menu\n\n")
    assert_includes @output, "::warning::git-cliff gave no section for 2026.11.2"
  end

  FILES = [
    CheckFiles::ManifestEntry.new(name: "app.bin", sha256: "1" * 64),
    CheckFiles::ManifestEntry.new(name: "SHA256SUMS", sha256: "2" * 64)
  ].freeze

  def test_notes_of_a_release_with_files_give_their_sha256
    notes = PublishRelease.release_notes(CHANGELOG, version: "2026.11.2", image: "", repository: REPOSITORY, files: FILES)

    assert_equal "### Features\n\n- add the menu\n\nFiles:\n\n- `app.bin`: SHA-256 `#{"1" * 64}`\n- `SHA256SUMS`: SHA-256 `#{"2" * 64}`", notes
  end

  def test_release_reads_the_files_of_the_manifest_of_the_candidate
    Dir.mktmpdir do |candidate|
      FileUtils.mkdir_p(File.join(candidate, "files"))
      File.write(File.join(candidate, "manifest.sha256"), "#{"1" * 64}  app.bin\n")
      @runner.fail([ "git", "rev-parse" ])
      @runner.fail(VIEW_DRAFT, "release not found")
      @runner.respond(TAG_LIST, "2026.11.1\n2026.11.2")
      @runner.respond(GIT_CLIFF, "## [2026.11.2](https://example.com/2026.11.2) - 2026-11-23\n\n- add the menu")
      standard_output do
        PublishRelease.release(
          version: "2026.11.2", commit: "a1b2c3", image: "", repository: REPOSITORY, after_sha: "", config: CONFIG, run: @runner,
          files_directory: candidate
        )
      end

      assert_equal [ "gh", "release", "upload", "2026.11.2", File.join(candidate, "files", "app.bin"), "--clobber" ], @runner.calls_with([ "gh", "release", "upload" ]).first
      assert_includes @runner.calls_with([ "gh", "release", "create" ]).first.last, "- `app.bin`: SHA-256 `#{"1" * 64}`"
    end
  end
end
