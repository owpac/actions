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
