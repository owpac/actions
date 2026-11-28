# Find the mode of the run of the workflow release, and the version.
#
# The modes:
#   release     a push to main with a version to release: the image goes to IMAGE
#   none        a push to main with no version to release
#   candidate   the release pull request: the image goes to CANDIDATE
#   check       each other pull request: the build checks the image
#
# Outputs: mode, version, commit, tree, package (where the build pushes) and push (true or false).
require_relative "actions"

module FindVersion
  UNRELEASED_VERSION = "0.0.0"
  RELEASE_BRANCH = "release"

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

  # Where the build pushes its image, for a mode.
  def find_build_target(mode, image:, candidate:)
    case mode
    when "release" then BuildTarget.new(package: image, push: true)
    when "candidate" then BuildTarget.new(package: candidate, push: true)
    else BuildTarget.new(package: image, push: false)
    end
  end

  def main
    run = Actions.runner
    repository = Actions.read_environment("REPOSITORY")
    version = File.read("VERSION").strip

    if Actions.read_environment("EVENT") == "push"
      # The release is the commit that wrote VERSION (the merge of "chore: release"), not the head
      # of main: GitHub can cancel the run of this commit when a newer push waits.
      commit = run.call([ "git", "log", "-1", "--format=%H", "--", "VERSION" ])
      mode = find_push_mode(version, commit, repository: repository, run: run)
      built_commit = commit
    else
      commit = Actions.read_environment("HEAD_SHA")
      mode = find_pull_request_mode(
        Actions.read_environment("HEAD_REF"),
        Actions.read_environment("HEAD_REPOSITORY"),
        repository: repository
      )
      # The checkout of a pull request is its merge with main: the build uses these files.
      built_commit = "HEAD"
    end
    # The candidate has the hash of the files (git tree), not the hash of the commit: the squash
    # merge makes a new commit on main, but with the same files as the pull request.
    tree = run.call([ "git", "rev-parse", "#{built_commit}^{tree}" ])

    target = find_build_target(
      mode,
      image: Actions.read_environment("IMAGE"),
      candidate: Actions.read_environment("CANDIDATE")
    )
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
