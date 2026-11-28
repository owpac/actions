require_relative "test_helper"
require_relative "../scripts/find_version"

class FindVersionTest < Minitest::Test
  include CaptureOutput

  REPOSITORY = "owpac/example"
  RELEASE_COMMIT = "a1b2c3"
  TAG_COMMAND = [ "git", "rev-parse", "-q", "--verify" ]
  RELEASE_COMMAND = [ "gh", "api", "repos/#{REPOSITORY}/releases/tags/2026.11.2" ]

  def setup
    @runner = FakeRunner.new
  end

  def find_mode(version = "2026.11.2")
    standard_output { @mode = FindVersion.find_push_mode(version, RELEASE_COMMIT, repository: REPOSITORY, run: @runner) }
    @mode
  end

  def test_push_with_no_version_releases_nothing
    assert_equal "none", find_mode("0.0.0")
  end

  def test_push_of_a_version_with_no_tag_releases_it
    @runner.fail(TAG_COMMAND)

    assert_equal "release", find_mode
  end

  def test_push_with_a_tag_on_another_commit_releases_nothing
    @runner.respond(TAG_COMMAND, "f0e1d2")

    assert_equal "none", find_mode
  end

  def test_push_after_a_complete_release_releases_nothing
    @runner.respond(TAG_COMMAND, RELEASE_COMMIT)
    @runner.respond(RELEASE_COMMAND, "")

    assert_equal "none", find_mode
  end

  def test_push_after_a_tag_with_no_github_release_finishes_it
    @runner.respond(TAG_COMMAND, RELEASE_COMMIT)
    @runner.fail(RELEASE_COMMAND, "gh: Not Found (HTTP 404)")

    assert_equal "release", find_mode
  end

  def test_push_stops_on_an_error_of_the_api
    @runner.respond(TAG_COMMAND, RELEASE_COMMIT)
    @runner.fail(RELEASE_COMMAND, "gh: Bad credentials (HTTP 401)")

    error = assert_raises(Actions::CommandError) { find_mode }
    assert_includes error.message, "HTTP 401"
  end

  def test_pull_request_of_the_release_branch_pushes_a_candidate
    assert_equal "candidate", FindVersion.find_pull_request_mode("release", REPOSITORY, repository: REPOSITORY)
  end

  def test_pull_request_of_another_branch_only_checks
    assert_equal "check", FindVersion.find_pull_request_mode("feat/menu", REPOSITORY, repository: REPOSITORY)
  end

  def test_pull_request_of_a_fork_only_checks
    assert_equal "check", FindVersion.find_pull_request_mode("release", "someone/example", repository: REPOSITORY)
  end

  def test_globs_match_as_the_filter_paths_of_github
    expected_matches = {
      [ "Dockerfile", "Dockerfile" ] => true,
      [ "Dockerfile", "docker/Dockerfile" ] => false,
      [ "vendor/**", "vendor/gems/a/b.rb" ] => true,
      [ "vendor/**", "vendors/a.rb" ] => false,
      [ "db/*_schema.rb", "db/queue_schema.rb" ] => true,
      [ "db/*_schema.rb", "db/schema.rb" ] => false,
      [ "db/*_schema.rb", "db/old/queue_schema.rb" ] => false,
      [ ".github/workflows/release*.yml", ".github/workflows/release-pr.yml" ] => true,
      [ ".github/workflows/release*.yml", ".github/workflows/ci.yml" ] => false,
      [ "docs/**/*.md", "docs/a.md" ] => true,
      [ "docs/**/*.md", "docs/a/b/c.md" ] => true,
      [ "config/?.yml", "config/a.yml" ] => true,
      [ "config/?.yml", "config/ab.yml" ] => false,
      [ "a.b", "axb" ] => false
    }

    expected_matches.each do |(glob, file), expected|
      assert_equal expected, FindVersion.glob_pattern(glob).match?(file), "#{glob} and #{file}"
    end
  end

  def test_globs_of_the_input_ignore_the_empty_lines_and_the_comments
    assert_equal [ "app/assets/**", "lib/tasks/*.rake" ], FindVersion.parse_globs("  app/assets/**\n\n# the tasks\nlib/tasks/*.rake\n")
  end

  def test_glob_with_a_negation_gives_a_warning
    output = standard_output { FindVersion.parse_globs("!docs/**\nconfig/[ab].yml") }

    assert_includes output, %(::warning::The glob "!docs/**")
    assert_includes output, %(::warning::The glob "config/[ab].yml")
  end

  def test_kind_of_each_event
    expected_kinds = {
      [ "push", "refs/heads/main" ] => :main_push,
      [ "push", "refs/heads/feature" ] => :other,
      [ "push", "refs/tags/2026.11.1" ] => :other,
      [ "pull_request", "refs/pull/7/merge" ] => :pull_request,
      [ "workflow_dispatch", "refs/heads/main" ] => :other
    }

    expected_kinds.each do |(event, ref), kind|
      assert_equal kind, FindVersion.event_kind(event, ref), "#{event} #{ref}"
    end
  end

  def test_pull_request_that_changes_a_file_of_the_image_builds_it
    output = standard_output { @mode = FindVersion.filter_check([ "app/models/a.rb", "Gemfile.lock" ], FindVersion::IMAGE_FILES) }

    assert_equal "check", @mode
    assert_includes output, "Gemfile.lock"
  end

  def test_pull_request_that_changes_no_file_of_the_image_builds_nothing
    standard_output { @mode = FindVersion.filter_check([ "app/models/a.rb", "README.md" ], FindVersion::IMAGE_FILES) }

    assert_equal "none", @mode
  end

  def test_globs_of_the_input_add_files_of_the_image
    globs = FindVersion::IMAGE_FILES + FindVersion.parse_globs("app/assets/**")
    standard_output { @mode = FindVersion.filter_check([ "app/assets/a.css" ], globs) }

    assert_equal "check", @mode
  end

  def test_release_with_no_image_pushes_nothing
    assert_equal FindVersion::BuildTarget.new(package: "", push: false), FindVersion.find_build_target("release", image: "", candidate: "")
  end

  def test_build_target_of_each_mode
    expected_targets = {
      "release" => FindVersion::BuildTarget.new(package: "ghcr.io/owpac/example", push: true),
      "candidate" => FindVersion::BuildTarget.new(package: "ghcr.io/owpac/example-candidate", push: true),
      "check" => FindVersion::BuildTarget.new(package: "ghcr.io/owpac/example", push: false),
      "none" => FindVersion::BuildTarget.new(package: "ghcr.io/owpac/example", push: false)
    }

    expected_targets.each do |mode, expected_target|
      target = FindVersion.find_build_target(mode, image: "ghcr.io/owpac/example", candidate: "ghcr.io/owpac/example-candidate")
      assert_equal expected_target, target, "mode #{mode}"
    end
  end
end
