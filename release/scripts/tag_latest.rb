# Give the tag latest to the image of the published version.
#
# The job latest runs after the job publish: latest never points to a version with no git tag and
# no GitHub release. A copy from one source keeps the bytes of the index: IMAGE:latest gets the
# digest of IMAGE:<version>. If a release tag after the version exists (a new run of a job of an
# older release), the script does not change latest.
#
# Environment: IMAGE, VERSION, REPOSITORY and GH_TOKEN. The script reads the tags with the API of
# GitHub: the job needs no checkout of the project.
require_relative "actions"
require_relative "release_tags"

module TagLatest
  module_function

  # Gives image:latest the digest of image:version, if version is the newest release tag. Returns
  # the exit code of the script.
  def tag_latest(image:, version:, tags:, run:)
    newest = ReleaseTags.newest(tags)
    return Actions.error("No release tag: the job publish pushes the tag of the version first.") if newest.nil?

    unless newest == version
      Actions.warning("The newest release is #{newest}, not #{version}: #{image}:latest does not change.")
      return 0
    end

    run.call([ "docker", "buildx", "imagetools", "create", "--tag", "#{image}:latest", "#{image}:#{version}" ])
    Actions.log("#{image}:latest has the digest of #{image}:#{version}.")
    Actions.log(run.call([ "docker", "buildx", "imagetools", "inspect", "#{image}:latest" ]))
    0
  end

  def main
    run = Actions.runner
    begin
      tags = ReleaseTags.from_github(Actions.read_environment("REPOSITORY"), run: run)
    rescue Actions::CommandError => error
      return Actions.error("GitHub did not give the tags: #{error.stderr.strip} Run the job latest again.")
    end
    tag_latest(image: Actions.read_environment("IMAGE"), version: Actions.read_environment("VERSION"), tags: tags, run: run)
  end
end

exit TagLatest.main if $PROGRAM_NAME == __FILE__
