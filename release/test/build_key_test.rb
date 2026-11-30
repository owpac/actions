require_relative "test_helper"
require_relative "../scripts/build_key"

class BuildKeyTest < Minitest::Test
  include CaptureOutput

  COMMIT = "a1b2c3"
  LS_TREE = [ "git", "ls-tree", "-r", "-z", "--full-tree", COMMIT ].freeze
  TREE = [
    "100644 blob 1111\tVERSION",
    "100644 blob 2222\tREADME.md",
    "100644 blob 3333\t.github/workflows/release.yml",
    "100644 blob 4444\tweb/Dockerfile",
    "100644 blob 5555\tweb/app.rb",
    "100644 blob 6666\tweb/notes.md",
    "100644 blob 7777\tlib/tool.rb"
  ].freeze
  NO_IGNORE = IgnoreRules::EXCLUDES_NOTHING

  def setup
    @runner = FakeRunner.new
    @runner.respond(LS_TREE, TREE.join("\0"))
  end

  def ignore(text)
    IgnoreRules.parse(text, source: "test")
  end

  def test_folder_has_no_dot_and_no_slash
    assert_equal "web", BuildKey.folder("./web/")
    assert_equal ".", BuildKey.folder("")
    assert_equal ".", BuildKey.folder(".")
    assert_equal ".github/actions/release-build", BuildKey.folder(" ", default: ".github/actions/release-build")
  end

  def test_path_in_the_root_folder_is_the_file
    assert_equal "Dockerfile", BuildKey.path_in(".", "Dockerfile")
    assert_equal "web/Dockerfile", BuildKey.path_in("web", "Dockerfile")
  end

  def test_entries_with_no_list_are_all_the_files
    assert_equal TREE, BuildKey.entries(COMMIT, always: [], ignore: NO_IGNORE, run: @runner)
  end

  def test_entries_of_a_folder_are_its_files_and_the_files_that_always_stay
    entries = BuildKey.entries(COMMIT, always: [ "VERSION" ], ignore: NO_IGNORE, folder: "web", run: @runner)

    assert_equal [ TREE[0], TREE[3], TREE[4], TREE[5] ], entries
  end

  def test_list_of_the_folder_is_relative_to_the_folder
    entries = BuildKey.entries(COMMIT, always: [], ignore: NO_IGNORE, folder: "web", folder_ignore: ignore("/notes.md"), run: @runner)

    assert_equal [ TREE[3], TREE[4] ], entries
  end

  def test_ignore_list_is_relative_to_the_root_of_the_repository
    entries = BuildKey.entries(COMMIT, always: [], ignore: ignore("web/notes.md\nREADME.md"), run: @runner)

    assert_equal [ TREE[0], TREE[2], TREE[3], TREE[4], TREE[6] ], entries
  end

  def test_files_that_always_stay_are_in_the_entries_also_if_a_list_excludes_them
    entries = BuildKey.entries(
      COMMIT, always: [ "VERSION", ".github/workflows/release*.yml", "web/Dockerfile" ],
      ignore: ignore("**"), folder: "web", folder_ignore: ignore("*"), run: @runner
    )

    assert_equal [ TREE[0], TREE[2], TREE[3] ], entries
  end

  def test_file_name_that_is_not_utf_8_stays_in_the_entries
    entry = "100644 blob 8888\tdocs/caf\xE9.md".dup.force_encoding(Encoding::UTF_8)
    @runner.respond(LS_TREE, [ TREE[0], entry ].join("\0"))

    assert_equal [ TREE[0] ], BuildKey.entries(COMMIT, always: [], ignore: ignore("docs/"), run: @runner)
    assert_equal [ TREE[0], entry ], BuildKey.entries(COMMIT, always: [], ignore: NO_IGNORE, run: @runner)
  end

  def test_runner_keeps_an_output_that_is_not_utf_8
    assert_equal "caf\xE9.md".b, Actions.run([ "printf", "caf\\351.md\\0" ]).b
  end

  def test_file_at_gives_the_text_or_nil
    @runner.respond([ "git", "show", "#{COMMIT}:.dockerignore" ], "*.md")
    @runner.fail([ "git", "show", "#{COMMIT}:Dockerfile.dockerignore" ], "fatal: path does not exist")

    assert_equal "*.md", BuildKey.file_at(COMMIT, ".dockerignore", run: @runner)
    assert_nil BuildKey.file_at(COMMIT, "Dockerfile.dockerignore", run: @runner)
  end

  PULL = [ "gh", "api", "repos/owpac/example/pulls/7", "--jq", ".head.sha" ].freeze

  def test_same_head_is_not_a_newer_head
    @runner.respond(PULL, COMMIT)

    refute BuildKey.newer_head?(repository: "owpac/example", number: "7", head_sha: COMMIT, run: @runner)
  end

  def test_error_of_github_gives_a_warning_and_no_newer_head
    @runner.fail(PULL, "gh: Server Error (HTTP 502)")

    output = standard_output { @newer = BuildKey.newer_head?(repository: "owpac/example", number: "7", head_sha: COMMIT, run: @runner) }

    refute @newer
    assert_includes output, "::warning::GitHub did not give the head of the pull request #7: gh: Server Error (HTTP 502)"
  end

  def test_other_head_is_a_newer_head
    @runner.respond(PULL, "f0e1d2")

    output = standard_output { @newer = BuildKey.newer_head?(repository: "owpac/example", number: "7", head_sha: COMMIT, run: @runner) }

    assert @newer
    assert_includes output, "The pull request has a newer commit (f0e1d2)"
  end

  def build_candidate?(candidate)
    @searches = 0
    output = standard_output do
      @build = BuildKey.build_candidate?(repository: "owpac/example", number: "7", head_sha: COMMIT, run: @runner) do
        @searches += 1
        candidate
      end
    end
    [ @build, output ]
  end

  def test_build_candidate_with_no_candidate_builds
    @runner.respond(PULL, COMMIT)

    assert_equal [ true, "" ], build_candidate?(nil)
  end

  def test_build_candidate_with_a_candidate_builds_nothing
    @runner.respond(PULL, COMMIT)

    build, output = build_candidate?("example-key-0a1b")

    refute build
    assert_includes output, "The candidate example-key-0a1b has the files of this commit: no build."
  end

  def test_build_candidate_with_a_newer_head_does_not_search_the_candidate
    @runner.respond(PULL, "f0e1d2")

    refute build_candidate?(nil).first
    assert_equal 0, @searches
  end
end
