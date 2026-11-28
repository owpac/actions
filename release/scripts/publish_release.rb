# Tag the release commit, then publish the GitHub release.
#
# The notes of the release are the section of the version, and the image if the release has one.
# IMAGE gives the image: if it is empty, the release has no image. git-cliff writes this
# section after the tag, from the commits between the previous release tag and the tag of the
# version. Thus a commit that came to main after the last update of the release pull request is in
# the notes, also if CHANGELOG.md does not have it. If git-cliff gives no section for the version,
# the notes use the section of CHANGELOG.md of the release commit (COMMIT), not of the checkout:
# the checkout can be a newer commit of main. The script can run again: it keeps a tag or a release
# that exists. REPOSITORY, PROJECT_NAME and FIRST_RELEASE_AFTER_SHA give the configuration of
# git-cliff (cliff.rb).
#
# GitHub refuses the body of a release with more than 125000 characters (test of 2026-11-28). If
# the notes are too long, they give a link to CHANGELOG.md of the tag.
require_relative "actions"
require_relative "cliff"

module PublishRelease
  PLATFORMS = "linux/amd64, linux/arm64"
  # The limit of GitHub for the body of a release, in characters. The script compares the bytes: a
  # character has 1 byte or more. gh gets the body in one argument, and Linux refuses an argument
  # of more than 131072 bytes.
  RELEASE_BODY_LIMIT = 125_000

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

  # The section, then the image and its platforms. A release with no image (an empty image) has
  # only the section.
  def add_image(section, version:, image:)
    return section if image.empty?

    "#{section}\n\nDocker image: `#{image}:#{version}` (#{PLATFORMS})"
  end

  # The notes of the GitHub release: the section of the version, then the image and its platforms.
  # If the notes are too long for GitHub, the section becomes a link to CHANGELOG.md of the tag.
  def release_notes(changelog, version:, image:, repository:)
    section = section_of_version(changelog, version)
    section = "Release #{version}." if section.empty?
    notes = add_image(section, version: version, image: image)
    return notes if notes.bytesize <= RELEASE_BODY_LIMIT

    Actions.warning("The notes of #{version} have #{notes.bytesize} bytes: the release gives a link to CHANGELOG.md.")
    changelog_url = "https://github.com/#{repository}/blob/#{version}/CHANGELOG.md"
    link = "The notes are too long for a GitHub release: read the section #{version} of [CHANGELOG.md](#{changelog_url})."
    add_image(link, version: version, image: image)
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

  # The arguments of git-cliff for the changes of the version. With no after_sha, --latest: the
  # commits between the 2 newest release tags. With after_sha, all the releases from after_sha up to
  # the tag of the version: --latest replaces a range (test of 2026-11-28).
  def changes_arguments(version, after_sha:)
    range = Cliff.range_after(after_sha, version)
    range.empty? ? [ "--latest", "--strip", "all" ] : [ *range, "--strip", "all" ]
  end

  # The changes of the version, from the git history (git-cliff, with the configuration at the path
  # config). Empty if git-cliff fails.
  def version_changes(version, after_sha:, config:, run:)
    run.call(Cliff.command(config, *changes_arguments(version, after_sha: after_sha)))
  rescue Actions::CommandError => error
    Actions.warning("git-cliff did not write the changes of the release: #{error.stderr.strip}")
    ""
  end

  # A changelog with the section of the version: the changes that git-cliff writes from the git
  # history. If these changes have no section for the version, CHANGELOG.md of the release commit.
  # If the release commit has no CHANGELOG.md, an empty changelog: the tag is already pushed, and
  # the release must complete.
  def changes_of_version(version, commit:, after_sha:, config:, run:)
    changes = version_changes(version, after_sha: after_sha, config: config, run: run)
    return changes unless section_of_version(changes, version).empty?

    Actions.warning("git-cliff gave no section for #{version}: the notes use the section of CHANGELOG.md.")
    run.call([ "git", "show", "#{commit}:CHANGELOG.md" ])
  rescue Actions::CommandError => error
    Actions.warning("The release commit has no CHANGELOG.md: #{error.stderr.strip}")
    ""
  end

  # Tags the release commit, then publishes the release. git-cliff reads the tag of the version:
  # the tag comes first.
  def release(version:, commit:, image:, repository:, after_sha:, config:, run:)
    tag_commit(version, commit, run: run)
    changes = changes_of_version(version, commit: commit, after_sha: after_sha, config: config, run: run)
    notes = release_notes(changes, version: version, image: image, repository: repository)
    publish(version, notes, run: run)
  end

  def main
    release(
      version: Actions.read_environment("VERSION"),
      commit: Actions.read_environment("COMMIT"),
      image: ENV.fetch("IMAGE", ""),
      repository: Actions.read_environment("REPOSITORY"),
      after_sha: Cliff.first_release_after_sha_from_environment,
      config: Cliff.config_from_environment,
      run: Actions.runner
    )
    0
  end
end

exit PublishRelease.main if $PROGRAM_NAME == __FILE__
