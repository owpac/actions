# Plan the build of release-files.yml: the key of the files of the build, the name of the
# candidate, the builds, and the decision to build.
#
# The key is the SHA-256 of 2 parts:
#   - the lines of "git ls-tree -r" of COMMIT for the files of the build: VERSION, the release
#     workflows, the folder of the build action and the globs of PATHS (FindVersion.build_globs);
#   - the inputs that change the files: FILES, the names of BUILDS, CHECKSUMS_FILE and BUILD_ACTION.
#     The runners of BUILDS are not in the key: a switch of the runners keeps the candidate.
# A commit that changes no file of the build, for example a change of the documentation, keeps the
# key: the release pull request keeps its candidate.
#
# BUILDS gives one build on each line: "<name> <runner>". With no line, one build "default" runs on
# RUNNER_X64.
#
# MODE (the output of find_version.rb) decides the build:
#   check       build, with no upload
#   candidate   build, if the head of the pull request is still HEAD_SHA and if no candidate of the
#               key exists. With MANUAL_TEST=true, the script converts the pull request to a draft
#               before the build.
#   release     no build: the job release publishes the candidate
#   none        no build
#
# Outputs: key, artifact (the name of the candidate), builds (the matrix, in JSON) and build (true or
# false).
require "digest"
require "json"
require_relative "actions"
require_relative "find_candidate"
require_relative "find_version"

module PlanBuild
  # A name of a file of the release: no folder, and no dot at the start.
  FILE_NAME = /\A[A-Za-z0-9_+-][A-Za-z0-9._+-]*\z/
  # A name of a build: it goes into the name of an artifact.
  BUILD_NAME = /\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/
  DEFAULT_BUILD = "default"

  # A build of the matrix: its name and its runner.
  Build = Data.define(:name, :runner)

  module_function

  # The names of the input files. Raises ArgumentError for an empty list, a name with a folder, or
  # a name that is 2 times in the list.
  def parse_files(text, checksums_file:)
    names = text.each_line(chomp: true).map(&:strip).reject(&:empty?)
    raise ArgumentError, "The input files gives no file." if names.empty?

    (names + [ checksums_file ].reject(&:empty?)).each do |name|
      raise ArgumentError, "The file name #{name.inspect} is not correct: give a name with no folder." unless FILE_NAME.match?(name)
    end
    duplicates = names.tally.select { |_name, count| count > 1 }.keys
    raise ArgumentError, "The input files gives #{duplicates.join(", ")} more than one time." unless duplicates.empty?
    raise ArgumentError, "The input checksums-file #{checksums_file} is also in the input files." if names.include?(checksums_file)

    names
  end

  # The builds of the input builds, or one build "default" on default_runner.
  def parse_builds(text, default_runner:)
    lines = text.each_line(chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
    return [ Build.new(name: DEFAULT_BUILD, runner: default_runner) ] if lines.empty?

    builds = lines.map do |line|
      name, runner, other = line.split(/\s+/, 3)
      unless BUILD_NAME.match?(name) && runner && other.nil?
        raise ArgumentError, "The line #{line.inspect} of the input builds is not correct: give \"<name> <runner>\"."
      end

      Build.new(name: name, runner: runner)
    end
    duplicates = builds.map(&:name).tally.select { |_name, count| count > 1 }.keys
    raise ArgumentError, "The input builds gives the build #{duplicates.join(", ")} more than one time." unless duplicates.empty?

    builds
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

  # The decision to build in a release pull request: false if a newer commit is on the pull request,
  # or if a candidate of the key exists.
  def build_candidate?(artifact, repository:, number:, head_sha:, run:)
    current_head = run.call([ "gh", "api", "repos/#{repository}/pulls/#{number}", "--jq", ".head.sha" ])
    if current_head != head_sha
      Actions.log("The pull request has a newer commit (#{current_head}): the run of this commit builds the files.")
      return false
    end

    candidate = FindCandidate.find(artifact, repository: repository, run: run)
    return true if candidate.nil?

    Actions.log("The candidate #{artifact} of the run #{candidate.run_id} has the files of this commit: no build.")
    Actions.write_summary("The candidate `#{artifact}` of the run #{candidate.run_id} has the files of this commit: no build.")
    false
  end

  # Converts the pull request to a draft, if it is not a draft.
  def convert_to_draft(number, run:)
    if run.call([ "gh", "pr", "view", number, "--json", "isDraft", "--jq", ".isDraft" ]) == "true"
      Actions.log("The pull request ##{number} is already a draft.")
      return
    end

    run.call([ "gh", "pr", "ready", "--undo", number ])
    Actions.log("Converted the pull request ##{number} to a draft: test the files of the new build, then mark it as ready for review.")
  end

  def main
    run = Actions.runner
    mode = Actions.read_environment("MODE")
    version = Actions.read_environment("VERSION")
    checksums_file = ENV.fetch("CHECKSUMS_FILE", "").strip
    files = parse_files(Actions.read_environment("FILES"), checksums_file: checksums_file)
    builds = parse_builds(ENV.fetch("BUILDS", ""), default_runner: Actions.read_environment("RUNNER_X64"))
    build_action = FindVersion.build_action_folder(ENV.fetch("BUILD_ACTION", ""))
    globs = FindVersion.build_globs(build_action, ENV.fetch("PATHS", ""))
    inputs = { "files" => files, "builds" => builds.map(&:name), "checksums-file" => checksums_file, "build-action" => build_action }
    build_key = key(build_entries(Actions.read_environment("COMMIT"), globs, run: run), inputs)
    artifact = FindCandidate.artifact_name(version, build_key)

    build = case mode
    when "check" then true
    when "candidate"
      number = Actions.read_environment("PULL_REQUEST_NUMBER")
      repository = Actions.read_environment("REPOSITORY")
      build_candidate?(artifact, repository: repository, number: number, head_sha: Actions.read_environment("HEAD_SHA"), run: run)
    else false
    end
    convert_to_draft(Actions.read_environment("PULL_REQUEST_NUMBER"), run: run) if build && mode == "candidate" && ENV["MANUAL_TEST"] == "true"

    Actions.log("Key: #{build_key}, candidate: #{artifact}, builds: #{builds.map(&:name).join(", ")}, build: #{build}.")
    Actions.write_outputs("key" => build_key, "artifact" => artifact, "builds" => matrix(builds), "build" => build)
    0
  end
end

exit PlanBuild.main if $PROGRAM_NAME == __FILE__
