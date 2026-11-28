require_relative "test_helper"
require_relative "../scripts/join_images"

class JoinImagesTest < Minitest::Test
  IMAGE = "ghcr.io/owpac/example"
  CANDIDATE = "ghcr.io/owpac/example-candidate"

  def target_tags(mode)
    JoinImages.target_tags(mode, image: IMAGE, candidate: CANDIDATE, version: "2026.11.2", tree: "9f8e7d")
  end

  def test_release_gets_the_version_and_latest
    assert_equal [ IMAGE, [ "#{IMAGE}:2026.11.2", "#{IMAGE}:latest" ] ], target_tags("release")
  end

  def test_candidate_gets_the_hash_of_the_files
    assert_equal [ CANDIDATE, [ "#{CANDIDATE}:tree-9f8e7d" ] ], target_tags("candidate")
  end

  def test_check_mode_pushes_no_image
    error = assert_raises(ArgumentError) { target_tags("check") }
    assert_includes error.message, %("check" pushes no image)
  end

  def test_join_command_gives_the_tags_and_the_2_digests
    command = JoinImages.join_command(IMAGE, [ "#{IMAGE}:latest" ], [ "bbb", "aaa" ])

    assert_equal [ "docker", "buildx", "imagetools", "create", "--tag", "#{IMAGE}:latest", "#{IMAGE}@sha256:aaa", "#{IMAGE}@sha256:bbb" ], command
  end

  def test_join_command_refuses_a_missing_platform
    error = assert_raises(ArgumentError) { JoinImages.join_command(IMAGE, [ "#{IMAGE}:latest" ], [ "aaa" ]) }
    assert_includes error.message, "1 digests, not 2"
  end
end
