require_relative "test_helper"
require_relative "../scripts/merge_release_pr"

class MergeReleasePrTest < Minitest::Test
  MAIN_HEAD = "m41n"

  def pull_request(title: "chore: release 2026.11.2", draft: false, merge_state: "CLEAN")
    MergeReleasePr::ReleasePullRequest.new(number: 6, title: title, draft: draft, merge_state: merge_state, head: "h3ad")
  end

  def reason(pull_request, head_parent: MAIN_HEAD)
    MergeReleasePr.refusal_reason(pull_request, head_parent: head_parent, main_head: MAIN_HEAD)
  end

  def test_pull_request_of_a_fork_is_never_read
    runner = FakeRunner.new
    fork = { "number" => 9, "title" => "chore: release 2026.12.1", "isDraft" => false, "mergeStateStatus" => "CLEAN", "headRefOid" => "f0rk", "isCrossRepository" => true }
    own = { "number" => 6, "title" => "chore: release 2026.11.2", "isDraft" => false, "mergeStateStatus" => "CLEAN", "headRefOid" => "h3ad", "isCrossRepository" => false }
    runner.respond([ "gh", "pr", "list" ], JSON.generate([ fork, own ]))

    assert_equal 6, MergeReleasePr.read_release_pull_request(run: runner).number
  end

  def test_only_a_pull_request_of_a_fork_gives_no_pull_request
    runner = FakeRunner.new
    fork = { "number" => 9, "title" => "chore: release 2026.12.1", "isDraft" => false, "mergeStateStatus" => "CLEAN", "headRefOid" => "f0rk", "isCrossRepository" => true }
    runner.respond([ "gh", "pr", "list" ], JSON.generate([ fork ]))

    assert_nil MergeReleasePr.read_release_pull_request(run: runner)
  end

  def test_ready_pull_request_is_merged
    assert_nil reason(pull_request)
  end

  def test_other_pull_request_of_the_branch_stays
    assert_equal "#6 is not a release pull request: no merge.", reason(pull_request(title: "feat: add the menu"))
  end

  def test_draft_stays
    assert_equal "#6 is a draft: no merge.", reason(pull_request(draft: true))
  end

  def test_pull_request_with_checks_that_did_not_pass_stays
    assert_equal "#6 is BLOCKED, not CLEAN: no merge today.", reason(pull_request(merge_state: "BLOCKED"))
  end

  def test_pull_request_behind_main_stays
    assert_equal "#6 is not on the head of main: no merge today.", reason(pull_request, head_parent: "0ld")
  end
end
