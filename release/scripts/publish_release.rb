# Tag the release commit, then publish the GitHub release.
#
# The notes of the release are the section of the version, and the image if the release has one.
# IMAGE gives the image: if it is empty, the release has no image. git-cliff writes this
# section after the tag, from the commits between the previous release tag and the tag of the
# version. Thus a commit that came to main after the last update of the release pull request is in
# the notes, also if CHANGELOG.md does not have it. If git-cliff gives no section for the version,
# the notes use the section of CHANGELOG.md. The script can run again: it keeps a tag or a release
# that exists. REPOSITORY and PROJECT_NAME give the configuration of git-cliff (cliff.rb).
require_relative "actions"
require_relative "cliff"

module PublishRelease
  PLATFORMS = "linux/amd64, linux/arm64"

  module_function

  # The section of a version in the changelog, without its title: the lines between the title of
  # the version and the next title of a version.
  def section_of_version(changelog, version)
    title = "## [#{version}]"
    section_lines = []
    in_section = false
    changelog.each_line(chomp: true) do |line|
      if line.start_with?(title)
        in_section = true
      elsif in_section && line.start_with?("## ")
        break
      elsif in_section
        section_lines << line
      end
    end
    section_lines.join("\n").strip
  end

  # The notes of the GitHub release: the section of the version, then the image and its platforms.
  # A release with no image (an empty image) has only the section.
  def release_notes(changelog, version:, image:)
    section = section_of_version(changelog, version)
    section = "Release #{version}." if section.empty?
    return section if image.empty?

    "#{section}\n\nDocker image: `#{image}:#{version}` (#{PLATFORMS})"
  end

  # Pushes the tag of the version on the release commit, if the tag is new.
  def tag_commit(version, commit, run:)
    run.call([ "git", "rev-parse", "-q", "--verify", "refs/tags/#{version}" ])
    Actions.log("The tag #{version} exists.")
  rescue Actions::CommandError
    run.call([ "git", "tag", version, commit ])
    run.call([ "git", "push", "origin", "refs/tags/#{version}" ])
    Actions.log("Tagged #{version}.")
  end

  # Publishes the GitHub release of the version, if the release is new.
  def publish(version, notes, run:)
    run.call([ "gh", "release", "view", version ])
    Actions.log("The release #{version} exists.")
  rescue Actions::CommandError
    run.call([ "gh", "release", "create", version, "--verify-tag", "--title", version, "--notes", notes ])
    Actions.log("Published the release #{version}.")
  end

  # The changes of the newest release tag, from the git history (git-cliff, with the configuration
  # at the path config). Empty if git-cliff fails.
  def latest_changes(config:, run:)
    run.call(Cliff.command(config, "--latest", "--strip", "all"))
  rescue Actions::CommandError => error
    Actions.warning("git-cliff did not write the changes of the release: #{error.stderr.strip}")
    ""
  end

  # A changelog with the section of the version: the changes that git-cliff writes from the git
  # history. If these changes have no section for the version, the changelog of the release commit.
  def changes_of_version(version, changelog:, config:, run:)
    changes = latest_changes(config: config, run: run)
    return changes unless section_of_version(changes, version).empty?

    Actions.warning("git-cliff gave no section for #{version}: the notes use the section of CHANGELOG.md.")
    changelog
  end

  # Tags the release commit, then publishes the release. git-cliff reads the tag of the version:
  # the tag comes first.
  def release(version:, commit:, image:, changelog:, config:, run:)
    tag_commit(version, commit, run: run)
    changes = changes_of_version(version, changelog: changelog, config: config, run: run)
    notes = release_notes(changes, version: version, image: image)
    publish(version, notes, run: run)
  end

  def main
    release(
      version: Actions.read_environment("VERSION"),
      commit: Actions.read_environment("COMMIT"),
      image: ENV.fetch("IMAGE", ""),
      changelog: File.read("CHANGELOG.md"),
      config: Cliff.config_from_environment,
      run: Actions.runner
    )
    0
  end
end

exit PublishRelease.main if $PROGRAM_NAME == __FILE__
