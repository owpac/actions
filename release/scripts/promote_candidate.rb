# Copy the candidate of the release pull request to the tag of the version.
#
# A copy from one source keeps the bytes of the index: the release has the digest of the
# candidate. The tag latest comes later: the job latest gives it after the job publish
# (tag_latest.rb).
#
# IMAGE:<version> can exist before the copy: an earlier run gave this image, then a later job of
# this run failed. The label com.owpac.source-tree of the image gives its files:
#   - the files of the release: the script keeps the image. A new run never changes the digest of
#     the version;
#   - other files: the image of a release that did not complete, with the same version number. The
#     script gives a warning, and the copy or the build replaces the image.
#
# If the copy is not possible (the first release of the package, no candidate, an error of the
# copy), the script passes with no output ready: the jobs build and merge make the image. If the
# registry cannot give IMAGE:<version> and IMAGE:latest exists, the script stops with an error, and
# no job changes the image.
#
# Output: ready (true) if IMAGE:<version> has the image of the files of the release.
require "json"
require_relative "actions"

module PromoteCandidate
  TREE_LABEL = "com.owpac.source-tree"
  # The error of docker buildx imagetools inspect for a tag that does not exist, also in a package
  # that does not exist (test of 2026-11-28).
  NOT_FOUND = /: not found$/

  module_function

  # True if the registry has the image.
  def image_exists?(reference, run:)
    run.call([ "docker", "buildx", "imagetools", "inspect", reference ])
    true
  rescue Actions::CommandError
    false
  end

  # The values of the label com.owpac.source-tree in the platform images of reference, or nil if
  # the registry has no image with this reference. Raises Actions::CommandError for another error.
  def image_trees(reference, run:)
    output = run.call([ "docker", "buildx", "imagetools", "inspect", "--format", "{{json .Image}}", reference ])
    configs = JSON.parse(output)
    # An index gives one configuration for each platform. An attestation has the platform
    # unknown/unknown and no label. An image of one platform gives its configuration only.
    configs = configs.key?("config") ? [ configs ] : configs.reject { |platform, _config| platform.start_with?("unknown") }.values
    configs.map { |config| config.dig("config", "Labels", TREE_LABEL) }.uniq
  rescue Actions::CommandError => error
    raise unless error.stderr.match?(NOT_FOUND)

    nil
  end

  # The trees of image:version, or nil if the version has no image. If the registry gives another
  # error and image:latest does not exist, the package can be new: the registry can refuse to read
  # a package that does not exist. The function then returns nil, and the first build makes the
  # image. If image:latest exists, the function raises the error.
  def version_trees(image, version, run:)
    image_trees("#{image}:#{version}", run: run)
  rescue Actions::CommandError => error
    raise if image_exists?("#{image}:latest", run: run)

    Actions.warning("The registry did not give #{image}:#{version}, and #{image} has no release: #{error.stderr.strip}")
    nil
  end

  # True if image:version has the files tree: the job keeps this image. If the image has other
  # files, the function gives a warning and returns false: the copy or the build replaces the image.
  def version_ready?(image, version, tree, run:)
    version_image = "#{image}:#{version}"
    trees = version_trees(image, version, run: run)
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
  # image, and false if the jobs build and merge must make the image.
  def promote(image:, candidate:, version:, tree:, run:)
    version_image = "#{image}:#{version}"
    return true if version_ready?(image, version, tree, run: run)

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
