require_relative "test_helper"
require_relative "../scripts/release_tags"

class ReleaseTagsTest < Minitest::Test
  TAGS = [ "2026.11.9", "v1.0.0", "2026.11.10", "2026.10.30", "test" ].freeze

  def test_release_tags_are_sorted_by_their_numbers
    assert_equal [ "2026.10.30", "2026.11.9", "2026.11.10" ], ReleaseTags.sorted(TAGS)
  end

  def test_newest_and_oldest_release
    assert_equal "2026.11.10", ReleaseTags.newest(TAGS)
    assert_equal "2026.10.30", ReleaseTags.oldest(TAGS)
  end

  def test_no_release_with_no_version_tag
    assert_nil ReleaseTags.newest([ "v1.0.0", "test" ])
    assert_nil ReleaseTags.oldest([])
  end

  def test_previous_release_of_a_version
    assert_equal "2026.11.9", ReleaseTags.previous(TAGS, "2026.11.10")
    assert_equal "2026.10.30", ReleaseTags.previous(TAGS, "2026.11.9")
    assert_nil ReleaseTags.previous(TAGS, "2026.10.30")
  end

  def test_version_key_refuses_another_text
    error = assert_raises(ArgumentError) { ReleaseTags.version_key("v1.0.0") }
    assert_includes error.message, "Not a version YYYY.M.N"
  end

  def test_tags_from_github_have_no_prefix
    runner = FakeRunner.new
    runner.respond([ "gh", "api", "--paginate" ], "refs/tags/2026.11.1\nrefs/tags/v1.0.0")

    assert_equal [ "2026.11.1", "v1.0.0" ], ReleaseTags.from_github("owpac/example", run: runner)
    assert_equal [ "gh", "api", "--paginate", "repos/owpac/example/git/matching-refs/tags/", "--jq", ".[].ref" ], runner.calls.last
  end
end
