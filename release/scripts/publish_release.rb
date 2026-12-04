# Tag the release commit, then publish the GitHub release.
#
# The notes of the release are the section of the version, and the image if the release has one
# (IMAGE: if it is empty, the release has no image). FILES_DIRECTORY gives the candidate of
# release-files.yml: its files go into the release, and the notes give the SHA-256 of each file
# (see check_files.rb). git-cliff writes this section after the tag,
# from the commits between the previous release tag and the tag of the version. Thus a commit that
# came to main after the last update of the release pull request is in the notes, also if
# CHANGELOG.md does not have it. If git-cliff gives no section for the version, the notes use the
# section of CHANGELOG.md of the release commit (COMMIT): the checkout can be a newer commit of main.
#
# The script can run again: it keeps a tag or a release that exists. Each release starts as a
# draft: the script uploads the files of the release (if it has files), then publishes the release.
# A new run keeps a draft that an earlier run made, uploads the files again, then publishes it.
# REPOSITORY, PROJECT_NAME and FIRST_RELEASE_AFTER_SHA give the configuration of git-cliff
# (cliff.rb).
require_relative "actions"
require_relative "check_files"
require_relative "cliff"
require_relative "release_tags"

module PublishRelease
  PLATFORMS = "linux/amd64, linux/arm64"
  # GitHub refuses the body of a release with more than 125000 characters (test of 2026-11-28). The
  # script compares the bytes: a character has 1 byte or more, and Linux refuses an argument of gh
  # with more than 131072 bytes. Longer notes become a link to CHANGELOG.md of the tag.
  RELEASE_BODY_LIMIT = 125_000

  module_function

  # The section of a version in the changelog, without its title: the lines between the title of
  # the version and the next title of a version. The title is "## [v<version>]", or "## [<version>]"
  # in a changelog of an older template.
  def section_of_version(changelog, version)
    title = /\A## \[v?#{Regexp.escape(version)}\]/
    section_lines = []
    in_section = false
    changelog.each_line(chomp: true) do |line|
      if line.match?(title)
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

  # The text, then the files of the release with their SHA-256 (entries of the manifest). A release
  # with no files has only the text.
  def add_files(text, files)
    return text if files.empty?

    lines = files.map { |file| "- `#{file.name}`: SHA-256 `#{file.sha256}`" }
    "#{text}\n\nFiles:\n\n#{lines.join("\n")}"
  end

  # The text, then the image and the files of the release.
  def add_details(text, version:, image:, files:)
    add_files(add_image(text, version: version, image: image), files)
  end

  # The notes of the GitHub release: the section of the version, then the image and its platforms,
  # then the files. If the notes are too long for GitHub, the section becomes a link to CHANGELOG.md
  # of the tag.
  def release_notes(changelog, version:, image:, repository:, files: [])
    section = section_of_version(changelog, version)
    section = "Release #{version}." if section.empty?
    notes = add_details(section, version: version, image: image, files: files)
    return notes if notes.bytesize <= RELEASE_BODY_LIMIT

    Actions.warning("The notes of #{version} have #{notes.bytesize} bytes: the release gives a link to CHANGELOG.md.")
    link = "The notes are too long for a GitHub release: read the section #{version} of #{Cliff.changelog_link(repository, version)}."
    add_details(link, version: version, image: image, files: files)
  end

  # The refusal of a tag of a GitHub App with no permission workflows. GitHub compares the workflow
  # files of the tagged commit with the files of the default branch: if a commit after the release
  # commit changes a workflow file, the tag "changes" this file. GITHUB_TOKEN cannot have this
  # permission, and the API of the tags and of the releases gives the same refusal (test of
  # 2026-12-04). A token of the App of the releases with this permission pushes the tag.
  WORKFLOWS_REFUSAL = "without `workflows` permission"

  # Pushes the tag of the version on the release commit, if the tag is new.
  def tag_commit(version, commit, run:)
    run.call([ "git", "rev-parse", "-q", "--verify", "refs/tags/#{version}" ])
    Actions.log("The tag #{version} exists.")
  rescue Actions::CommandError
    run.call([ "git", "tag", version, commit ])
    push_tag(version, commit, run: run)
    Actions.log("Tagged #{version}.")
  end

  # Pushes the local tag of the version. If GitHub refuses the tag because of the permission
  # workflows, the error gives the recovery. The script stops after each error of the push.
  def push_tag(version, commit, run:)
    run.call([ "git", "push", "origin", "refs/tags/#{version}" ])
  rescue Actions::CommandError => error
    if error.stderr.include?(WORKFLOWS_REFUSAL)
      Actions.error("GitHub refused the tag #{version}: a commit on main after the release commit changes a workflow " \
                    "file. The token of the job has no permission workflows. Push the tag with SSH, or with a token " \
                    "that has the scope workflow: git push origin #{commit}:refs/tags/#{version}. Then run the " \
                    "failed jobs again. To prevent this error, give release-app-client-id and the secret " \
                    "RELEASE_APP_PRIVATE_KEY to the workflow: see \"GitHub refuses the tag\" in the README of " \
                    "owpac/actions.")
    end
    raise
  end

  # The state of the GitHub release of the version: :missing, :draft or :published. Raises
  # Actions::CommandError if GitHub cannot read the release.
  def release_state(version, run:)
    draft = run.call([ "gh", "release", "view", version, "--json", "isDraft", "--jq", ".isDraft" ])
    draft == "true" ? :draft : :published
  rescue Actions::CommandError => error
    raise unless error.stderr.include?("release not found")

    :missing
  end

  # Publishes the GitHub release of the version, with the files of paths: a draft release first,
  # then the upload of the files (if paths is not empty), then the publication. Thus the published
  # release always has all its files. A published release stays as it is. A draft of an earlier
  # run keeps its notes.
  def publish(version, notes, run:, paths: [])
    case release_state(version, run: run)
    when :published
      Actions.log("The release #{version} exists.")
      return
    when :missing
      run.call([ "gh", "release", "create", version, "--draft", "--verify-tag", "--title", version, "--notes", notes ])
      Actions.log("Created the draft release #{version}.")
    else
      Actions.log("The draft release #{version} of an earlier run exists: the script completes it.")
    end
    unless paths.empty?
      run.call([ "gh", "release", "upload", version, *paths, "--clobber" ])
      Actions.log("Uploaded #{paths.size} files to the draft release #{version}.")
    end
    run.call([ "gh", "release", "edit", version, "--draft=false" ])
    Actions.log("Published the release #{version}.")
  end

  # The changes that git-cliff writes from the git history, for the commits of range, with the
  # configuration at the path config. Empty if git-cliff fails.
  def git_cliff_changes(range:, config:, run:)
    run.call(Cliff.command(config, *range, "--strip", "all"))
  rescue Actions::CommandError => error
    Actions.warning("git-cliff did not write the changes of the release: #{error.stderr.strip}")
    ""
  end

  # CHANGELOG.md of the release commit. Empty if the commit has no CHANGELOG.md: the tag is already
  # pushed, and the release must complete.
  def changelog_of_commit(commit, run:)
    run.call([ "git", "show", "#{commit}:CHANGELOG.md" ])
  rescue Actions::CommandError => error
    Actions.warning("The release commit has no CHANGELOG.md: #{error.stderr.strip}")
    ""
  end

  # A changelog with the section of the version: the changes that git-cliff writes for range. If
  # these changes have no section for the version, CHANGELOG.md of the release commit.
  def changes_of_version(version, commit:, range:, config:, run:)
    changes = git_cliff_changes(range: range, config: config, run: run)
    return changes unless section_of_version(changes, version).empty?

    Actions.warning("git-cliff gave no section for #{version}: the notes use the section of CHANGELOG.md.")
    changelog_of_commit(commit, run: run)
  end

  # Tags the release commit, then publishes the release. git-cliff reads the tag of the version:
  # the tag comes first. The range starts at the release tag before the version, also in a new run
  # of an older release. ReleaseTags.previous refuses a version that is not YYYY.M.N, before the tag.
  # files_directory is the candidate of release-files.yml, or empty for a release with no files.
  def release(version:, commit:, image:, repository:, after_sha:, config:, run:, files_directory: "")
    files = files_directory.empty? ? [] : CheckFiles.read_manifest(files_directory)
    paths = files.map { |file| File.join(files_directory, CheckFiles::FILES_FOLDER, file.name) }
    previous = ReleaseTags.previous(ReleaseTags.from_git(run: run), version)
    range = Cliff.release_range(previous, after_sha, version)
    tag_commit(version, commit, run: run)
    changes = changes_of_version(version, commit: commit, range: range, config: config, run: run)
    notes = release_notes(changes, version: version, image: image, repository: repository, files: files)
    publish(version, notes, run: run, paths: paths)
  end

  def main
    after_sha = Cliff.first_release_after_sha_from_environment
    release(
      version: Actions.read_environment("VERSION"),
      commit: Actions.read_environment("COMMIT"),
      image: ENV.fetch("IMAGE", ""),
      repository: Actions.read_environment("REPOSITORY"),
      after_sha: after_sha,
      config: Cliff.config_from_environment(first_release_after_sha: after_sha),
      run: Actions.runner,
      files_directory: ENV.fetch("FILES_DIRECTORY", "")
    )
    0
  end
end

exit PublishRelease.main if $PROGRAM_NAME == __FILE__
