# The key of the files of a build, for release-docker.yml (plan_image.rb) and release-files.yml
# (plan_build.rb).
#
# The key is the SHA-256 of 2 parts:
#   - the lines of "git ls-tree -r" of the commit for the files that the build can read, except the
#     files of the input ignore-paths. The files of the build (always) stay in the key, also if a
#     list excludes them;
#   - the inputs that change the result of the build.
# A commit that changes no file of the key, for example a change of the documentation, keeps the
# key: the release pull request keeps its candidate.
#
# The files that the build can read:
#   - release-docker.yml: the files of the Docker context, except the files of .dockerignore (Docker
#     does not send them to the build);
#   - release-files.yml: all the files of the repository.
#
# The module also gives the decision to build a candidate in the release pull request
# (build_candidate?), for the 2 workflows.
require "digest"
require "json"
require_relative "actions"
require_relative "find_version"
require_relative "ignore_rules"

module BuildKey
  module_function

  # The folder of the input, relative to the root of the repository, with no ./ at the start and no
  # / at the end. An empty folder gives default.
  def folder(text, default: ".")
    folder = text.strip.delete_prefix("./").delete_suffix("/")
    folder.empty? ? default : folder
  end

  # The path of file in folder, relative to the root of the repository.
  def path_in(folder, file)
    folder == "." ? file : "#{folder}/#{file}"
  end

  # The lines of "git ls-tree -r -z" of commit for the files of the key:
  #   - each file that matches a glob of always (the syntax of FindVersion.glob_pattern);
  #   - each other file in folder, if folder_ignore (a list relative to folder) and ignore (a list
  #     relative to the root of the repository) do not exclude it.
  def entries(commit, always:, ignore:, run:, folder: ".", folder_ignore: IgnoreRules::EXCLUDES_NOTHING)
    always_patterns = always.map { |glob| FindVersion.glob_pattern(glob) }
    prefix = path_in(folder, "")
    tree = run.call([ "git", "ls-tree", "-r", "-z", "--full-tree", commit ], strip: false).b.split("\0".b)
    tree.map { |entry| entry.force_encoding(Encoding::UTF_8) }.select do |entry|
      # A file name can have bytes that are not UTF-8: the patterns read the name with these bytes
      # replaced, and the key keeps the entry as it is.
      path = entry.scrub.split("\t", 2).last
      next true if always_patterns.any? { |pattern| pattern.match?(path) }
      next false unless path.start_with?(prefix)

      !folder_ignore.excluded?(path.delete_prefix(prefix)) && !ignore.excluded?(path)
    end
  end

  # The key of the files of the build: the SHA-256 of the entries of git and of the inputs.
  def key(entries, inputs)
    Digest::SHA256.hexdigest("#{entries.join("\n")}\n#{JSON.generate(inputs)}")
  end

  # The text of a file at commit, with no change, or nil if commit has no file at path.
  def file_at(commit, path, run:)
    run.call([ "git", "show", "#{commit}:#{path}" ], strip: false)
  rescue Actions::CommandError
    nil
  end

  # True if the release pull request has a newer commit than head_sha: the run of this commit
  # builds the candidate. If GitHub does not give the head, the function gives a warning and false:
  # the run continues with its commit.
  def newer_head?(repository:, number:, head_sha:, run:)
    begin
      current_head = run.call([ "gh", "api", "repos/#{repository}/pulls/#{number}", "--jq", ".head.sha" ])
    rescue Actions::CommandError => error
      Actions.warning("GitHub did not give the head of the pull request ##{number}: #{error.stderr.strip}")
      return false
    end
    return false if current_head == head_sha

    Actions.log("The pull request has a newer commit (#{current_head}): the run of this commit builds the candidate.")
    true
  end

  # The decision to build the candidate in the release pull request: false if a newer commit is on
  # the pull request, or if the candidate of the key exists. The block finds the candidate: it
  # gives the name of the candidate, or nil.
  def build_candidate?(repository:, number:, head_sha:, run:)
    return false if newer_head?(repository: repository, number: number, head_sha: head_sha, run: run)

    candidate = yield
    return true if candidate.nil?

    message = "The candidate #{candidate} has the files of this commit: no build."
    Actions.log(message)
    Actions.write_summary(message)
    false
  end
end
