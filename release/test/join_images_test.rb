require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/join_images"

class JoinImagesTest < Minitest::Test
  IMAGE = "ghcr.io/owpac/example"
  CANDIDATE = "ghcr.io/owpac/example-candidate"

  def target_tags(mode)
    JoinImages.target_tags(mode, image: IMAGE, candidate: CANDIDATE, version: "2026.11.2", key: "9f8e7d")
  end

  # latest comes after the job publish (tag_latest.rb).
  def test_release_gets_only_the_version
    assert_equal [ IMAGE, [ "#{IMAGE}:2026.11.2" ] ], target_tags("release")
  end

  def test_candidate_gets_the_key
    assert_equal [ CANDIDATE, [ "#{CANDIDATE}:key-9f8e7d" ] ], target_tags("candidate")
  end

  def test_summary_gives_the_command_to_pull_the_candidate
    assert_equal "Pull the candidate: `docker pull #{CANDIDATE}:key-9f8e7d`", JoinImages.summary("#{CANDIDATE}:key-9f8e7d")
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

  def test_digests_are_the_names_of_the_files
    Dir.mktmpdir do |folder|
      File.write(File.join(folder, "aaa"), "")
      File.write(File.join(folder, "bbb"), "")

      assert_equal [ "aaa", "bbb" ], JoinImages.digests_in(folder).sort
    end
  end

  # The download of the artifacts found no digest: the folder does not exist.
  def test_missing_folder_gives_no_digest_and_the_error_of_the_platforms
    Dir.mktmpdir do |folder|
      digests = JoinImages.digests_in(File.join(folder, "digests"))

      assert_empty digests
      error = assert_raises(ArgumentError) { JoinImages.join_command(IMAGE, [ "#{IMAGE}:2026.11.2" ], digests) }
      assert_includes error.message, "0 digests, not 2"
    end
  end
end
