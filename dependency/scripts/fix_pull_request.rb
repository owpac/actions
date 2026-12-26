# Open, update and close the pull request of a fix of the dependencies, and enable its auto-merge:
# shared by the scripts of the fix workflows (bundler_audit_pull_request.rb) and by
# dependabot_merge.rb (the auto-merge only).
#
# The branch of a fix belongs to its workflow: each run writes it again from the audited commit,
# with one commit of the App, then pushes it with --force. A pull request from a fork can have a
# branch with the same name: the functions never edit it.
#
# The auto-merge uses the squash merge. GitHub merges the pull request after the required checks
# of the rulesets of the base branch.
require "time"
require_relative "../../release/scripts/actions"

module FixPullRequest
  AUTO_MERGE_HELP = "GitHub does not allow the auto-merge in this repository: enable Settings > General > Pull Requests > " \
    "Allow auto-merge. The pull request stays open: merge it yourself, or run the workflow again after the change."
  NO_REQUIRED_CHECK_HELP = "GitHub can merge the pull request at once, but the rulesets of %<base>s require no check: the " \
    "workflow does not merge before the checks. Require the checks of the project in a ruleset of %<base>s."
  BRANCH_HELP = "GitHub refuses the auto-merge: the branch of the pull request has a conflict with %<base>s, or does not " \
    "have the last commits of %<base>s (status %<status>s). Do not update the branch with the button of GitHub: the " \
    "workflow then refuses the commit of a person. Run the workflow again, or for Dependabot, comment @dependabot rebase."
  STATUS_HELP = "GitHub refuses the auto-merge: the pull request has the status %<status>s. Require the checks of the " \
    "project in a ruleset of %<base>s."

  module_function

  # Fetches branch of the remote origin into origin/<branch>. Returns false if the branch does not
  # exist. Raises Actions::CommandError for another error.
  def fetch(branch, run:)
    run.call([ "git", "fetch", "--quiet", "--depth", "1", "origin", "+refs/heads/#{branch}:refs/remotes/origin/#{branch}" ])
    true
  rescue Actions::CommandError => e
    raise unless e.stderr.include?("couldn't find remote ref")

    false
  end

  # The name of the author of the last commit of origin/<branch>. Call fetch first.
  def author(branch, run:)
    run.call([ "git", "log", "-1", "--format=%an", "origin/#{branch}" ])
  end

  # True if origin/<branch> is the commit of the checkout with only the new content of files
  # ({ path => content }): the same content for each path, and no other difference. Call fetch
  # first.
  def up_to_date?(branch, files, run:)
    return false unless files.all? { |path, content| run.call([ "git", "show", "origin/#{branch}:#{path}" ], strip: false) == content }

    run.call([ "git", "diff", "--quiet", "HEAD", "origin/#{branch}", "--", ".", *files.keys.map { |path| ":(exclude)#{path}" } ])
    true
  rescue Actions::CommandError
    false
  end

  # Commits paths on branch, from the commit of the checkout, as the bot user of the App. Then
  # pushes branch with --force. Returns the commit.
  def push(branch, paths, message, app_slug:, run:)
    Actions.use_app_identity(app_slug, run: run)
    run.call([ "git", "checkout", "--quiet", "-B", branch ])
    run.call([ "git", "add", "--", *paths ])
    run.call([ "git", "commit", "--quiet", "-m", message ])
    run.call([ "git", "push", "--quiet", "--force", "origin", branch ])
    run.call([ "git", "rev-parse", "HEAD" ])
  end

  # Updates the open pull request number of branch, or opens a pull request if number is empty.
  # Returns the number of the pull request.
  def open_or_update(branch, number, base:, title:, body:, run:)
    unless number.empty?
      run.call([ "gh", "pr", "edit", number, "--title", title, "--body", body ])
      return number
    end

    # gh pr create writes the URL of the new pull request: its last part is the number.
    url = run.call([ "gh", "pr", "create", "--base", base, "--head", branch, "--title", title, "--body", body ])
    url.lines.last.strip.split("/").last
  end

  # The time from the creation of the pull request number to now, in days: 0 if the pull request is
  # not open now, for example after a merge.
  def open_days(number, now:, run:)
    state, created_at = run.call([ "gh", "pr", "view", number, "--json", "state,createdAt", "--jq", ".state, .createdAt" ]).lines(chomp: true)
    return 0 unless state == "OPEN"

    (now - Time.iso8601(created_at)) / 86_400
  end

  # True if a ruleset of the branch base requires status checks.
  def required_checks?(base, run:)
    rules = run.call([ "gh", "api", "--paginate", "repos/{owner}/{repo}/rules/branches/#{base}", "--jq", ".[].type" ])
    rules.lines(chomp: true).include?("required_status_checks")
  end

  # Enables the auto-merge (squash) of the pull request, if its head is still head. Returns nil, or
  # the error to give if GitHub refuses the auto-merge.
  #
  # GitHub refuses the auto-merge of a pull request that it can merge at once ("clean status"). For
  # example, the checks passed before a person removed the auto-merge. The function then merges the
  # pull request, but only if a ruleset of base requires checks: with no required check, GitHub
  # gives "clean" also before the checks start.
  def enable_auto_merge(number, head:, base:, run:)
    run.call([ "gh", "pr", "merge", number, "--auto", "--squash", "--match-head-commit", head ])
    nil
  rescue Actions::CommandError => e
    return AUTO_MERGE_HELP if e.stderr.match?(/auto.?merge is not allowed/i)

    status = e.stderr[/is in (\w+) status/i, 1]&.downcase
    case status
    when nil then raise
    when "clean"
      return format(NO_REQUIRED_CHECK_HELP, base: base) unless required_checks?(base, run: run)

      run.call([ "gh", "pr", "merge", number, "--squash", "--match-head-commit", head ])
      nil
    when "dirty", "behind" then format(BRANCH_HELP, base: base, status: status)
    else format(STATUS_HELP, base: base, status: status)
    end
  end

  # Closes the open pull request of branch with a comment. With delete_branch, also deletes the
  # branch. Returns the number of the closed pull request, or nil.
  def close(branch, base:, comment:, delete_branch:, run:)
    number = Actions.open_pull_request_number(branch, base: base, run: run)
    return nil if number.empty?

    run.call([ "gh", "pr", "close", number, "--comment", comment, *("--delete-branch" if delete_branch) ])
    number
  end
end
