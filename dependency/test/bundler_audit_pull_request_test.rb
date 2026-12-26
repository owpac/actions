require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/bundler_audit_fix"
require_relative "../scripts/bundler_audit_pull_request"

class BundlerAuditPullRequestTest < Minitest::Test
  include CaptureOutput

  BRANCH = "bundler-audit-fix"
  APP_SLUG = "example-releases"
  NOW = Time.utc(2026, 12, 26, 12)
  PR_LIST = [ "gh", "pr", "list" ]
  OLD_LOCKFILE = <<~LOCK
    GIT
      remote: https://github.com/example/tool.git
      revision: 0123456
      specs:
        tool (1.0.0)

    GEM
      remote: https://rubygems.org/
      specs:
        puma (8.1.2)
          nio4r (~> 2.0)
        nio4r (2.7.5)

    PLATFORMS
      x86_64-linux

    DEPENDENCIES
      puma
      tool!

    CHECKSUMS
      puma (8.1.2) sha256=0000
  LOCK
  NEW_LOCKFILE = OLD_LOCKFILE.gsub("puma (8.1.2)", "puma (8.2.1)").gsub("sha256=0000", "sha256=1111")
  UPDATES = [ [ "puma", "8.1.2", "8.2.1" ] ].freeze
  # OLD_LOCKFILE with nokogiri on 2 platforms.
  PLATFORM_LOCKFILE = OLD_LOCKFILE.sub("    nio4r (2.7.5)\n", "    nio4r (2.7.5)\n    nokogiri (1.19.7-aarch64-linux)\n    nokogiri (1.19.7-x86_64-linux)\n")

  def finding(gem, version, id)
    BundlerAudit::Finding.new(gem: gem, version: version, id: id, url: "https://example.com/#{id}", title: "A problem in #{gem}", patched_versions: [])
  end

  # result.json as the job audit writes it.
  def result(state: "fixed", fixed: [ finding("puma", "8.1.2", "GHSA-1") ], remaining: [], insecure_sources: [])
    JSON.parse(JSON.generate(BundlerAuditFix::Result.new(state: state, fixed: fixed, remaining: remaining, insecure_sources: insecure_sources).to_h))
  end

  def test_title_of_one_gem
    fixed = [ finding("puma", "8.1.2", "GHSA-1"), finding("puma", "8.1.2", "GHSA-2") ]

    assert_equal "fix(deps): update puma from 8.1.2 to 8.2.1 for 2 security advisories", BundlerAuditPullRequest.title(result(fixed: fixed), UPDATES)
  end

  def test_title_of_one_advisory
    assert_equal "fix(deps): update puma from 8.1.2 to 8.2.1 for 1 security advisory", BundlerAuditPullRequest.title(result, UPDATES)
  end

  # nio4r has no advisory: it is not in the title.
  def test_title_of_two_gems
    fixed = [ finding("puma", "8.1.2", "GHSA-1"), finding("rdoc", "8.1.0", "GHSA-2"), finding("rdoc", "8.1.0", "GHSA-3") ]
    updates = [ [ "nio4r", "2.7.5", "2.8.0" ], [ "puma", "8.1.2", "8.2.1" ], [ "rdoc", "8.1.0", "8.2.0" ] ]

    assert_equal "fix(deps): update puma and rdoc for 3 security advisories", BundlerAuditPullRequest.title(result(fixed: fixed), updates)
  end

  def test_title_of_three_gems
    fixed = [ finding("a", "1", "GHSA-1"), finding("b", "1", "GHSA-2"), finding("c", "1", "GHSA-3") ]
    updates = [ [ "a", "1", "2" ], [ "b", "1", "2" ], [ "c", "1", "2" ] ]

    assert_equal "fix(deps): update 3 gems for 3 security advisories", BundlerAuditPullRequest.title(result(fixed: fixed), updates)
  end

  def test_body_gives_the_updates_and_the_fixed_advisories
    body = BundlerAuditPullRequest.body(result, UPDATES + [ [ "old", "1.0", nil ] ], base: "main")

    assert_includes body, "the gems of main"
    assert_includes body, "| puma | 8.1.2 | 8.2.1 |"
    assert_includes body, "| old | 1.0 | (removed) |"
    assert_includes body, "- puma 8.1.2: [GHSA-1](https://example.com/GHSA-1) A problem in puma"
    refute_includes body, "that stay"
  end

  def test_body_gives_the_advisories_and_the_sources_that_stay
    remaining = [ finding("rack", "3.0.0", "GHSA-9") ]
    body = BundlerAuditPullRequest.body(result(state: "partial", remaining: remaining, insecure_sources: [ "http://gems.example.com/" ]), UPDATES, base: "main")

    assert_includes body, "that stay:\n\n- rack 3.0.0: [GHSA-9](https://example.com/GHSA-9) A problem in rack"
    assert_includes body, "- Insecure source: http://gems.example.com/. Use https."
    assert_includes body, BundlerAuditPullRequest::REMAINING_HELP
  end

  # The ignore file of bundler-audit cannot ignore a source: no help about the ignore file.
  def test_insecure_source_gets_no_help_about_the_ignore_file
    text = BundlerAuditPullRequest.remaining_text(result(state: "partial", insecure_sources: [ "http://gems.example.com/" ]))

    refute_includes text, BundlerAuditPullRequest::REMAINING_HELP
  end

  def test_new_versions_are_a_fix
    assert_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE)
  end

  def test_new_platform_is_a_fix
    assert_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE.sub("  x86_64-linux\n", "  aarch64-linux\n  x86_64-linux\n"))
  end

  # A new version can have a gem for a platform, with no gem for the platform ruby.
  def test_new_version_for_a_platform_is_a_fix
    assert_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, OLD_LOCKFILE.sub("    puma (8.1.2)\n", "    puma (8.2.1-x86_64-linux)\n"))
  end

  def test_older_version_for_a_new_platform_is_not_a_fix
    refusal = BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, OLD_LOCKFILE.sub("    puma (8.1.2)\n", "    puma (8.0.0-x86_64-linux)\n"))

    assert_includes refusal, "older versions: puma"
  end

  # The order of the lines cannot hide an older version on one platform.
  def test_older_version_on_one_platform_is_not_a_fix
    new_lockfile = PLATFORM_LOCKFILE.sub(
      "    nokogiri (1.19.7-aarch64-linux)\n    nokogiri (1.19.7-x86_64-linux)\n",
      "    nokogiri (1.10.0-x86_64-linux)\n    nokogiri (1.19.7-aarch64-linux)\n"
    )

    assert_includes BundlerAuditPullRequest.lockfile_refusal(PLATFORM_LOCKFILE, new_lockfile), "older versions: nokogiri"
  end

  # A second line of the same gem and platform cannot hide an older version.
  def test_older_version_in_a_second_line_is_not_a_fix
    new_lockfile = PLATFORM_LOCKFILE.sub("    nokogiri (1.19.7-x86_64-linux)\n", "    nokogiri (1.10.0-x86_64-linux)\n    nokogiri (1.19.7-x86_64-linux)\n")

    assert_includes BundlerAuditPullRequest.lockfile_refusal(PLATFORM_LOCKFILE, new_lockfile), "older versions: nokogiri"
  end

  # Bundler reads these lines, but the script cannot: they can hide an older version or a new gem.
  def test_lines_of_specs_that_the_script_cannot_read_are_not_a_fix
    [ "    nio4r (2.5.0)\r\n", "    nio4r (2.5.0)!\n", "    nio4r (2.5.0 )\n" ].each do |line|
      refusal = BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE.sub("    nio4r (2.7.5)\n", line))

      assert_includes refusal, "lines that the script cannot read", line.inspect
    end
  end

  def test_new_source_is_not_a_fix
    refute_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE.sub("https://rubygems.org/", "https://gems.example.com/"))
  end

  def test_new_dependency_is_not_a_fix
    refute_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE.sub("  puma\n", "  puma\n  other\n"))
  end

  def test_new_git_revision_is_not_a_fix
    refute_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE.sub("revision: 0123456", "revision: 6543210"))
  end

  # A new gem in the specs, also as a dependency of an updated gem.
  def test_new_gem_is_not_a_fix
    new_lockfile = NEW_LOCKFILE.sub("      nio4r (~> 2.0)\n", "      evil (>= 0)\n      nio4r (~> 2.0)\n    evil (1.0)\n")

    assert_equal "The fix adds new gems: evil. #{BundlerAuditPullRequest::NEW_GEM_HELP}", BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, new_lockfile)
  end

  def test_older_version_is_not_a_fix
    refusal = BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, NEW_LOCKFILE.sub("nio4r (2.7.5)", "nio4r (2.5.0)"))

    assert_includes refusal, "older versions: nio4r"
  end

  def test_removed_gem_is_a_fix
    new_lockfile = NEW_LOCKFILE.sub("      nio4r (~> 2.0)\n", "").sub("    nio4r (2.7.5)\n", "")

    assert_nil BundlerAuditPullRequest.lockfile_refusal(OLD_LOCKFILE, new_lockfile)
  end

  # A runner for process: the branch has a commit of the App, and the pull request is new.
  def fix_runner(open_number: "12")
    runner = FakeRunner.new
    runner.respond(PR_LIST, open_number)
    runner.respond([ "gh", "pr", "create" ], "https://github.com/owpac/example/pull/42")
    runner.respond([ "gh", "pr", "view" ], "OPEN\n2026-12-26T05:37:00Z")
    runner.respond([ "git", "log" ], "#{APP_SLUG}[bot]")
    runner
  end

  # Runs process in a temporary folder with the old Gemfile.lock. Returns the exit code, the
  # Gemfile.lock of the folder, and the standard output.
  def process(result, runner, new_lockfile: NEW_LOCKFILE)
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        File.write("Gemfile.lock", OLD_LOCKFILE)
        code = nil
        output = standard_output do
          code = BundlerAuditPullRequest.process(result, old_lockfile: OLD_LOCKFILE, new_lockfile: new_lockfile, base: "main", app_slug: APP_SLUG, run: runner, now: NOW)
        end
        [ code, File.read("Gemfile.lock"), output ]
      end
    end
  end

  def test_clean_closes_the_pull_request
    runner = fix_runner
    code, _lockfile, output = process(result(state: "clean", fixed: []), runner)

    assert_equal 0, code
    assert_equal [ [ "gh", "pr", "close", "12", "--comment", "bundler-audit finds no advisory in main now: this fix is not necessary.", "--delete-branch" ] ],
      runner.calls_with([ "gh", "pr", "close" ])
    assert_includes output, "closed the pull request #12"
  end

  # The pull request keeps the commit of the person: the branch stays.
  def test_close_keeps_a_branch_with_a_commit_of_a_person
    runner = fix_runner
    runner.respond([ "git", "log" ], "A Person")
    process(result(state: "clean", fixed: []), runner)

    refute_includes runner.calls_with([ "gh", "pr", "close" ]).first, "--delete-branch"
  end

  def test_unknown_state_stops_the_script
    runner = fix_runner
    code, _lockfile, output = process(result.merge("state" => "merge"), runner)

    assert_equal 1, code
    assert_empty runner.calls
    assert_includes output, "::error::result.json has an unknown state: \"merge\"."
  end

  # The open pull request comes from an older commit: the default branch does not need it now.
  def test_unchanged_closes_the_old_pull_request_and_fails
    runner = fix_runner
    code, _lockfile, output = process(result(state: "unchanged", fixed: [], remaining: [ finding("rack", "3.0.0", "GHSA-9") ]), runner, new_lockfile: OLD_LOCKFILE)

    assert_equal 1, code
    assert_equal 1, runner.calls_with([ "gh", "pr", "close", "12" ]).size
    assert_empty runner.calls_with([ "git", "push" ])
    assert_includes output, "::error::No update of the gems removes an advisory."
  end

  def test_unchanged_with_only_an_insecure_source_gives_the_source
    code, _lockfile, output = process(result(state: "unchanged", fixed: [], insecure_sources: [ "http://gems.example.com/" ]), fix_runner, new_lockfile: OLD_LOCKFILE)

    assert_equal 1, code
    assert_includes output, "::error::Gemfile.lock has insecure sources: http://gems.example.com/. Use https in the Gemfile."
  end

  # The script reads the versions of the 2 files, not the state of result.json.
  def test_fix_with_no_change_of_the_lockfile_is_unchanged
    runner = fix_runner
    code, _lockfile, output = process(result, runner, new_lockfile: OLD_LOCKFILE)

    assert_equal 1, code
    assert_empty runner.calls_with([ "git", "push" ])
    assert_includes output, "::error::result.json does not agree with Gemfile.lock: the state is fixed"
  end

  def test_fix_with_no_fixed_advisory_is_unchanged
    runner = fix_runner
    code, _lockfile, output = process(result(fixed: []), runner)

    assert_equal 1, code
    assert_empty runner.calls_with([ "git", "push" ])
    assert_includes output, "::error::result.json does not agree with Gemfile.lock"
  end

  def test_fixed_pushes_the_new_lockfile_and_opens_the_pull_request
    runner = fix_runner(open_number: "")
    runner.respond([ "git", "rev-parse", "HEAD" ], "abc123")
    code, lockfile, _output = process(result, runner)

    assert_equal 0, code
    assert_equal NEW_LOCKFILE, lockfile
    assert_equal 1, runner.calls_with(PR_LIST).size
    assert_equal 1, runner.calls_with([ "git", "push" ]).size
    assert_includes runner.calls_with([ "gh", "pr", "create" ]).first, "fix(deps): update puma from 8.1.2 to 8.2.1 for 1 security advisory"
    assert_equal [ "gh", "pr", "merge", "42", "--auto", "--squash", "--match-head-commit", "abc123" ], runner.calls_with([ "gh", "pr", "merge" ]).first
  end

  # The branch already has the new Gemfile.lock: no push, thus the checks do not start again.
  def test_pull_request_up_to_date_gets_no_push
    runner = fix_runner
    runner.respond([ "git", "show" ], NEW_LOCKFILE)
    runner.respond([ "git", "rev-parse", "origin/#{BRANCH}" ], "def456")
    code, lockfile, output = process(result, runner)

    assert_equal 0, code
    assert_equal OLD_LOCKFILE, lockfile
    assert_empty runner.calls_with([ "git", "push" ])
    assert_equal 1, runner.calls_with([ "gh", "pr", "edit", "12" ]).size
    assert_equal [ "gh", "pr", "merge", "12", "--auto", "--squash", "--match-head-commit", "def456" ], runner.calls_with([ "gh", "pr", "merge" ]).first
    assert_includes output, "no push"
  end

  # The default branch has a new commit: the script writes the branch again.
  def test_branch_with_another_change_gets_a_push
    runner = fix_runner
    runner.respond([ "git", "show" ], NEW_LOCKFILE)
    runner.fail([ "git", "diff" ], "")
    code, _lockfile, _output = process(result, runner)

    assert_equal 0, code
    assert_equal 1, runner.calls_with([ "git", "push" ]).size
  end

  def test_branch_with_a_commit_of_a_person_gets_no_push
    runner = fix_runner
    runner.respond([ "git", "log" ], "A Person")
    code, _lockfile, output = process(result, runner)

    assert_equal 1, code
    assert_empty runner.calls_with([ "git", "push" ])
    assert_empty runner.calls_with([ "gh", "pr", "edit" ])
    assert_includes output, "::error::The last commit of the branch bundler-audit-fix is a commit of A Person"
  end

  def test_missing_branch_gets_a_push
    runner = fix_runner(open_number: "")
    runner.fail([ "git", "fetch" ], "couldn't find remote ref")
    code, _lockfile, _output = process(result, runner)

    assert_equal 0, code
    assert_empty runner.calls_with([ "git", "log" ])
    assert_equal 1, runner.calls_with([ "git", "push" ]).size
  end

  def test_partial_fails_after_the_pull_request
    runner = fix_runner
    code, _lockfile, output = process(result(state: "partial", remaining: [ finding("rack", "3.0.0", "GHSA-9") ]), runner)

    assert_equal 1, code
    assert_equal 1, runner.calls_with([ "git", "push" ]).size
    assert_equal 1, runner.calls_with([ "gh", "pr", "merge" ]).size
    assert_includes output, "::error::Advisories or insecure sources stay after the update"
  end

  # For example, a check fails with the new version: the auto-merge waits.
  def test_pull_request_open_for_more_than_3_days_fails
    runner = fix_runner
    runner.respond([ "gh", "pr", "view" ], "OPEN\n2026-12-22T05:37:00Z")
    code, _lockfile, output = process(result, runner)

    assert_equal 1, code
    assert_equal 1, runner.calls_with([ "gh", "pr", "merge" ]).size
    assert_includes output, "::error::The pull request #12 is open for more than 3 days"
  end

  # The pull request was open for 4 days with no auto-merge, and its checks passed: the script
  # merges it, with no error.
  def test_old_pull_request_that_the_script_merges_gives_no_error
    runner = fix_runner
    runner.respond_in_order([ "gh", "pr", "merge" ], [ Actions::CommandError.new([], "Pull request Pull request is in clean status"), "" ])
    runner.respond([ "gh", "api", "--paginate" ], "required_status_checks")
    runner.respond([ "gh", "pr", "view" ], "MERGED\n2026-12-22T05:37:00Z")
    code, _lockfile, _output = process(result, runner)

    assert_equal 0, code
    assert_equal 2, runner.calls_with([ "gh", "pr", "merge" ]).size
  end

  def test_lockfile_with_a_new_source_gets_no_pull_request
    runner = fix_runner
    code, _lockfile, output = process(result, runner, new_lockfile: NEW_LOCKFILE.sub("https://rubygems.org/", "https://gems.example.com/"))

    assert_equal 1, code
    assert_empty runner.calls
    assert_includes output, "changes its sources or its dependencies"
  end

  def test_repository_with_no_auto_merge_fails_with_the_help
    runner = fix_runner
    runner.fail([ "gh", "pr", "merge" ], "GraphQL: Auto merge is not allowed for this repository")
    code, _lockfile, output = process(result, runner)

    assert_equal 1, code
    assert_includes output, "Allow auto-merge"
  end
end
