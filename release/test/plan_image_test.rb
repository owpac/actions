require_relative "test_helper"
require_relative "../scripts/plan_image"

class PlanImageTest < Minitest::Test
  include CaptureOutput

  COMMIT = "a1b2c3"
  HEAD_SHA = "d4e5f6"
  CANDIDATE_IMAGE = "ghcr.io/owpac/example-candidate:key-0a1b"
  LS_TREE = [ "git", "ls-tree", "-r", "-z", "--full-tree", COMMIT ].freeze
  SHOW = [ "git", "show" ].freeze
  PULL = [ "gh", "api", "repos/owpac/example/pulls/7", "--jq", ".head.sha" ].freeze
  INSPECT = [ "docker", "buildx", "imagetools", "inspect", CANDIDATE_IMAGE ].freeze
  TREE = [
    "100644 blob 1111\tVERSION",
    "100644 blob 2222\tREADME.md",
    "100644 blob 3333\tCHANGELOG.md",
    "100644 blob 4444\t.github/workflows/release.yml",
    "100644 blob 5555\t.github/workflows/ci.yml",
    "100644 blob 6666\tDockerfile",
    "100644 blob 7777\t.dockerignore",
    "100644 blob 8888\tapp/models/user.rb",
    "100644 blob 9999\tdocs/deploy.md",
    "100644 blob aaaa\ttest/models/user_test.rb"
  ].freeze
  # The .dockerignore of a project that keeps the documentation and the tests out of its image.
  DOCKERIGNORE = "/.github\n/.dockerignore\n/Dockerfile*\n*.md\n/docs/\n/test/\n"

  def setup
    @runner = FakeRunner.new
    @runner.respond(LS_TREE, TREE.join("\0"))
    # A file that the commit does not have.
    @runner.fail(SHOW, "fatal: path does not exist")
  end

  def ignore_file(path, text)
    @runner.respond(SHOW + [ "#{COMMIT}:#{path}" ], text)
  end

  def entries(context: ".", ignore_paths: "")
    PlanImage.image_entries(COMMIT, context, ignore_paths, run: @runner)
  end

  def paths(entries)
    entries.map { |entry| entry.split("\t").last }
  end

  def test_with_no_ignore_file_the_key_has_all_the_files_of_the_context
    assert_equal TREE, entries
  end

  def test_files_of_dockerignore_are_not_in_the_key
    ignore_file(".dockerignore", DOCKERIGNORE)

    assert_equal [ "VERSION", ".github/workflows/release.yml", "Dockerfile", ".dockerignore", "app/models/user.rb" ], paths(entries)
  end

  def test_dockerfile_dockerignore_replaces_dockerignore
    ignore_file(".dockerignore", DOCKERIGNORE)
    ignore_file("Dockerfile.dockerignore", "/app/\n")

    refute_includes paths(entries), "app/models/user.rb"
    assert_includes paths(entries), "docs/deploy.md"
  end

  # *.md matches only the files at the root of the context: docs/deploy.md stays in the image.
  def test_ignore_paths_removes_more_files
    ignore_file(".dockerignore", "*.md\n!README.md\n")

    assert_equal [ "VERSION", ".github/workflows/release.yml", ".github/workflows/ci.yml", "Dockerfile", ".dockerignore", "app/models/user.rb", "docs/deploy.md" ],
                 paths(entries(ignore_paths: "README.md\n/test/"))
  end

  def test_context_in_a_folder_has_its_own_ignore_file
    @runner.respond(LS_TREE, [ "100644 blob 1111\tVERSION", "100644 blob 2222\tREADME.md", "100644 blob 3333\tweb/Dockerfile",
                               "100644 blob 4444\tweb/server.rb", "100644 blob 5555\tweb/notes.md" ].join("\0"))
    ignore_file("web/.dockerignore", "*.md")

    assert_equal [ "VERSION", "web/Dockerfile", "web/server.rb" ], paths(entries(context: "web"))
  end

  def test_a_change_of_the_documentation_keeps_the_key
    ignore_file(".dockerignore", DOCKERIGNORE)
    key = BuildKey.key(entries, { "context" => "." })
    @runner.respond(LS_TREE, TREE.map { |entry| entry.sub("9999\tdocs", "9998\tdocs").sub("3333\tCHANGELOG", "3330\tCHANGELOG") }.join("\0"))

    assert_equal key, BuildKey.key(entries, { "context" => "." })
  end

  def test_a_change_of_a_file_of_the_image_changes_the_key
    ignore_file(".dockerignore", DOCKERIGNORE)
    key = BuildKey.key(entries, { "context" => "." })
    @runner.respond(LS_TREE, TREE.map { |entry| entry.sub("8888\tapp", "8880\tapp") }.join("\0"))

    refute_equal key, BuildKey.key(entries, { "context" => "." })
  end

  def build_candidate?
    @output = standard_output do
      @build = PlanImage.build_candidate?(CANDIDATE_IMAGE, repository: "owpac/example", number: "7", head_sha: HEAD_SHA, run: @runner)
    end
    @build
  end

  def test_release_pull_request_with_no_candidate_builds
    @runner.respond(PULL, HEAD_SHA)
    @runner.fail(INSPECT, "ERROR: #{CANDIDATE_IMAGE}: not found")

    assert build_candidate?
  end

  def test_release_pull_request_with_a_candidate_of_the_key_builds_nothing
    @runner.respond(PULL, HEAD_SHA)
    @runner.respond(INSPECT, "Name: #{CANDIDATE_IMAGE}")

    refute build_candidate?
    assert_includes @output, "The candidate #{CANDIDATE_IMAGE} has the files of this commit: no build."
  end

  def test_error_of_the_registry_gives_a_warning_and_a_build
    @runner.respond(PULL, HEAD_SHA)
    @runner.fail(INSPECT, "ERROR: unexpected status from HEAD request: 503 Service Unavailable")

    assert build_candidate?
    assert_includes @output, "::warning::The registry did not give #{CANDIDATE_IMAGE}"
  end

  def test_candidate_that_does_not_exist_gives_no_warning
    @runner.respond(PULL, HEAD_SHA)
    @runner.fail(INSPECT, "ERROR: #{CANDIDATE_IMAGE}: not found")

    assert build_candidate?
    refute_includes @output, "::warning::"
  end

  def test_release_pull_request_with_a_newer_commit_builds_nothing
    @runner.respond(PULL, "f0e1d2")

    refute build_candidate?
    assert_empty @runner.calls_with(INSPECT)
  end

  def test_files_that_always_stay_in_the_key
    assert_equal [ "VERSION", ".github/workflows/release*.yml", "web/Dockerfile", "web/dockerfile", "web/Dockerfile.dockerignore", "web/.dockerignore" ],
                 PlanImage.always_globs("web")
  end
end
