require "fileutils"
require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/version_files"

class VersionFilesTest < Minitest::Test
  CARGO_TOML = <<~TOML
    [package]
    name = "app"
    version = "0.4.4"

    [dependencies]
    log = { version = "0.4" }
  TOML
  CARGO_LOCK = <<~TOML
    [[package]]
    name = "anyhow"
    version = "1.0.0"

    [[package]]
    name = "app"
    version = "0.4.4"
  TOML

  def in_folder(files)
    Dir.mktmpdir do |folder|
      Dir.chdir(folder) do
        files.each do |path, content|
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, content)
        end
        yield
      end
    end
  end

  def test_parse_reads_the_path_and_the_expression
    entries = VersionFiles.parse(<<~TEXT)
      # The firmware.
      app/Cargo.toml ^version = "(.+)"$

      app/Cargo.lock ^name = "app"\\nversion = "(.+)"$
    TEXT

    assert_equal [ "app/Cargo.toml", "app/Cargo.lock" ], entries.map(&:path)
    assert_equal '^name = "app"\nversion = "(.+)"$', entries.last.pattern.source
  end

  def test_parse_refuses_a_line_with_no_expression
    error = assert_raises(ArgumentError) { VersionFiles.parse("app/Cargo.toml\n") }

    assert_includes error.message, "no expression"
  end

  def test_parse_refuses_an_expression_that_ruby_refuses
    error = assert_raises(ArgumentError) { VersionFiles.parse("app/Cargo.toml version = \"(.+\"\n") }

    assert_includes error.message, "app/Cargo.toml"
  end

  def test_replace_changes_only_the_group
    entry = VersionFiles.parse('app/Cargo.toml ^version = "(.+)"$').first

    content = VersionFiles.replace(CARGO_TOML, "2026.12.1", entry)

    assert_equal CARGO_TOML.sub('version = "0.4.4"', 'version = "2026.12.1"'), content
  end

  def test_replace_finds_a_block_of_2_lines
    entry = VersionFiles.parse('app/Cargo.lock ^name = "app"\nversion = "(.+)"$').first

    content = VersionFiles.replace(CARGO_LOCK, "2026.12.1", entry)

    assert_includes content, "name = \"app\"\nversion = \"2026.12.1\""
    assert_includes content, "name = \"anyhow\"\nversion = \"1.0.0\""
  end

  def test_replace_refuses_a_file_with_no_match
    entry = VersionFiles.parse('app/Cargo.toml ^release = "(.+)"$').first

    error = assert_raises(ArgumentError) { VersionFiles.replace(CARGO_TOML, "2026.12.1", entry) }

    assert_includes error.message, "has 0 matches"
  end

  def test_replace_refuses_a_file_with_2_matches
    entry = VersionFiles.parse('app/Cargo.lock ^version = "(.+)"$').first

    error = assert_raises(ArgumentError) { VersionFiles.replace(CARGO_LOCK, "2026.12.1", entry) }

    assert_includes error.message, "has 2 matches"
  end

  def test_replace_refuses_an_expression_with_no_group
    entry = VersionFiles.parse('app/Cargo.toml ^version = ".+"$').first

    error = assert_raises(ArgumentError) { VersionFiles.replace(CARGO_TOML, "2026.12.1", entry) }

    assert_includes error.message, "no group"
  end

  def test_write_changes_all_the_files
    in_folder("app/Cargo.toml" => CARGO_TOML, "app/Cargo.lock" => CARGO_LOCK) do
      entries = VersionFiles.parse(<<~TEXT)
        app/Cargo.toml ^version = "(.+)"$
        app/Cargo.lock ^name = "app"\\nversion = "(.+)"$
      TEXT

      paths = VersionFiles.write("2026.12.1", entries)

      assert_equal [ "app/Cargo.toml", "app/Cargo.lock" ], paths
      assert_includes File.read("app/Cargo.toml"), 'version = "2026.12.1"'
      assert_includes File.read("app/Cargo.lock"), "name = \"app\"\nversion = \"2026.12.1\""
    end
  end

  def test_write_changes_no_file_if_one_file_fails
    in_folder("app/Cargo.toml" => CARGO_TOML, "app/Cargo.lock" => CARGO_LOCK) do
      entries = VersionFiles.parse(<<~TEXT)
        app/Cargo.toml ^version = "(.+)"$
        app/Cargo.lock ^version = "(.+)"$
      TEXT

      assert_raises(ArgumentError) { VersionFiles.write("2026.12.1", entries) }

      assert_equal CARGO_TOML, File.read("app/Cargo.toml")
    end
  end

  def test_write_refuses_a_missing_file
    in_folder({}) do
      entries = VersionFiles.parse('app/Cargo.toml ^version = "(.+)"$')

      error = assert_raises(ArgumentError) { VersionFiles.write("2026.12.1", entries) }

      assert_includes error.message, "does not exist"
    end
  end

  def test_write_applies_2_lines_of_the_same_file
    in_folder("app/version.txt" => "major=0.4.4\nminor=0.4.4\n") do
      entries = VersionFiles.parse(<<~TEXT)
        app/version.txt ^major=(.+)$
        app/version.txt ^minor=(.+)$
      TEXT

      VersionFiles.write("2026.12.1", entries)

      assert_equal "major=2026.12.1\nminor=2026.12.1\n", File.read("app/version.txt")
    end
  end
end
