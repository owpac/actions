require "json"
require_relative "test_helper"
require_relative "../scripts/plan_build"

class PlanBuildTest < Minitest::Test
  include CaptureOutput

  REPOSITORY = "owpac/example"
  ARTIFACT = "release-files-2026.12.1-abc"
  HEAD_SHA = "a1b2c3"
  PULL = [ "gh", "api", "repos/#{REPOSITORY}/pulls/7", "--jq", ".head.sha" ].freeze
  ARTIFACTS = [ "gh", "api", "--paginate", "--slurp" ].freeze
  LS_TREE = [ "git", "ls-tree", "-r", "-z", "--full-tree", HEAD_SHA ].freeze
  TREE = [
    "100644 blob 1111\tVERSION",
    "100644 blob 2222\tREADME.md",
    "100644 blob 3333\t.github/actions/release-build/action.yml",
    "100755 blob 4444\tfirmware/src/main.rs",
    "100644 blob 5555\tdocs/guide.md"
  ].freeze
  GLOBS = FindVersion.build_globs(".github/actions/release-build", "firmware/**")
  INPUTS = { "files" => [ "app.bin" ], "builds" => [ "default" ], "checksums-file" => "", "build-action" => ".github/actions/release-build" }.freeze

  def setup
    @runner = FakeRunner.new
    @runner.respond([ "gh", "api", "repos/#{REPOSITORY}", "--jq", ".id" ], "101")
  end

  def test_files_are_the_lines_of_the_input
    assert_equal [ "app.bin", "app.bin.sha256" ], PlanBuild.parse_files("app.bin\n\n  app.bin.sha256\n", checksums_file: "")
  end

  def test_files_refuse_an_empty_list
    assert_raises(ArgumentError) { PlanBuild.parse_files("\n", checksums_file: "") }
  end

  def test_files_refuse_a_folder
    error = assert_raises(ArgumentError) { PlanBuild.parse_files("build/app.bin", checksums_file: "") }

    assert_includes error.message, "no folder"
  end

  def test_files_refuse_a_name_2_times
    error = assert_raises(ArgumentError) { PlanBuild.parse_files("app.bin\napp.bin", checksums_file: "") }

    assert_includes error.message, "more than one time"
  end

  def test_checksums_file_must_not_be_in_the_files
    assert_raises(ArgumentError) { PlanBuild.parse_files("app.bin\nSHA256SUMS", checksums_file: "SHA256SUMS") }
  end

  def test_no_builds_give_one_build_on_the_runner_of_the_scripts
    assert_equal [ PlanBuild::Build.new(name: "default", runner: "ubuntu-24.04") ], PlanBuild.parse_builds("", default_runner: "ubuntu-24.04")
  end

  def test_builds_are_a_name_and_a_runner_on_each_line
    builds = PlanBuild.parse_builds("linux-x86_64 ubuntu-24.04\n# macOS\nmacos-aarch64 macos-15\n", default_runner: "ubuntu-24.04")

    assert_equal [ "linux-x86_64", "macos-aarch64" ], builds.map(&:name)
    assert_equal '{"include":[{"name":"linux-x86_64","runner":"ubuntu-24.04"},{"name":"macos-aarch64","runner":"macos-15"}]}', PlanBuild.matrix(builds)
  end

  def test_builds_refuse_a_line_with_no_runner
    assert_raises(ArgumentError) { PlanBuild.parse_builds("linux-x86_64", default_runner: "ubuntu-24.04") }
  end

  def test_builds_refuse_a_name_with_a_slash
    assert_raises(ArgumentError) { PlanBuild.parse_builds("linux/x86_64 ubuntu-24.04", default_runner: "ubuntu-24.04") }
  end

  def test_builds_refuse_a_name_2_times
    assert_raises(ArgumentError) { PlanBuild.parse_builds("a ubuntu-24.04\na macos-15", default_runner: "ubuntu-24.04") }
  end

  def test_entries_are_the_files_of_the_build
    @runner.respond(LS_TREE, TREE.join("\0"))

    entries = PlanBuild.build_entries(HEAD_SHA, GLOBS, run: @runner)

    assert_equal [ TREE[0], TREE[2], TREE[3] ], entries
  end

  def test_a_change_of_the_documentation_keeps_the_key
    @runner.respond(LS_TREE, TREE.join("\0"))
    key = PlanBuild.key(PlanBuild.build_entries(HEAD_SHA, GLOBS, run: @runner), INPUTS)
    @runner.respond(LS_TREE, TREE.map { |entry| entry.sub("5555\tdocs", "9999\tdocs") }.join("\0"))

    assert_equal key, PlanBuild.key(PlanBuild.build_entries(HEAD_SHA, GLOBS, run: @runner), INPUTS)
  end

  def test_a_change_of_a_file_of_the_build_changes_the_key
    entries = [ TREE[0], TREE[3] ]

    refute_equal PlanBuild.key(entries, INPUTS), PlanBuild.key([ TREE[0], TREE[3].sub("4444", "8888") ], INPUTS)
  end

  def test_a_change_of_the_inputs_changes_the_key
    entries = [ TREE[0] ]

    refute_equal PlanBuild.key(entries, INPUTS), PlanBuild.key(entries, INPUTS.merge("files" => [ "app.bin", "app.elf" ]))
  end

  def build_candidate?
    standard_output { @build = PlanBuild.build_candidate?(ARTIFACT, repository: REPOSITORY, number: "7", head_sha: HEAD_SHA, run: @runner) }
    @build
  end

  def test_release_pull_request_with_no_candidate_builds
    @runner.respond(PULL, HEAD_SHA)
    @runner.respond(ARTIFACTS, JSON.generate([ { "artifacts" => [] } ]))

    assert build_candidate?
  end

  def test_release_pull_request_with_a_candidate_of_the_key_builds_nothing
    @runner.respond(PULL, HEAD_SHA)
    artifact = {
      "id" => 5, "name" => ARTIFACT, "expired" => false, "created_at" => "2026-12-01T10:00:00Z",
      "workflow_run" => { "id" => 50, "repository_id" => 101, "head_repository_id" => 101, "head_branch" => "release" }
    }
    @runner.respond(ARTIFACTS, JSON.generate([ { "artifacts" => [ artifact ] } ]))

    refute build_candidate?
  end

  def test_release_pull_request_with_a_newer_commit_builds_nothing
    @runner.respond(PULL, "f0e1d2")

    refute build_candidate?
    assert_empty @runner.calls_with(ARTIFACTS)
  end

  def test_draft_converts_a_pull_request_that_is_ready
    @runner.respond([ "gh", "pr", "view", "7" ], "false")
    standard_output { PlanBuild.convert_to_draft("7", run: @runner) }

    assert_equal [ [ "gh", "pr", "ready", "--undo", "7" ] ], @runner.calls_with([ "gh", "pr", "ready" ])
  end

  def test_draft_keeps_a_draft
    @runner.respond([ "gh", "pr", "view", "7" ], "true")
    standard_output { PlanBuild.convert_to_draft("7", run: @runner) }

    assert_empty @runner.calls_with([ "gh", "pr", "ready" ])
  end
end
