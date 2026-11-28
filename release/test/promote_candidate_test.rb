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
    @output = standard_output do
      @ready = PromoteCandidate.promote(image: IMAGE, candidate: CANDIDATE, version: "2026.11.2", tree: TREE, run: @runner)
    end
    @ready
  end

  # The output of docker buildx imagetools inspect --format '{{json .Image}}' for an index of 2
  # platforms, with the tree label of each platform.
  def version_image_with_trees(amd64_tree, arm64_tree)
    configs = {
      "linux/amd64" => { "architecture" => "amd64", "config" => { "Labels" => { PromoteCandidate::TREE_LABEL => amd64_tree } } },
      "linux/arm64" => { "architecture" => "arm64", "config" => { "Labels" => { PromoteCandidate::TREE_LABEL => arm64_tree } } }
    }
    @runner.respond(INSPECT_TREES, JSON.generate(configs))
  end

  def copies
    @runner.calls.select { |call| call.first(4) == CREATE }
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
    version_image_with_trees(TREE, TREE)

    assert promote
    assert_empty copies
    assert_includes @output, "the job keeps its digest"
  end

  def test_image_of_one_platform_with_the_files_of_the_release_is_kept
    @runner.respond(INSPECT_TREES, JSON.generate({ "config" => { "Labels" => { PromoteCandidate::TREE_LABEL => TREE } } }))

    assert promote
  end

  # A release did not complete, then a new release got the same number with other files.
  def test_version_with_other_files_is_replaced_with_a_warning
    version_image_with_trees("0a1b2c", "0a1b2c")

    assert promote
    assert_equal [ CREATE + [ "--tag", VERSION_IMAGE, "#{CANDIDATE}:tree-9f8e7d" ] ], copies
    assert_includes @output, "::warning::#{VERSION_IMAGE} has the files 0a1b2c, not 9f8e7d"
  end

  def test_version_with_one_platform_of_other_files_is_replaced
    version_image_with_trees(TREE, nil)

    assert promote
    assert_includes @output, "has the files 9f8e7d, (no label), not 9f8e7d"
    assert_equal 1, copies.size
  end

  # The script cannot know the image of the version: the job stops, and no job changes the image.
  def test_error_of_the_registry_stops_the_job
    @runner.fail(INSPECT_TREES, "ERROR: unexpected status from HEAD request: 500 Internal Server Error")

    error = assert_raises(Actions::CommandError) { promote }
    assert_includes error.message, "500 Internal Server Error"
    assert_empty copies
  end

  # The registry can refuse to read a package that does not exist: the first build makes the image.
  def test_error_of_the_registry_for_a_new_package_builds_the_image
    @runner.fail(INSPECT_TREES, "ERROR: denied: requested access to the resource is denied")
    @runner.fail(INSPECT + [ "#{IMAGE}:latest" ], "denied")

    refute promote
    assert_empty copies
    assert_includes @output, "::warning::The registry did not give #{VERSION_IMAGE}, and #{IMAGE} has no release"
  end

  # The attestations of the index have the platform unknown/unknown and no label.
  def test_attestations_are_not_images_of_the_release
    configs = {
      "linux/amd64" => { "config" => { "Labels" => { PromoteCandidate::TREE_LABEL => TREE } } },
      "unknown/unknown" => { "config" => {} },
      "linux/arm64" => { "config" => { "Labels" => { PromoteCandidate::TREE_LABEL => TREE } } }
    }
    @runner.respond(INSPECT_TREES, JSON.generate(configs))

    assert promote
    assert_empty copies
  end
end
