require "json"
require_relative "test_helper"
require_relative "../scripts/promote_candidate"

class PromoteCandidateTest < Minitest::Test
  include CaptureOutput

  IMAGE = "ghcr.io/owpac/example"
  CANDIDATE = "ghcr.io/owpac/example-candidate"
  VERSION_IMAGE = "#{IMAGE}:2026.11.2"
  TREE = "9f8e7d"
  INSPECT = [ "docker", "buildx", "imagetools", "inspect" ]
  INSPECT_TREES = INSPECT + [ "--format", "{{json .Image}}", VERSION_IMAGE ]
  CREATE = [ "docker", "buildx", "imagetools", "create" ]

  def setup
    @runner = FakeRunner.new
    # By default, the version has no image yet.
    @runner.fail(INSPECT_TREES, "ERROR: #{VERSION_IMAGE}: not found\n")
  end

  def promote
    @pauses = 0
    @output = standard_output do
      @ready = PromoteCandidate.promote(image: IMAGE, candidate: CANDIDATE, version: "2026.11.2", tree: TREE, run: @runner, pause: -> { @pauses += 1 })
    end
    @ready
  end

  # The configuration of an image with the tree label.
  def config(tree)
    { "config" => { "Labels" => { PromoteCandidate::TREE_LABEL => tree } } }
  end

  # The output of docker buildx imagetools inspect --format '{{json .Image}}' for the version: one
  # configuration for each platform of an index.
  def version_image(configs)
    @runner.respond(INSPECT_TREES, JSON.generate(configs))
  end

  def copies
    @runner.calls_with(CREATE)
  end

  def test_first_release_of_a_package_builds_the_image
    @runner.fail(INSPECT + [ "#{IMAGE}:latest" ], "not found")

    refute promote
    assert_empty copies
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

  # latest comes after the job publish: the copy gives only the version.
  def test_copy_gives_only_the_version
    assert promote
    assert_equal [ CREATE + [ "--tag", VERSION_IMAGE, "#{CANDIDATE}:tree-9f8e7d" ] ], copies
  end

  # A build pushed the version, then the job publish failed. The candidate has another digest: the
  # new run must not copy it over the version.
  def test_version_with_the_files_of_the_release_is_kept
    version_image("linux/amd64" => config(TREE), "linux/arm64" => config(TREE))

    assert promote
    assert_empty copies
    assert_includes @output, "the job keeps its digest"
  end

  def test_image_of_one_platform_with_the_files_of_the_release_is_kept
    version_image(config(TREE))

    assert promote
  end

  # A release did not complete, then a new release got the same number with other files.
  def test_version_with_other_files_is_replaced_with_a_warning
    version_image("linux/amd64" => config("0a1b2c"), "linux/arm64" => config("0a1b2c"))

    assert promote
    assert_equal [ CREATE + [ "--tag", VERSION_IMAGE, "#{CANDIDATE}:tree-9f8e7d" ] ], copies
    assert_includes @output, "::warning::#{VERSION_IMAGE} has the files 0a1b2c, not 9f8e7d"
  end

  def test_version_with_one_platform_of_other_files_is_replaced
    version_image("linux/amd64" => config(TREE), "linux/arm64" => config(nil))

    assert promote
    assert_includes @output, "has the files 9f8e7d, (no label), not 9f8e7d"
    assert_equal 1, copies.size
  end

  # The script cannot know the image of the version: after 3 reads, the job stops, and no job
  # changes the image.
  def test_error_of_the_registry_stops_the_job_after_3_reads
    @runner.fail(INSPECT_TREES, "ERROR: unexpected status from HEAD request: 500 Internal Server Error")

    error = assert_raises(Actions::CommandError) { promote }
    assert_includes error.message, "500 Internal Server Error"
    assert_equal 3, @runner.calls_with(INSPECT_TREES).size
    assert_equal 2, @pauses
    assert_empty copies
  end

  # A registry that answers again at the 2nd read.
  def test_error_of_the_registry_then_an_answer_continues
    @runner.respond_in_order(INSPECT_TREES, [ Actions::CommandError.new(INSPECT_TREES, "ERROR: 503 Service Unavailable"), JSON.generate(config(TREE)) ])

    assert promote
    assert_equal 1, @pauses
    assert_includes @output, "::warning::The registry did not give #{VERSION_IMAGE} (read 1 of 3)"
    assert_empty copies
  end

  # A package that does not exist gives "not found" too (test of 2026-11-28): the first build
  # makes the image.
  def test_package_that_does_not_exist_builds_the_first_image
    @runner.fail(INSPECT + [ "#{IMAGE}:latest" ], "ERROR: #{IMAGE}:latest: not found\n")

    refute promote
    assert_empty copies
    assert_includes @output, "has no release yet"
  end

  # The attestations of the index have the platform unknown/unknown and no label.
  def test_attestations_are_not_images_of_the_release
    version_image("linux/amd64" => config(TREE), "unknown/unknown" => { "config" => {} }, "linux/arm64" => config(TREE))

    assert promote
    assert_empty copies
  end
end
