require_relative "test_helper"
require_relative "../scripts/ignore_rules"

# The expected files are the files that BuildKit sends to a build with the same .dockerignore
# (docker buildx build with "COPY . /", test of 2026-11-30).
class IgnoreRulesTest < Minitest::Test
  include CaptureOutput

  FILES = [
    "README.md", "CHANGELOG.md", "docs/a.md", "docs/keep/x.md", "test/t.rb", "test/fixtures/f.yml",
    "a/b/c.txt", "a/x.txt", "foo", "sub/foo", "barfoo", "x/foo/y", "foo.txt", "foobar/z", "1.txt", "12.txt",
    "dir/x.rb", "dir/y.rb", "dir/sub/z.rb", "dir/keep.txt", "keep.txt", "deep/a/b/keep.txt", "a+b.txt", "x(1).txt", "$d.txt"
  ].freeze

  # The files that the list text keeps.
  def kept(text)
    matcher = nil
    @output = standard_output { matcher = IgnoreRules.parse(text, source: ".dockerignore") }
    FILES.reject { |file| matcher.excluded?(file) }
  end

  # The files that the list text excludes.
  def excluded(text)
    FILES - kept(text)
  end

  def test_comments_and_empty_lines_have_no_effect
    assert_equal [ "docs/a.md", "docs/keep/x.md" ], excluded("# comment\n\n   \ndocs/   \n")
  end

  def test_a_comment_starts_at_the_first_character
    assert_empty excluded(" # a\n")
  end

  def test_slashes_at_the_start_and_at_the_end_have_no_effect
    assert_equal [ "test/t.rb", "test/fixtures/f.yml" ], excluded("/test/")
  end

  def test_patterns_are_clean_paths
    assert_equal [ "docs/a.md", "docs/keep/x.md", "test/t.rb", "test/fixtures/f.yml" ], excluded("./test\ntest/../docs\n//docs//")
  end

  def test_star_does_not_go_into_a_folder
    assert_equal [ "README.md", "CHANGELOG.md" ], excluded("*.md")
  end

  def test_double_star_goes_into_each_folder
    assert_equal [ "README.md", "CHANGELOG.md", "docs/a.md", "docs/keep/x.md" ], excluded("**/*.md")
  end

  def test_exception_includes_a_file_again
    assert_equal [ "CHANGELOG.md" ], excluded("*.md\n!README.md")
  end

  def test_double_star_at_the_start_matches_each_folder_and_the_root
    assert_equal [ "foo", "sub/foo", "x/foo/y" ], excluded("**/foo")
  end

  def test_double_star_at_the_start_with_no_slash_matches_the_end_of_a_path
    assert_equal [ "foo", "sub/foo", "barfoo", "x/foo/y" ], excluded("**foo")
  end

  def test_double_star_at_the_end_matches_the_start_of_a_path
    assert_equal [ "foo", "foo.txt", "foobar/z" ], excluded("foo**")
  end

  def test_question_mark_is_one_character
    assert_equal [ "1.txt" ], excluded("?.txt")
  end

  def test_pattern_of_a_folder_excludes_its_files
    assert_equal [ "dir/x.rb", "dir/y.rb", "dir/sub/z.rb", "dir/keep.txt" ], excluded("dir")
  end

  def test_exception_for_a_folder_includes_its_files_again
    assert_equal [ "docs/a.md" ], excluded("docs\n!docs/keep")
  end

  # BuildKit reads the patterns of a folder before its files: the exception !a comes after the
  # exclusion of a/b, and does not include a/b/c.txt again.
  def test_exception_of_a_parent_folder_after_the_exclusion_has_no_effect
    assert_equal [ "a/b/c.txt" ], excluded("a/b\n!a")
  end

  def test_last_pattern_decides
    assert_equal [ "dir/x.rb", "dir/sub/z.rb", "dir/keep.txt" ], excluded("dir\n!dir/*.rb\ndir/x.rb")
  end

  def test_exception_with_double_star_keeps_only_its_files
    assert_equal [ "dir/keep.txt", "keep.txt", "deep/a/b/keep.txt" ], kept("**\n!**/keep.txt")
  end

  def test_dot_excludes_nothing
    assert_empty excluded(".")
  end

  def test_characters_of_regular_expressions_are_text
    assert_equal [ "a+b.txt", "x(1).txt", "$d.txt" ], excluded("a+b.txt\nx(1).txt\n$d.txt")
  end

  def test_character_class_gives_a_warning_and_excludes_nothing
    assert_equal FILES, kept("docs\n[ab].txt")
    assert_includes @output, "::warning::.dockerignore: The pattern \"[ab].txt\" has [, ], \\ or ^"
  end

  def test_escape_gives_a_warning_and_excludes_nothing
    assert_equal FILES, kept("docs\nfoo\\*")
    assert_includes @output, "::warning::"
  end

  def test_exception_with_no_pattern_gives_a_warning_and_excludes_nothing
    assert_equal FILES, kept("docs\n!")
    assert_includes @output, "The line \"!\" has no pattern."
  end

  def test_list_that_is_not_utf_8_gives_a_warning_and_excludes_nothing
    assert_equal FILES, kept("docs\ncaf\xE9.md\n".dup.force_encoding(Encoding::BINARY))
    assert_includes @output, "::warning::.dockerignore: The list has bytes that are not UTF-8."
  end

  def test_byte_order_mark_has_no_effect
    assert_equal [ "test/t.rb", "test/fixtures/f.yml" ], excluded("﻿test")
  end

  def test_empty_list_excludes_nothing
    assert_empty excluded("")
    assert IgnoreRules.parse("", source: ".dockerignore").empty?
  end

  def test_clean_path_has_the_rules_of_go
    assert_equal "a/b/d", IgnoreRules.clean_path("a//b/./c/../d/")
    assert_equal "/", IgnoreRules.clean_path("/..")
    assert_equal "../x", IgnoreRules.clean_path("../x")
    assert_equal ".", IgnoreRules.clean_path("a/..")
  end
end
