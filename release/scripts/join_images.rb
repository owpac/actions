# Join the images of the 2 platforms in one tag.
#
# The jobs build push the image of each platform by digest, and give the digest as the name of an
# empty file in DIGESTS. A release gets IMAGE:<version>: the job latest gives IMAGE:latest after
# the job publish (tag_latest.rb). The release pull request gets its candidate,
# CANDIDATE:tree-<tree>.
require_relative "actions"

module JoinImages
  PLATFORM_COUNT = 2

  module_function

  # The package that has the digests, and the tags of the joined image. Raises ArgumentError for
  # a mode that pushes no image.
  def target_tags(mode, image:, candidate:, version:, tree:)
    case mode
    when "release" then [ image, [ "#{image}:#{version}" ] ]
    when "candidate" then [ candidate, [ "#{candidate}:tree-#{tree}" ] ]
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
    package, tags = target_tags(
      Actions.read_environment("MODE"),
      image: Actions.read_environment("IMAGE"),
      candidate: Actions.read_environment("CANDIDATE"),
      version: Actions.read_environment("VERSION"),
      tree: Actions.read_environment("TREE")
    )
    digests = digests_in(Actions.read_environment("DIGESTS"))
    begin
      command = join_command(package, tags, digests)
    rescue ArgumentError => error
      return Actions.error(error.message)
    end

    Actions.log(Actions.run(command))
    Actions.log(Actions.run([ "docker", "buildx", "imagetools", "inspect", tags.first ]))
    0
  end
end

exit JoinImages.main if $PROGRAM_NAME == __FILE__
