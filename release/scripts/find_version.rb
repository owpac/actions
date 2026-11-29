# Find the mode of the run of a release workflow, and the version.
#
# The modes:
#   release     a push to main with a version to release: the image goes to IMAGE
#   none        a push to main with no version to release, or a pull request that changes no
#               file of the build
#   candidate   the release pull request: the image goes to CANDIDATE
#   check       each other pull request: the build checks the image or the files
#
# A project starts the workflow for each pull request, with no filter paths. In mode check, the
# script compares the files of the pull request with the files of the build. If no file matches,
# the mode is none: the workflow builds nothing. The release pull request always gives the mode
# candidate.
#
# KIND gives the files of the build:
#   docker      (the default) IMAGE_FILES and the globs of PATHS (one glob on each line)
#   files       the files of release-files.yml: BUILD_FILES, the folder BUILD_ACTION of the build
#               action of the project, and the globs of PATHS (the input build-paths)
# CHECK_PULL_REQUESTS=false gives the mode none to each pull request in mode check: the project
# builds its files only in the release pull request.
#
# CHECK_ONLY=true gives the mode check to each pull request, also the release pull request, and
# the mode none to a push: the tests of owpac/actions push no image and release nothing. A push to
# another branch than main, and each other event, give the mode none.
# IMAGE and CANDIDATE are optional: a release with no image gives no package.
#
# Outputs: mode, version, commit, tree, package (where the build pushes) and push (true or false).
require_relative "actions"

module FindVersion
  UNRELEASED_VERSION = "0.0.0"
  RELEASE_BRANCH = "release"
  MAIN_BRANCH = "main"
  # The files that change the image or its start, relative to the root of the repository:
  #   - the files that the Dockerfile reads before COPY . . (the build of the gems);
  #   - the files that only the start of the image reads: the production settings, and the schemas
  #     that db:prepare loads in the databases of the cache, the queue and the cable. The tests of
  #     a project run in the environment test, with one database: they do not read these files;
  #   - VERSION and the release workflows of the project.
  IMAGE_FILES = [
    "Dockerfile",
    ".dockerignore",
    "Gemfile",
    "Gemfile.lock",
    "vendor/**",
    "bin/docker-entrypoint",
    "config/environments/production.rb",
    "config/database.yml",
    "config/puma.rb",
    "config/cable.yml",
    "config/cache.yml",
    "config/queue.yml",
    "config/recurring.yml",
    "db/*_schema.rb",
    "VERSION",
    ".github/workflows/release*.yml"
  ].freeze

  # The files of the build of release-files.yml, with the folder of the build action: VERSION and
  # the release workflows of the project.
  BUILD_FILES = [ "VERSION", ".github/workflows/release*.yml" ].freeze
  DEFAULT_BUILD_ACTION = ".github/actions/release-build"

  # Where the build of a run pushes its image. push is false when the build only checks it.
  BuildTarget = Data.define(:package, :push)

  module_function

  # The mode of a push to main: "release" or "none".
  #
  # The tag of a released version points to the commit that wrote VERSION. The release is
  # complete when the GitHub release exists, because the job publish creates it last. Raises
  # Actions::CommandError if GitHub cannot read the release.
  def find_push_mode(version, release_commit, repository:, run:)
    if version == UNRELEASED_VERSION
      Actions.log("main has no version yet: no release.")
      return "none"
    end

    begin
      tag_commit = run.call([ "git", "rev-parse", "-q", "--verify", "refs/tags/#{version}^{commit}" ])
    rescue Actions::CommandError
      Actions.log("The version #{version} has no tag: release it.")
      return "release"
    end

    if tag_commit != release_commit
      Actions.log("The version #{version} is already released: no release.")
      return "none"
    end

    begin
      run.call([ "gh", "api", "repos/#{repository}/releases/tags/#{version}", "--silent" ])
    rescue Actions::CommandError => error
      raise unless error.stderr.include?("HTTP 404")

      Actions.log("The tag #{version} has no GitHub release: finish its release.")
      return "release"
    end
    Actions.log("The version #{version} is already released: no release.")
    "none"
  end

  # The mode of a pull request: "candidate" for the branch release of the repository, else
  # "check". A fork can also have a branch named release.
  def find_pull_request_mode(head_branch, head_repository, repository:)
    release_branch = head_branch == RELEASE_BRANCH
    same_repository = head_repository == repository
    release_branch && same_repository ? "candidate" : "check"
  end

  # The regular expression of a glob, as in the filter paths of GitHub: * gives each character
  # except /, ** gives each character, and ? gives one character except /. "**/" also gives no
  # folder: "docs/**/*.md" gives "docs/a.md".
  def glob_pattern(glob)
    source = glob.scan(%r{\*\*/|\*\*|\*|\?|[^*?]+}).map do |part|
      case part
      when "**/" then "(?:.*/)?"
      when "**" then ".*"
      when "*" then "[^/]*"
      when "?" then "[^/]"
      else Regexp.escape(part)
      end
    end
    Regexp.new("\\A#{source.join}\\z")
  end

  # The globs of an input: one glob on each line. The empty lines and the lines that start with #
  # have no effect. A glob with ! or [ gives a warning: glob_pattern reads these characters as
  # text.
  def parse_globs(text, input: "paths")
    globs = text.each_line(chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
    globs.select { |glob| glob.match?(/[!\[]/) }.each do |glob|
      Actions.warning("The glob #{glob.inspect} of the input #{input} has ! or [: the filter reads these characters as text.")
    end
    globs
  end

  # The folder of the build action of release-files.yml, relative to the root of the repository,
  # with no ./ at the start and no / at the end.
  def build_action_folder(build_action)
    folder = build_action.strip.delete_prefix("./").delete_suffix("/")
    folder.empty? ? DEFAULT_BUILD_ACTION : folder
  end

  # The globs of the files of the build of release-files.yml: BUILD_FILES, the folder of the build
  # action, and the globs of the input build-paths.
  def build_globs(build_action, paths_text)
    BUILD_FILES + [ "#{build_action_folder(build_action)}/**" ] + parse_globs(paths_text, input: "build-paths")
  end

  # The globs of the files of the build for KIND (docker or files).
  def globs_for(kind, paths_text:, build_action:)
    case kind
    when "docker" then IMAGE_FILES + parse_globs(paths_text)
    when "files" then build_globs(build_action, paths_text)
    else raise ArgumentError, "KIND must be docker or files, not #{kind.inspect}."
    end
  end

  # The kind of the event of the run: :main_push for a push to main, :pull_request, or :other.
  def event_kind(event, ref)
    return :main_push if event == "push" && ref == "refs/heads/#{MAIN_BRANCH}"
    return :pull_request if event == "pull_request"

    :other
  end

  # The changed files that match a glob.
  def image_files(changed_files, globs)
    patterns = globs.map { |glob| glob_pattern(glob) }
    changed_files.select { |file| patterns.any? { |pattern| pattern.match?(file) } }
  end

  # The mode none for a pull request in mode check if the project builds only in the release pull
  # request (check_pull_requests false). check_only keeps the mode check: the tests of
  # owpac/actions build in each pull request.
  def skip_check(mode, check_only:, check_pull_requests:)
    return mode unless mode == "check" && !check_only && !check_pull_requests

    Actions.log("The input check-pull-requests is false: no build outside the release pull request.")
    "none"
  end

  # The mode of a pull request in mode check: "check" if it changes a file of the build, else
  # "none".
  def filter_check(changed_files, globs)
    matched_files = image_files(changed_files, globs)
    if matched_files.empty?
      Actions.log("The pull request changes no file of the build: no build.")
      return "none"
    end

    Actions.log("The pull request changes files of the build: #{matched_files.first(5).join(", ")}.")
    "check"
  end

  # Where the build pushes its image, for a mode. With no image, the build pushes nothing.
  def find_build_target(mode, image:, candidate:)
    return BuildTarget.new(package: image, push: false) if image.empty?

    case mode
    when "release" then BuildTarget.new(package: image, push: true)
    when "candidate" then BuildTarget.new(package: candidate, push: true)
    else BuildTarget.new(package: image, push: false)
    end
  end

  def main
    run = Actions.runner
    repository = Actions.read_environment("REPOSITORY")
    check_only = ENV["CHECK_ONLY"] == "true"
    version = File.read("VERSION").strip

    case event_kind(Actions.read_environment("EVENT"), Actions.read_environment("REF"))
    when :main_push
      # The release is the commit that wrote VERSION (the merge of "chore: release"), not the head
      # of main: GitHub can cancel the run of this commit when a newer push waits.
      commit = run.call([ "git", "log", "-1", "--format=%H", "--", "VERSION" ])
      Actions.log("Check only: no release.") if check_only
      mode = check_only ? "none" : find_push_mode(version, commit, repository: repository, run: run)
      built_commit = commit
    when :other
      Actions.warning("Only a push to #{MAIN_BRANCH} and a pull request can build or release: no build.")
      commit = run.call([ "git", "rev-parse", "HEAD" ])
      mode = "none"
      built_commit = commit
    else
      commit = Actions.read_environment("HEAD_SHA")
      mode = if check_only
        "check"
      else
        find_pull_request_mode(Actions.read_environment("HEAD_REF"), Actions.read_environment("HEAD_REPOSITORY"), repository: repository)
      end
      mode = skip_check(mode, check_only: check_only, check_pull_requests: ENV["CHECK_PULL_REQUESTS"] != "false")
      # The checkout of a pull request is its merge with the base branch: the build uses these
      # files, and HEAD^1 is the base branch.
      if mode == "check"
        # --no-renames: a file that moves gives its old path and its new path.
        changed_files = run.call([ "git", "diff", "--name-only", "--no-renames", "HEAD^1", "HEAD" ]).lines(chomp: true)
        globs = globs_for(ENV.fetch("KIND", "docker"), paths_text: ENV.fetch("PATHS", ""), build_action: ENV.fetch("BUILD_ACTION", ""))
        mode = filter_check(changed_files, globs)
      end
      built_commit = "HEAD"
    end
    # The candidate has the hash of the files (git tree), not the hash of the commit: the squash
    # merge makes a new commit on main, but with the same files as the pull request.
    tree = run.call([ "git", "rev-parse", "#{built_commit}^{tree}" ])

    target = find_build_target(mode, image: ENV.fetch("IMAGE", ""), candidate: ENV.fetch("CANDIDATE", ""))
    Actions.log("Mode: #{mode}, version: #{version}, package: #{target.package}.")
    Actions.write_outputs(
      "mode" => mode,
      "version" => version,
      "commit" => commit,
      "tree" => tree,
      "package" => target.package,
      "push" => target.push
    )
    0
  end
end

exit FindVersion.main if $PROGRAM_NAME == __FILE__
