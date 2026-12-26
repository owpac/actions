require_relative "test_helper"
require_relative "../scripts/fix_pull_request"

class FixPullRequestTest < Minitest::Test
  BRANCH = "fix-branch"
  PR_LIST = [ "gh", "pr", "list" ]
  MERGE = [ "gh", "pr", "merge", "12" ]
  RULES = [ "gh", "api", "--paginate", "repos/{owner}/{repo}/rules/branches/main" ]

  def test_pull_request_of_a_fork_is_not_the_fix
    runner = FakeRunner.new
    Actions.open_pull_request_number(BRANCH, base: "main", run: runner)

    command = runner.calls.first
    assert_equal [ "gh", "pr", "list", "--head", BRANCH, "--base", "main", "--state", "open" ], command.first(9)
    assert_equal "map(select(.isCrossRepository | not)) | .[0].number // empty", command.last
  end

  def test_fetch_gets_the_branch_of_the_remote
    runner = FakeRunner.new

    assert FixPullRequest.fetch(BRANCH, run: runner)
    assert_equal "+refs/heads/#{BRANCH}:refs/remotes/origin/#{BRANCH}", runner.calls.first.last
  end

  def test_fetch_of_a_missing_branch
    runner = FakeRunner.new
    runner.fail([ "git", "fetch" ], "fatal: couldn't find remote ref refs/heads/#{BRANCH}")

    refute FixPullRequest.fetch(BRANCH, run: runner)
  end

  def test_other_error_of_the_fetch_stops_the_script
    runner = FakeRunner.new
    runner.fail([ "git", "fetch" ], "fatal: unable to access 'https://github.com/owpac/example/': The requested URL returned error: 500")

    assert_raises(Actions::CommandError) { FixPullRequest.fetch(BRANCH, run: runner) }
  end

  def test_author_of_the_last_commit
    runner = FakeRunner.new
    runner.respond([ "git", "log" ], "example-releases[bot]")

    assert_equal "example-releases[bot]", FixPullRequest.author(BRANCH, run: runner)
    assert_equal [ "git", "log", "-1", "--format=%an", "origin/#{BRANCH}" ], runner.calls.first
  end

  def test_branch_with_the_same_files_and_no_other_change_is_up_to_date
    runner = FakeRunner.new
    runner.respond([ "git", "show" ], "content\n")

    assert FixPullRequest.up_to_date?(BRANCH, { "Gemfile.lock" => "content\n" }, run: runner)
    assert_equal [ "git", "show", "origin/#{BRANCH}:Gemfile.lock" ], runner.calls.first
    assert_equal [ "git", "diff", "--quiet", "HEAD", "origin/#{BRANCH}", "--", ".", ":(exclude)Gemfile.lock" ], runner.calls.last
  end

  def test_branch_with_another_content_is_not_up_to_date
    runner = FakeRunner.new
    runner.respond([ "git", "show" ], "old content\n")

    refute FixPullRequest.up_to_date?(BRANCH, { "Gemfile.lock" => "content\n" }, run: runner)
    assert_empty runner.calls_with([ "git", "diff" ])
  end

  def test_branch_with_another_change_is_not_up_to_date
    runner = FakeRunner.new
    runner.respond([ "git", "show" ], "content\n")
    runner.fail([ "git", "diff" ], "")

    refute FixPullRequest.up_to_date?(BRANCH, { "Gemfile.lock" => "content\n" }, run: runner)
  end

  def test_branch_with_no_file_is_not_up_to_date
    runner = FakeRunner.new
    runner.fail([ "git", "show" ], "fatal: invalid object name")

    refute FixPullRequest.up_to_date?(BRANCH, { "Gemfile.lock" => "content\n" }, run: runner)
  end

  def test_push_commits_as_the_app_and_pushes_with_force
    runner = FakeRunner.new
    runner.respond([ "gh", "api" ], "123")
    runner.respond([ "git", "rev-parse", "HEAD" ], "abc123")

    assert_equal "abc123", FixPullRequest.push(BRANCH, [ "Gemfile.lock" ], "fix(deps): update rack", app_slug: "example-releases", run: runner)
    assert_equal [ "git", "config", "user.email", "123+example-releases[bot]@users.noreply.github.com" ], runner.calls_with([ "git", "config", "user.email" ]).first
    assert_equal [ "git", "checkout", "--quiet", "-B", BRANCH ], runner.calls_with([ "git", "checkout" ]).first
    assert_equal [ "git", "add", "--", "Gemfile.lock" ], runner.calls_with([ "git", "add" ]).first
    assert_equal [ "git", "push", "--quiet", "--force", "origin", BRANCH ], runner.calls_with([ "git", "push" ]).first
  end

  def test_new_pull_request_gives_its_number
    runner = FakeRunner.new
    runner.respond([ "gh", "pr", "create" ], "https://github.com/owpac/example/pull/42")

    assert_equal "42", FixPullRequest.open_or_update(BRANCH, "", base: "main", title: "t", body: "b", run: runner)
    assert_equal [ [ "gh", "pr", "create", "--base", "main", "--head", BRANCH, "--title", "t", "--body", "b" ] ], runner.calls
  end

  def test_open_pull_request_gets_the_new_title_and_body
    runner = FakeRunner.new

    assert_equal "12", FixPullRequest.open_or_update(BRANCH, "12", base: "main", title: "t", body: "b", run: runner)
    assert_equal [ [ "gh", "pr", "edit", "12", "--title", "t", "--body", "b" ] ], runner.calls
  end

  def test_open_days_of_the_pull_request
    runner = FakeRunner.new
    runner.respond([ "gh", "pr", "view", "12" ], "OPEN\n2026-12-20T10:00:00Z")

    assert_in_delta 6.5, FixPullRequest.open_days("12", now: Time.utc(2026, 12, 26, 22), run: runner)
    assert_equal [ "gh", "pr", "view", "12", "--json", "state,createdAt", "--jq", ".state, .createdAt" ], runner.calls.first
  end

  # The function merged the pull request at once: it is not open now.
  def test_merged_pull_request_has_no_open_days
    runner = FakeRunner.new
    runner.respond([ "gh", "pr", "view", "12" ], "MERGED\n2026-12-20T10:00:00Z")

    assert_equal 0, FixPullRequest.open_days("12", now: Time.utc(2026, 12, 26, 22), run: runner)
  end

  def test_ruleset_with_required_checks
    runner = FakeRunner.new
    runner.respond(RULES, "deletion\nrequired_status_checks\n")

    assert FixPullRequest.required_checks?("main", run: runner)
  end

  def test_rulesets_with_no_required_check
    runner = FakeRunner.new
    runner.respond(RULES, "deletion\npull_request\n")

    refute FixPullRequest.required_checks?("main", run: runner)
  end

  def test_auto_merge_with_the_head
    runner = FakeRunner.new

    assert_nil FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner)
    assert_equal [ "gh", "pr", "merge", "12", "--auto", "--squash", "--match-head-commit", "abc123" ], runner.calls.first
  end

  def test_repository_with_no_auto_merge_gives_the_help
    runner = FakeRunner.new
    runner.fail(MERGE, "GraphQL: Auto merge is not allowed for this repository (enablePullRequestAutoMerge)")

    assert_equal FixPullRequest::AUTO_MERGE_HELP, FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner)
  end

  # The required checks passed: GitHub refuses the auto-merge of a pull request that it can merge
  # at once, and the function merges it.
  def test_pull_request_in_clean_status_with_required_checks_merges_at_once
    runner = FakeRunner.new
    runner.respond_in_order(MERGE, [ Actions::CommandError.new(MERGE, "Pull request Pull request is in clean status"), "" ])
    runner.respond(RULES, "required_status_checks")

    assert_nil FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner)
    assert_equal [ "gh", "pr", "merge", "12", "--squash", "--match-head-commit", "abc123" ], runner.calls.last
  end

  # With no required check, GitHub gives "clean" also before the checks start.
  def test_pull_request_in_clean_status_with_no_required_check_does_not_merge
    runner = FakeRunner.new
    runner.fail(MERGE, "Pull request Pull request is in clean status")
    runner.respond(RULES, "deletion")

    assert_equal format(FixPullRequest::NO_REQUIRED_CHECK_HELP, base: "main"), FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner)
    assert_equal 1, runner.calls_with(MERGE).size
  end

  def test_pull_request_with_a_conflict_gives_the_help_of_the_branch
    runner = FakeRunner.new
    runner.fail(MERGE, "GraphQL: Pull request Pull request is in dirty status (enablePullRequestAutoMerge)")

    assert_equal format(FixPullRequest::BRANCH_HELP, base: "main", status: "dirty"), FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner)
  end

  # No required check, and other checks that run or fail.
  def test_pull_request_in_unstable_status_gives_the_help
    runner = FakeRunner.new
    runner.fail(MERGE, "GraphQL: Pull request Pull request is in unstable status (enablePullRequestAutoMerge)")

    assert_equal format(FixPullRequest::STATUS_HELP, base: "main", status: "unstable"), FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner)
    assert_equal 1, runner.calls.size
  end

  def test_other_error_of_the_merge_stops_the_script
    runner = FakeRunner.new
    runner.fail(MERGE, "HTTP 502")

    assert_raises(Actions::CommandError) { FixPullRequest.enable_auto_merge("12", head: "abc123", base: "main", run: runner) }
  end

  def test_close_deletes_the_branch
    runner = FakeRunner.new
    runner.respond(PR_LIST, "12")

    assert_equal "12", FixPullRequest.close(BRANCH, base: "main", comment: "Not necessary.", delete_branch: true, run: runner)
    assert_equal [ "gh", "pr", "close", "12", "--comment", "Not necessary.", "--delete-branch" ], runner.calls.last
  end

  def test_close_can_keep_the_branch
    runner = FakeRunner.new
    runner.respond(PR_LIST, "12")
    FixPullRequest.close(BRANCH, base: "main", comment: "Not necessary.", delete_branch: false, run: runner)

    assert_equal [ "gh", "pr", "close", "12", "--comment", "Not necessary." ], runner.calls.last
  end

  def test_close_with_no_pull_request_does_nothing
    runner = FakeRunner.new
    runner.respond(PR_LIST, "")

    assert_nil FixPullRequest.close(BRANCH, base: "main", comment: "Not necessary.", delete_branch: true, run: runner)
    assert_empty runner.calls_with([ "gh", "pr", "close" ])
  end
end
