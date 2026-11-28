# The configuration of git-cliff for the changelog and the notes of the releases.
#
# release/cliff.toml is a template. The scripts write a copy of it for the project that calls the
# workflow: the name of the project replaces @PROJECT_NAME@, the GitHub repository (owner/name)
# replaces @REPOSITORY@, and the input first-release-after-sha replaces @FIRST_RELEASE_AFTER_SHA@.
# Each call of git-cliff gives this copy with --config: the project has no cliff.toml of its own.
# Without --config, git-cliff uses its default settings, with no error.
#
# Environment:
#   REPOSITORY                the GitHub repository of the project (owner/name)
#   PROJECT_NAME              the name of the project in the changelog. If it is empty, the scripts
#                             use the name of the repository.
#   FIRST_RELEASE_AFTER_SHA   a full commit SHA (optional). The first release lists only the
#                             commits after this commit, and one line for the older git history.
#   RUNNER_TEMP               the folder of the copy
require_relative "actions"

module Cliff
  TEMPLATE = File.expand_path("../cliff.toml", __dir__)
  PLACEHOLDER = /@[A-Z_]+@/
  FULL_SHA = /\A\h{40}\z/

  module_function

  # The name of the project: the given name, or the name of the repository without its owner. A
  # run of a schedule has no github.event.repository: the workflow cannot give the name itself.
  def project_name(name, repository)
    name = name.to_s.strip
    name.empty? ? repository.split("/").last : name
  end

  # The value of the input first-release-after-sha: a full commit SHA, or an empty text. Raises
  # ArgumentError for another value: a short SHA can become ambiguous later.
  def first_release_after_sha(value)
    value = value.to_s.strip
    return value if value.empty? || FULL_SHA.match?(value)

    raise ArgumentError, "The input first-release-after-sha must be a full commit SHA (40 hexadecimal characters), not #{value.inspect}"
  end

  # The value of the input first-release-after-sha, from the environment of the workflow.
  def first_release_after_sha_from_environment
    first_release_after_sha(ENV.fetch("FIRST_RELEASE_AFTER_SHA", ""))
  end

  # The range of commits for git-cliff: the commits after after_sha up to last, or no range (all the
  # commits) if after_sha is empty. Each release tag comes after after_sha: the range has all the
  # releases.
  def range_after(after_sha, last)
    after_sha.empty? ? [] : [ "#{after_sha}..#{last}" ]
  end

  # The range of commits of one release, up to last: the commits after the previous release tag.
  # With no previous release tag, the range of the first release (range_after). git-cliff reads
  # the previous release tag at the start of a range: the line of the older history shows only in
  # the first release.
  def release_range(previous, after_sha, last)
    previous ? [ "#{previous}..#{last}" ] : range_after(after_sha, last)
  end

  # A Markdown link to CHANGELOG.md of the GitHub repository (owner/name), at the git reference ref.
  # The body guards of the scripts give it in place of notes that are too long.
  def changelog_link(repository, ref)
    "[CHANGELOG.md](https://github.com/#{repository}/blob/#{ref}/CHANGELOG.md)"
  end

  # The template with the name of the project, its repository and the input
  # first-release-after-sha. Raises ArgumentError if a placeholder stays.
  def fill(template, name:, repository:, first_release_after_sha: "")
    config = template.gsub("@PROJECT_NAME@", name).gsub("@REPOSITORY@", repository)
    config = config.gsub("@FIRST_RELEASE_AFTER_SHA@", first_release_after_sha)
    placeholder = config[PLACEHOLDER]
    raise ArgumentError, "The template of git-cliff has an unknown placeholder: #{placeholder}" if placeholder

    config
  end

  # Writes the configuration of the project in folder, and returns its path.
  def write_config(folder, name:, repository:, first_release_after_sha: "")
    path = File.join(folder, "cliff.toml")
    File.write(path, fill(File.read(TEMPLATE), name: name, repository: repository, first_release_after_sha: first_release_after_sha))
    path
  end

  # Writes the configuration of the project from the environment of the workflow, and returns its
  # path. first_release_after_sha is the value of first_release_after_sha_from_environment.
  def config_from_environment(first_release_after_sha:)
    repository = Actions.read_environment("REPOSITORY")
    name = project_name(ENV.fetch("PROJECT_NAME", ""), repository)
    write_config(Actions.read_environment("RUNNER_TEMP"), name: name, repository: repository, first_release_after_sha: first_release_after_sha)
  end

  # The git-cliff command with the configuration of the project.
  def command(config, *arguments)
    [ "git", "cliff", "--config", config, *arguments ]
  end
end
