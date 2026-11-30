# Plan the build of release-files.yml: the key of the files of the build, the name of the
# candidate, the builds, and the decision to build.
#
# The key is the SHA-256 of 2 parts:
#   - the lines of "git ls-tree -r" of COMMIT for the files of the build: VERSION, the release
#     workflows, the folder of the build action and the globs of PATHS (build_globs);
#   - the inputs that change the files: FILES, the names of BUILDS, CHECKSUMS_FILE and BUILD_ACTION.
#     The runners of BUILDS are not in the key: a switch of the runners keeps the candidate.
# A commit that changes no file of the build, for example a change of the documentation, keeps the
# key: the release pull request keeps its candidate.
#
# BUILDS gives one build on each line: "<name> <runner>". With no line, one build "default" runs on
# RUNNER_X64.
#
# MODE (the output of find_version.rb, with FILTER=false) decides the build:
#   check       build, with no upload, if the pull request changes a file of the build. With
#               CHECK_PULL_REQUESTS=false, no build: the project builds its files only in the
#               release pull request. CHECK_ONLY=true (the tests of owpac/actions) keeps the filter
#               and ignores CHECK_PULL_REQUESTS.
#   candidate   build, if the head of the pull request is still HEAD_SHA and if no candidate of the
#               key exists. With manual-test, the job draft of release-files.yml then converts the
#               pull request to a draft.
#   release     no build: the job release publishes the candidate
#   none        no build
#
# A build needs action.yml in the folder of the build action at COMMIT.
#
# Outputs: key, artifact (the name of the candidate), builds (the matrix, in JSON), build (true or
# false) and build-action (the folder of the build action, with no ./ at the start and no / at the
# end).
require "digest"
require "json"
require_relative "actions"
require_relative "check_files"
require_relative "find_candidate"
require_relative "find_version"

module PlanBuild
  # A name of a build: it goes into the name of an artifact.
  BUILD_NAME = /\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/
  DEFAULT_BUILD = "default"
  DEFAULT_BUILD_ACTION = ".github/actions/release-build"

  # A build of the matrix: its name and its runner.
  Build = Data.define(:name, :runner)

  module_function

  # The builds of the input builds, or one build "default" on default_runner.
  def parse_builds(text, default_runner:)
    lines = Actions.input_lines(text)
    return [ Build.new(name: DEFAULT_BUILD, runner: default_runner) ] if lines.empty?

    builds = lines.map do |line|
      name, runner, other = line.split(/\s+/, 3)
      unless BUILD_NAME.match?(name) && runner && other.nil?
        raise ArgumentError, "The line #{line.inspect} of the input builds is not correct: give \"<name> <runner>\"."
      end

      Build.new(name: name, runner: runner)
    end
    duplicates = Actions.duplicates(builds.map(&:name))
    raise ArgumentError, "The input builds gives the build #{duplicates.join(", ")} more than one time." unless duplicates.empty?

    builds
  end

  # The folder of the build action, relative to the root of the repository, with no ./ at the start
  # and no / at the end.
  def build_action_folder(build_action)
    folder = build_action.strip.delete_prefix("./").delete_suffix("/")
    folder.empty? ? DEFAULT_BUILD_ACTION : folder
  end

  # The globs of the files of the build: FindVersion::BUILD_FILES, the folder of the build action,
  # and the globs of the input build-paths.
  def build_globs(build_action, paths_text)
    FindVersion::BUILD_FILES + [ "#{build_action_folder(build_action)}/**" ] + FindVersion.parse_globs(paths_text, input: "build-paths")
  end

  # The decision to build in another pull request (mode check): true if the pull request changes a
  # file of the build. With check_pull_requests false, the project builds only in the release pull
  # request. check_only keeps the build for the tests of owpac/actions.
  def build_check?(changed_files, globs, check_only:, check_pull_requests:)
    unless check_only || check_pull_requests
      Actions.log("The input check-pull-requests is false: no build outside the release pull request.")
      return false
    end

    FindVersion.filter_check(changed_files, globs) == "check"
  end

  # The matrix of the job build, in JSON.
  def matrix(builds)
    JSON.generate("include" => builds.map { |build| { "name" => build.name, "runner" => build.runner } })
  end

  # The lines of "git ls-tree -r -z" of commit for the files that match globs.
  def build_entries(commit, globs, run:)
    patterns = globs.map { |glob| FindVersion.glob_pattern(glob) }
    entries = run.call([ "git", "ls-tree", "-r", "-z", "--full-tree", commit ]).split("\0")
    entries.select { |entry| patterns.any? { |pattern| pattern.match?(entry.split("\t", 2).last) } }
  end

  # The key of the files of the build: the SHA-256 of the entries of git and of the inputs.
  def key(entries, inputs)
    Digest::SHA256.hexdigest("#{entries.join("\n")}\n#{JSON.generate(inputs)}")
  end

  # Raises ArgumentError if commit has no action.yml (or action.yaml) in the folder of the build
  # action.
  def check_build_action(commit, folder, run:)
    found = [ "action.yml", "action.yaml" ].any? do |name|
      run.call([ "git", "cat-file", "-e", "#{commit}:#{folder}/#{name}" ])
      true
    rescue Actions::CommandError
      false
    end
    raise ArgumentError, "The folder #{folder} of the input build-action has no action.yml at the commit #{commit}." unless found
  end

  # The decision to build in a release pull request: false if a newer commit is on the pull request,
  # or if a candidate of the key exists.
  def build_candidate?(artifact, repository:, repository_id:, number:, head_sha:, run:)
    current_head = run.call([ "gh", "api", "repos/#{repository}/pulls/#{number}", "--jq", ".head.sha" ])
    if current_head != head_sha
      Actions.log("The pull request has a newer commit (#{current_head}): the run of this commit builds the files.")
      return false
    end

    candidate = FindCandidate.find(artifact, repository: repository, repository_id: repository_id, run: run)
    return true if candidate.nil?

    Actions.log("The candidate #{artifact} of the run #{candidate.run_id} has the files of this commit: no build.")
    Actions.write_summary("The candidate `#{artifact}` of the run #{candidate.run_id} has the files of this commit: no build.")
    false
  end

  def main
    run = Actions.runner
    mode = Actions.read_environment("MODE")
    version = Actions.read_environment("VERSION")
    checksums_file = ENV.fetch("CHECKSUMS_FILE", "").strip
    files = CheckFiles.parse_files(Actions.read_environment("FILES"), checksums_file: checksums_file)
    builds = parse_builds(ENV.fetch("BUILDS", ""), default_runner: Actions.read_environment("RUNNER_X64"))
    build_action = build_action_folder(ENV.fetch("BUILD_ACTION", ""))
    globs = build_globs(build_action, ENV.fetch("PATHS", ""))
    inputs = { "files" => files, "builds" => builds.map(&:name), "checksums-file" => checksums_file, "build-action" => build_action }
    commit = Actions.read_environment("COMMIT")
    build_key = key(build_entries(commit, globs, run: run), inputs)
    artifact = FindCandidate.artifact_name(version, build_key)

    # In a pull request, COMMIT is the head of the pull request.
    build = case mode
    when "check"
      build_check?(
        FindVersion.changed_files(run: run), globs,
        check_only: ENV["CHECK_ONLY"] == "true", check_pull_requests: ENV["CHECK_PULL_REQUESTS"] != "false"
      )
    when "candidate"
      build_candidate?(
        artifact,
        repository: Actions.read_environment("REPOSITORY"), repository_id: Actions.read_environment("REPOSITORY_ID").to_i,
        number: Actions.read_environment("PULL_REQUEST_NUMBER"), head_sha: commit, run: run
      )
    else false
    end
    check_build_action(commit, build_action, run: run) if build

    Actions.log("Key: #{build_key}, candidate: #{artifact}, builds: #{builds.map(&:name).join(", ")}, build: #{build}.")
    Actions.write_outputs(
      "key" => build_key, "artifact" => artifact, "builds" => matrix(builds), "build" => build, "build-action" => build_action
    )
    0
  end
end

exit PlanBuild.main if $PROGRAM_NAME == __FILE__
