# Copy the candidate of the release pull request to the release tags.
#
# A copy from one source keeps the bytes of the index: the release has the digest of the
# candidate. If the copy is not possible, the script passes with no output copied, and the jobs
# build and merge make the image. A failed job here would invite a new run, and a new run after
# the build would change the image of a published version.
#
# Output: copied (true), only after a copy.
require_relative "actions"

module PromoteCandidate
  module_function

  # True if the registry has the image.
  def image_exists?(reference, run:)
    run.call([ "docker", "buildx", "imagetools", "inspect", reference ])
    true
  rescue Actions::CommandError
    false
  end

  # Copies the candidate to image:version and image:latest. Returns true after a copy, and false
  # if the jobs build and merge must make the image.
  def promote(image:, candidate:, version:, tree:, run:)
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

    tags = [ "#{image}:#{version}", "#{image}:latest" ]
    begin
      run.call([ "docker", "buildx", "imagetools", "create", "--tag", tags[0], "--tag", tags[1], candidate_image ])
    rescue Actions::CommandError => error
      Actions.log(error.stderr)
      Actions.warning("The copy of #{candidate_image} failed: the jobs build and merge make the image.")
      return false
    end
    Actions.log("Copied #{candidate_image} to #{tags[0]} and #{tags[1]}, with no build.")
    true
  end

  def main
    copied = promote(
      image: Actions.read_environment("IMAGE"),
      candidate: Actions.read_environment("CANDIDATE"),
      version: Actions.read_environment("VERSION"),
      tree: Actions.read_environment("TREE"),
      run: Actions.runner
    )
    Actions.write_outputs("copied" => "true") if copied
    0
  end
end

exit PromoteCandidate.main if $PROGRAM_NAME == __FILE__
