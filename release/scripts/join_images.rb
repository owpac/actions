# Join the images of the 2 platforms in one tag.
#
# The jobs build push the image of each platform by digest, and give the digest as the name of an
# empty file in DIGESTS. A release gets IMAGE:<version>: the job latest gives IMAGE:latest after
# the job publish (tag_latest.rb). The release pull request gets its candidate, CANDIDATE:key-<key>.
# The summary of the job gives the command to pull the candidate.
require_relative "actions"
require_relative "promote_candidate"

module JoinImages
  PLATFORM_COUNT = 2

  module_function

  # The package that has the digests, and the tags of the joined image. Raises ArgumentError for
  # a mode that pushes no image.
  def target_tags(mode, image:, candidate:, version:, key:)
    case mode
    when "release" then [ image, [ "#{image}:#{version}" ] ]
    when "candidate" then [ candidate, [ "#{candidate}:#{PromoteCandidate.candidate_tag(key)}" ] ]
    else raise ArgumentError, "The mode #{mode.inspect} pushes no image"
    end
  end

  # The command that joins the digests (without "sha256:") under the tags. Raises ArgumentError if
  # a platform is missing: a release must never publish an image with a missing platform.
  def join_command(package, tags, digests)
    unless digests.size == PLATFORM_COUNT
      raise ArgumentError, "#{digests.size} digests, not #{PLATFORM_COUNT}. Run the 2 jobs build again."
    end

    command = [ "docker", "buildx", "imagetools", "create" ]
    tags.each { |tag| command += [ "--tag", tag ] }
    command + digests.sort.map { |digest| "#{package}@sha256:#{digest}" }
  end

  # The digests in folder: the names of its files. Empty if the folder does not exist: the download
  # of the artifacts found no digest.
  def digests_in(folder)
    Dir.exist?(folder) ? Dir.children(folder) : []
  end

  def main
    mode = Actions.read_environment("MODE")
    package, tags = target_tags(
      mode,
      image: Actions.read_environment("IMAGE"),
      candidate: Actions.read_environment("CANDIDATE"),
      version: Actions.read_environment("VERSION"),
      key: Actions.read_environment("KEY")
    )
    digests = digests_in(Actions.read_environment("DIGESTS"))
    begin
      command = join_command(package, tags, digests)
    rescue ArgumentError => error
      return Actions.error(error.message)
    end

    Actions.log(Actions.run(command))
    Actions.log(Actions.run([ "docker", "buildx", "imagetools", "inspect", tags.first ]))
    Actions.write_summary(summary(tags.first)) if mode == "candidate"
    0
  end

  # The summary of the candidate: the command to pull it, for a test by a person (manual-test).
  def summary(reference)
    "Pull the candidate: `docker pull #{reference}`"
  end
end

exit JoinImages.main if $PROGRAM_NAME == __FILE__
