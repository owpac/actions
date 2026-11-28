# Merge the pull request "chore: release YYYY.M.N", if it is ready.
#
# The pull request must be a release pull request, not a draft, CLEAN (all the checks pass), and
# on the head of main. --match-head-commit refuses a pull request that changed.
require "json"
require_relative "actions"

module MergeReleasePr
  RELEASE_TITLE_PREFIX = "chore: release "
  STATE_READ_ATTEMPTS = 5
  STATE_READ_PAUSE_SECONDS = 10

  # The open pull request of the branch release.
  ReleasePullRequest = Data.define(:number, :title, :draft, :merge_state, :head)

  module_function

  # Why the pull request must not be merged now, or nil if the merge can start.
  def refusal_reason(pull_request, head_parent:, main_head:)
    number = pull_request.number
    return "##{number} is not a release pull request: no merge." unless pull_request.title.start_with?(RELEASE_TITLE_PREFIX)
    return "##{number} is a draft: no merge." if pull_request.draft
    return "##{number} is #{pull_request.merge_state}, not CLEAN: no merge today." unless pull_request.merge_state == "CLEAN"
    # release-pr writes the pull request on the head of main. If main has a newer commit,
    # release-pr did not update the pull request yet: a merge now puts this commit in the
    # release, but in no changelog.
    return "##{number} is not on the head of main: no merge today." unless head_parent == main_head

    nil
  end

  # The open pull request of the branch release of this repository, or nil. A pull request from
  # a fork can also have a branch named release: the App must never merge it. GitHub computes the
  # merge state later: the first read after a push can give UNKNOWN, thus the function reads the
  # state again.
  def read_release_pull_request(run:)
    fields = "number,title,isDraft,mergeStateStatus,headRefOid,isCrossRepository"
    pull_requests = JSON.parse(run.call([ "gh", "pr", "list", "--head", "release", "--base", "main", "--state", "open", "--json", fields ]))
    pull_requests = pull_requests.reject { |pull_request| pull_request.fetch("isCrossRepository") }
    return nil if pull_requests.empty?

    data = pull_requests.first
    merge_state = data.fetch("mergeStateStatus")
    STATE_READ_ATTEMPTS.times do
      break unless merge_state == "UNKNOWN"

      sleep STATE_READ_PAUSE_SECONDS
      merge_state = run.call([ "gh", "pr", "view", data.fetch("number").to_s, "--json", "mergeStateStatus", "--jq", ".mergeStateStatus" ])
    end
    ReleasePullRequest.new(
      number: data.fetch("number"),
      title: data.fetch("title"),
      draft: data.fetch("isDraft"),
      merge_state: merge_state,
      head: data.fetch("headRefOid")
    )
  end

  def main
    run = Actions.runner
    repository = Actions.read_environment("REPOSITORY")
    pull_request = read_release_pull_request(run: run)
    if pull_request.nil?
      Actions.log("No release pull request.")
      return 0
    end

    head_parent = run.call([ "gh", "api", "repos/#{repository}/commits/#{pull_request.head}", "--jq", ".parents[0].sha" ])
    main_head = run.call([ "gh", "api", "repos/#{repository}/commits/main", "--jq", ".sha" ])
    reason = refusal_reason(pull_request, head_parent: head_parent, main_head: main_head)
    if reason
      Actions.warning(reason)
      return 0
    end

    run.call([ "gh", "pr", "merge", pull_request.number.to_s, "--squash", "--match-head-commit", pull_request.head ])
    Actions.log("Merged ##{pull_request.number}: #{pull_request.title}")
    0
  end
end

exit MergeReleasePr.main if $PROGRAM_NAME == __FILE__
