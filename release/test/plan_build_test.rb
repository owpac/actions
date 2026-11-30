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
  GLOBS = PlanBuild.build_globs(".github/actions/release-build", "firmware/**")
  IGNORE_PATHS = "*.md\ndocs/\n"
  INPUTS = { "files" => [ "app.bin" ], "builds" => [ "default" ], "checksums-file" => "", "build-action" => ".github/actions/release-build" }.freeze

  def setup
    @runner = FakeRunner.new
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

  def test_entries_are_all_the_files_except_the_ignored_files
    @runner.respond(LS_TREE, TREE.join("\0"))

    entries = PlanBuild.build_entries(HEAD_SHA, ".github/actions/release-build", IGNORE_PATHS, run: @runner)

    assert_equal [ TREE[0], TREE[2], TREE[3] ], entries
  end

  def test_with_no_ignored_file_the_entries_are_all_the_files
    @runner.respond(LS_TREE, TREE.join("\0"))

    assert_equal TREE, PlanBuild.build_entries(HEAD_SHA, ".github/actions/release-build", "", run: @runner)
  end

  def test_ignored_files_do_not_remove_the_files_of_the_build
    @runner.respond(LS_TREE, TREE.join("\0"))

    entries = PlanBuild.build_entries(HEAD_SHA, ".github/actions/release-build", "**", run: @runner)

    assert_equal [ TREE[0], TREE[2] ], entries
  end

  def test_a_change_of_an_ignored_file_keeps_the_key
    @runner.respond(LS_TREE, TREE.join("\0"))
    key = BuildKey.key(PlanBuild.build_entries(HEAD_SHA, ".github/actions/release-build", IGNORE_PATHS, run: @runner), INPUTS)
    @runner.respond(LS_TREE, TREE.map { |entry| entry.sub("5555\tdocs", "9999\tdocs") }.join("\0"))

    assert_equal key, BuildKey.key(PlanBuild.build_entries(HEAD_SHA, ".github/actions/release-build", IGNORE_PATHS, run: @runner), INPUTS)
  end

  def test_a_change_of_a_file_of_the_build_changes_the_key
    entries = [ TREE[0], TREE[3] ]

    refute_equal BuildKey.key(entries, INPUTS), BuildKey.key([ TREE[0], TREE[3].sub("4444", "8888") ], INPUTS)
  end

  def test_a_change_of_the_inputs_changes_the_key
    entries = [ TREE[0] ]

    refute_equal BuildKey.key(entries, INPUTS), BuildKey.key(entries, INPUTS.merge("files" => [ "app.bin", "app.elf" ]))
  end

  def build_candidate?
    standard_output { @build = PlanBuild.build_candidate?(ARTIFACT, repository: REPOSITORY, repository_id: 101, number: "7", head_sha: HEAD_SHA, run: @runner) }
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

  def test_build_action_with_an_action_yml_passes
    PlanBuild.check_build_action(HEAD_SHA, ".github/actions/release-build", run: @runner)

    assert_equal [ "git", "cat-file", "-e", "#{HEAD_SHA}:.github/actions/release-build/action.yml" ], @runner.calls.first
  end

  def test_build_action_with_an_action_yaml_passes
    @runner.fail([ "git", "cat-file", "-e", "#{HEAD_SHA}:.github/actions/release-build/action.yml" ])

    PlanBuild.check_build_action(HEAD_SHA, ".github/actions/release-build", run: @runner)
  end

  def test_build_action_with_no_action_file_stops_the_plan
    @runner.fail([ "git", "cat-file" ])

    error = assert_raises(ArgumentError) { PlanBuild.check_build_action(HEAD_SHA, "build", run: @runner) }
    assert_includes error.message, "The folder build of the input build-action has no action.yml"
  end

  def test_files_of_the_build
    globs = PlanBuild.build_globs(".github/actions/release-build", "firmware/**\n")

    assert_equal [ "VERSION", ".github/workflows/release*.yml", ".github/actions/release-build/**", "firmware/**" ], globs
  end

  def test_folder_of_the_build_action_has_no_dot_and_no_slash
    assert_equal "release/test/fixtures/files", PlanBuild.build_action_folder("./release/test/fixtures/files/")
    assert_equal ".github/actions/release-build", PlanBuild.build_action_folder("")
  end

  def build_check?(changed_files, check_only: false, check_pull_requests: true)
    standard_output do
      @build = PlanBuild.build_check?(changed_files, GLOBS, check_only: check_only, check_pull_requests: check_pull_requests)
    end
    @build
  end

  def test_pull_request_that_changes_the_build_action_builds_the_files
    assert build_check?([ ".github/actions/release-build/action.yml" ])
  end

  def test_pull_request_that_changes_no_file_of_the_build_builds_nothing
    refute build_check?([ "Dockerfile", "docs/guide.md" ])
  end

  def test_project_that_builds_only_in_the_release_pull_request_skips_the_check
    refute build_check?([ "firmware/src/main.rs" ], check_pull_requests: false)
  end

  def test_check_only_keeps_the_filter_and_builds
    assert build_check?([ "firmware/src/main.rs" ], check_only: true, check_pull_requests: false)
    refute build_check?([ "docs/guide.md" ], check_only: true, check_pull_requests: false)
  end
end
