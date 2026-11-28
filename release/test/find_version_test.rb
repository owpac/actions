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
