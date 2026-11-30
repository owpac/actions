# Plan the build of release-docker.yml: the key of the image, and the decision to build.
#
# The key (build_key.rb) has the files of the Docker context that .dockerignore keeps, except the
# files of IGNORE_PATHS, and the input CONTEXT. As in BuildKit, <context>/Dockerfile.dockerignore
# replaces <context>/.dockerignore if it exists. The globs of IGNORE_PATHS are relative to the root
# of the repository. These files always stay in the key: VERSION, the release workflows, and the
# Dockerfile and the ignore files of the context.
#
# COMMIT is the commit that the job build builds: the release commit for a push, and the merge of
# the pull request with its base branch for a pull request.
#
# MODE (the output of find_version.rb) decides the build:
#   check       build: find_version.rb already filters the pull requests
#   candidate   build, if the head of the pull request is still HEAD_SHA and if CANDIDATE has no
#               image key-<key>. With manual-test, the job draft of release-docker.yml then
#               converts the pull request to a draft.
#   release     no build here: the job promote decides
#   none        no build
#
# Outputs: key and build (true or false).
require_relative "actions"
require_relative "build_key"
require_relative "ignore_rules"
require_relative "promote_candidate"

module PlanImage
  # The files of the context that the build reads, also if .dockerignore excludes them. Docker
  # also accepts the name "dockerfile".
  CONTEXT_FILES = [ "Dockerfile", "dockerfile", "Dockerfile.dockerignore", ".dockerignore" ].freeze
  # The ignore files of the context, in the order of BuildKit: the first file that exists applies.
  IGNORE_FILES = [ "Dockerfile.dockerignore", ".dockerignore" ].freeze

  module_function

  # The globs of the files that always stay in the key.
  def always_globs(context)
    FindVersion::BUILD_FILES + CONTEXT_FILES.map { |file| BuildKey.path_in(context, file) }
  end

  # The matcher of the ignore file of the context at commit. With no ignore file, the build reads
  # all the files of the context.
  def context_ignore(commit, context, run:)
    IGNORE_FILES.each do |name|
      path = BuildKey.path_in(context, name)
      text = BuildKey.file_at(commit, path, run: run)
      return IgnoreRules.parse(text, source: path) unless text.nil?
    end
    IgnoreRules::Matcher.new([])
  end

  # The entries of the key of the image at commit.
  def image_entries(commit, context, ignore_paths, run:)
    BuildKey.entries(
      commit,
      always: always_globs(context),
      ignore: IgnoreRules.parse(ignore_paths, source: "The input ignore-paths"),
      folder: context,
      folder_ignore: context_ignore(commit, context, run: run),
      run: run
    )
  end

  # True if the registry has the candidate. Another error than "not found" (a refused token, a
  # registry that does not answer) gives a warning and false: the job builds the candidate again.
  def candidate_exists?(candidate_image, run:)
    run.call([ "docker", "buildx", "imagetools", "inspect", candidate_image ])
    true
  rescue Actions::CommandError => error
    unless error.stderr.match?(PromoteCandidate::NOT_FOUND)
      Actions.warning("The registry did not give #{candidate_image}: #{error.stderr.strip}. The job builds the candidate again.")
    end
    false
  end

  # The decision to build in the release pull request: false if a newer commit is on the pull
  # request, or if the candidate of the key exists.
  def build_candidate?(candidate_image, repository:, number:, head_sha:, run:)
    return false if BuildKey.newer_head?(repository: repository, number: number, head_sha: head_sha, run: run)
    return true unless candidate_exists?(candidate_image, run: run)

    Actions.log("The candidate #{candidate_image} has the files of this commit: no build.")
    Actions.write_summary("The candidate `#{candidate_image}` has the files of this commit: no build.")
    false
  end

  def main
    run = Actions.runner
    mode = Actions.read_environment("MODE")
    commit = Actions.read_environment("COMMIT")
    context = BuildKey.folder(ENV.fetch("CONTEXT", ""))
    entries = image_entries(commit, context, ENV.fetch("IGNORE_PATHS", ""), run: run)
    image_key = BuildKey.key(entries, { "context" => context })

    build = case mode
    when "check" then true
    when "candidate"
      build_candidate?(
        "#{Actions.read_environment("CANDIDATE")}:key-#{image_key}",
        repository: Actions.read_environment("REPOSITORY"), number: Actions.read_environment("PULL_REQUEST_NUMBER"),
        head_sha: Actions.read_environment("HEAD_SHA"), run: run
      )
    else false
    end

    Actions.log("Key: #{image_key} (#{entries.size} files), build: #{build}.")
    Actions.write_outputs("key" => image_key, "build" => build)
    0
  end
end

exit PlanImage.main if $PROGRAM_NAME == __FILE__
