require_relative "test_helper"
require_relative "../scripts/promote_candidate"

class PromoteCandidateTest < Minitest::Test
  include CaptureOutput

  IMAGE = "ghcr.io/owpac/example"
  CANDIDATE = "ghcr.io/owpac/example-candidate"
  INSPECT = [ "docker", "buildx", "imagetools", "inspect" ]
  CREATE = [ "docker", "buildx", "imagetools", "create" ]

  def setup
    @runner = FakeRunner.new
  end

  def promote
    @output = standard_output do
      @copied = PromoteCandidate.promote(image: IMAGE, candidate: CANDIDATE, version: "2026.11.2", tree: "9f8e7d", run: @runner)
    end
    @copied
  end

  def test_first_release_of_a_package_builds_the_image
    @runner.fail(INSPECT + [ "#{IMAGE}:latest" ], "not found")

    refute promote
    assert_empty(@runner.calls.select { |call| call.first(4) == CREATE })
  end

  def test_missing_candidate_builds_the_image
    @runner.fail(INSPECT + [ "#{CANDIDATE}:tree-9f8e7d" ], "not found")

    refute promote
  end

  def test_failed_copy_builds_the_image_with_a_warning
    @runner.fail(CREATE, "403 Forbidden")

    refute promote
    assert_includes @output, "::warning::The copy of"
  end

  def test_copy_gives_the_version_and_latest
    assert promote
    assert_equal CREATE + [ "--tag", "#{IMAGE}:2026.11.2", "--tag", "#{IMAGE}:latest", "#{CANDIDATE}:tree-9f8e7d" ], @runner.calls.last
  end
end
