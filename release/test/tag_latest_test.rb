require_relative "test_helper"
require_relative "../scripts/tag_latest"

class TagLatestTest < Minitest::Test
  include CaptureOutput

  IMAGE = "ghcr.io/owpac/example"
  CREATE = [ "docker", "buildx", "imagetools", "create" ]

  def setup
    @runner = FakeRunner.new
  end

  def tag_latest(version, tags)
    @output = standard_output do
      @exit_code = TagLatest.tag_latest(image: IMAGE, version: version, tags: tags, run: @runner)
    end
    @exit_code
  end

  def copies
    @runner.calls.select { |call| call.first(4) == CREATE }
  end

  def test_latest_gets_the_digest_of_the_newest_version
    assert_equal 0, tag_latest("2026.11.10", [ "2026.11.9", "2026.11.10", "v1.0.0" ])
    assert_equal [ CREATE + [ "--tag", "#{IMAGE}:latest", "#{IMAGE}:2026.11.10" ] ], copies
  end

  # A new run of the job latest of an older release, after a newer release.
  def test_latest_does_not_go_back_to_an_older_version
    assert_equal 0, tag_latest("2026.11.9", [ "2026.11.9", "2026.11.10" ])
    assert_empty copies
    assert_includes @output, "::warning::The newest release is 2026.11.10, not 2026.11.9"
  end

  def test_no_release_tag_is_an_error
    assert_equal 1, tag_latest("2026.11.1", [])
    assert_empty copies
    assert_includes @output, "::error::No release tag"
  end

  def test_failed_copy_stops_the_job
    @runner.fail(CREATE, "403 Forbidden")

    assert_raises(Actions::CommandError) { tag_latest("2026.11.1", [ "2026.11.1" ]) }
  end
end
