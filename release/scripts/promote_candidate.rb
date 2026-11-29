# Give the image of the files of the release to the tag of the version: keep an earlier image, or
# copy the candidate of the release pull request.
#
# IMAGE:<version> can exist before the copy: an earlier run gave this image, then a later job of
# this run failed. A new run never changes the digest of this image, if it has the files of the
# release. The tag latest comes later: the job latest gives it after the job publish
# (tag_latest.rb).
#
# A copy from one source keeps the bytes of the index: the release has the digest of the
# candidate. If the copy is not possible (the first release of the package, no candidate, an error
# of the copy), the script passes with no output ready: the jobs build and merge make the image.
#
# Output: ready (true) if IMAGE:<version> has the image of the files of the release.
require "json"
require_relative "actions"

module PromoteCandidate
  TREE_LABEL = "com.owpac.source-tree"
  # The error of docker buildx imagetools inspect for a tag that does not exist, also in a package
  # that does not exist (test of 2026-11-28).
  NOT_FOUND = /: not found$/
  # After another error (a registry that does not answer, a refused token), the script reads the
  # image again: READ_ATTEMPTS reads in total, READ_PAUSE_SECONDS between 2 reads.
  READ_ATTEMPTS = 3
  READ_PAUSE_SECONDS = 10

  module_function

  # True if the registry has the image.
  def image_exists?(reference, run:)
    run.call([ "docker", "buildx", "imagetools", "inspect", reference ])
    true
  rescue Actions::CommandError
    false
  end

  # The values of the label com.owpac.source-tree in the platform images of reference, or nil if
  # the registry has no image with this reference. After another error, the function reads the image
  # again (READ_ATTEMPTS in total, pause between 2 reads). Then it raises Actions::CommandError: the
  # job fails, and no job changes the image.
  def image_trees(reference, run:, pause:)
    attempt = 1
    begin
      output = run.call([ "docker", "buildx", "imagetools", "inspect", "--format", "{{json .Image}}", reference ])
    rescue Actions::CommandError => error
      return nil if error.stderr.match?(NOT_FOUND)
      raise if attempt >= READ_ATTEMPTS

      Actions.warning("The registry did not give #{reference} (read #{attempt} of #{READ_ATTEMPTS}): #{error.stderr.strip}")
      attempt += 1
      pause.call
      retry
    end
    configs = JSON.parse(output)
    # An image of one platform gives its configuration. An index gives one configuration for each
    # platform: an attestation has the platform unknown/unknown and no label.
    return [ configs.dig("config", "Labels", TREE_LABEL) ] if configs.key?("config")

    configs.reject { |platform, _config| platform.start_with?("unknown") }.values.map { |config| config.dig("config", "Labels", TREE_LABEL) }.uniq
  end

  # True if version_image has the files tree: the job keeps this image. If the image has other
  # files, it is the image of a release that did not complete, with the same version number: the
  # function gives a warning and returns false, and the copy or the build replaces the image.
  def version_ready?(version_image, tree, run:, pause:)
    trees = image_trees(version_image, run: run, pause: pause)
    return false if trees.nil?

    if trees == [ tree ]
      Actions.log("#{version_image} has the files #{tree} of the release: the job keeps its digest, with no copy and no build.")
      return true
    end
    files = trees.map { |value| value || "(no label)" }.join(", ")
    Actions.warning("#{version_image} has the files #{files}, not #{tree}: it is the image of a release " \
                    "that did not complete. The job replaces it.")
    false
  end

  # Gives the image of the files tree to image:version. Returns true if image:version has this
  # image, and false if the jobs build and merge must make the image. pause is a callable: the tests
  # give a fake.
  def promote(image:, candidate:, version:, tree:, run:, pause: -> { sleep READ_PAUSE_SECONDS })
    version_image = "#{image}:#{version}"
    return true if version_ready?(version_image, tree, run: run, pause: pause)

    candidate_image = "#{candidate}:tree-#{tree}"
    # A copy cannot create a package: GHCR refuses it (403). The first release of a package thus
    # builds its image.
    unless image_exists?("#{image}:latest", run: run)
      Actions.log("#{image} has no release yet: the jobs build and merge make the first image.")
      return false
    end
    unless image_exists?(candidate_image, run: run)
      Actions.log("No candidate #{candidate_image}: the jobs build and merge make the image.")
      return false
    end

    begin
      run.call([ "docker", "buildx", "imagetools", "create", "--tag", version_image, candidate_image ])
    rescue Actions::CommandError => error
      Actions.log(error.stderr)
      Actions.warning("The copy of #{candidate_image} failed: the jobs build and merge make the image.")
      return false
    end
    Actions.log("Copied #{candidate_image} to #{version_image}, with no build. The job latest gives latest after the job publish.")
    true
  end

  def main
    ready = promote(
      image: Actions.read_environment("IMAGE"),
      candidate: Actions.read_environment("CANDIDATE"),
      version: Actions.read_environment("VERSION"),
      tree: Actions.read_environment("TREE"),
      run: Actions.runner
    )
    Actions.write_outputs("ready" => "true") if ready
    0
  end
end

exit PromoteCandidate.main if $PROGRAM_NAME == __FILE__
