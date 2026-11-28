require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/cliff"

class CliffTest < Minitest::Test
  def test_project_name_is_the_given_name
    assert_equal "Example", Cliff.project_name(" Example ", "owpac/example")
  end

  def test_project_name_is_the_name_of_the_repository_by_default
    assert_equal "example", Cliff.project_name("", "owpac/example")
  end

  def test_template_gets_the_name_and_the_repository
    config = Cliff.fill(File.read(Cliff::TEMPLATE), name: "Example", repository: "owpac/example")

    assert_includes config, "The changes of each release of Example."
    assert_includes config, "https://github.com/owpac/example/releases/tag/{{ version }}"
    assert_includes config, "https://github.com/owpac/example/pull/${1}"
    refute_match Cliff::PLACEHOLDER, config
  end

  def test_template_gets_the_first_release_after_sha
    sha = "0123456789abcdef0123456789abcdef01234567"
    config = Cliff.fill(File.read(Cliff::TEMPLATE), name: "Example", repository: "owpac/example", first_release_after_sha: sha)

    assert_includes config, %({% if "#{sha}" and)
    assert_includes config, "https://github.com/owpac/example/commit/#{sha}"
  end

  # An empty text is false in the condition of the template: no line for the git history.
  def test_template_with_no_first_release_after_sha_gets_an_empty_text
    config = Cliff.fill(File.read(Cliff::TEMPLATE), name: "Example", repository: "owpac/example")

    assert_includes config, %({% if "" and)
  end

  def test_first_release_after_sha_is_a_full_sha_or_empty
    sha = "0123456789ABCDEF0123456789abcdef01234567"

    assert_equal sha, Cliff.first_release_after_sha(" #{sha} ")
    assert_equal "", Cliff.first_release_after_sha("")
    [ "0123456", "main", "#{sha}0" ].each do |value|
      error = assert_raises(ArgumentError) { Cliff.first_release_after_sha(value) }
      assert_includes error.message, "must be a full commit SHA"
    end
  end

  def test_range_after_a_sha
    assert_equal [ "abc..HEAD" ], Cliff.range_after("abc", "HEAD")
    assert_empty Cliff.range_after("", "HEAD")
  end

  def test_range_of_a_release_starts_at_the_previous_release
    assert_equal [ "2026.11.1..2026.11.2" ], Cliff.release_range("2026.11.1", "abc", "2026.11.2")
  end

  def test_range_of_the_first_release_starts_after_the_sha
    assert_equal [ "abc..HEAD" ], Cliff.release_range(nil, "abc", "HEAD")
    assert_empty Cliff.release_range(nil, "", "HEAD")
  end

  def test_changelog_link_gives_the_file_at_the_reference
    assert_equal "[CHANGELOG.md](https://github.com/owpac/example/blob/2026.11.1/CHANGELOG.md)", Cliff.changelog_link("owpac/example", "2026.11.1")
  end

  def test_unknown_placeholder_is_an_error
    error = assert_raises(ArgumentError) { Cliff.fill("@PROJECT_NAME@ @OWNER@", name: "Example", repository: "owpac/example") }
    assert_includes error.message, "@OWNER@"
  end

  def test_config_is_written_in_the_folder
    Dir.mktmpdir do |folder|
      path = Cliff.write_config(folder, name: "Example", repository: "owpac/example")

      assert_equal File.join(folder, "cliff.toml"), path
      assert_includes File.read(path), "https://github.com/owpac/example/pull/${1}"
    end
  end

  def test_command_gives_the_config
    assert_equal [ "git", "cliff", "--config", "/tmp/cliff.toml", "--latest" ], Cliff.command("/tmp/cliff.toml", "--latest")
  end
end
