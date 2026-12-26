require_relative "test_helper"
require_relative "../scripts/dependabot_merge"

class DependabotMergeTest < Minitest::Test
  include CaptureOutput

  ADVISORIES = [ "gh", "api", "--paginate", "--method", "GET", "/advisories" ]
  SECURITY_UPDATE_TYPES = [ "version-update:semver-patch", "version-update:semver-minor" ].freeze

  def dependency(name: "rack", ecosystem: "bundler", from: "3.0.0", to: "3.0.9.1", update_type: "version-update:semver-patch")
    DependabotMerge::Dependency.new(name: name, ecosystem: ecosystem, previous_version: from, new_version: to, update_type: update_type)
  end

  # A runner that gives the advisories of each name@version.
  def advisories_runner(advisories)
    runner = FakeRunner.new
    advisories.each do |package, ids|
      runner.respond([ *ADVISORIES, "-f", "ecosystem=rubygems", "-f", "affects=#{package}" ], ids.join("\n"))
    end
    runner
  end

  def decide(dependency, runner, update_types: [])
    DependabotMerge.decide(dependency, update_types: update_types, security_update_types: SECURITY_UPDATE_TYPES, run: runner)
  end

  def test_dependencies_of_the_metadata
    json = JSON.generate([
      { "dependencyName" => "rack", "packageEcosystem" => "bundler", "prevVersion" => "3.0.0", "newVersion" => "3.0.9.1", "updateType" => "version-update:semver-patch" }
    ])

    assert_equal [ dependency ], DependabotMerge.parse_dependencies(json)
  end

  def test_update_types_of_the_input
    assert_equal [ "version-update:semver-patch" ], DependabotMerge.parse_update_types("version-update:semver-patch\n", input: "update-types")
    assert_empty DependabotMerge.parse_update_types("", input: "update-types")
  end

  def test_unknown_update_type_stops_the_script
    error = assert_raises(ArgumentError) { DependabotMerge.parse_update_types("patch", input: "security-update-types") }

    assert_includes error.message, "the input security-update-types: patch"
  end

  def test_fixed_advisories_affect_the_old_version_and_not_the_new_version
    runner = advisories_runner("rack@3.0.0" => [ "GHSA-1", "GHSA-2" ], "rack@3.0.9.1" => [ "GHSA-2" ])

    assert_equal [ "GHSA-1" ], DependabotMerge.fixed_advisories(dependency, run: runner)
    assert_equal [ *ADVISORIES, "-f", "ecosystem=rubygems", "-f", "affects=rack@3.0.0", "-f", "per_page=100", "--jq", ".[].ghsa_id" ], runner.calls.first
  end

  def test_unknown_ecosystem_has_no_lookup
    runner = FakeRunner.new

    assert_empty DependabotMerge.fixed_advisories(dependency(ecosystem: "docker"), run: runner)
    assert_empty runner.calls
  end

  def test_empty_version_has_no_lookup
    runner = FakeRunner.new

    assert_empty DependabotMerge.fixed_advisories(dependency(from: ""), run: runner)
    assert_empty runner.calls
  end

  def test_security_update_allows_the_merge
    decision = decide(dependency(update_type: "version-update:semver-minor"), advisories_runner("rack@3.0.0" => [ "GHSA-1" ]))

    assert decision.merge
    assert_equal "fixes GHSA-1", decision.reason
  end

  # By default, a security update to a new major version waits for a person.
  def test_security_update_to_a_new_major_version_does_not_allow_the_merge
    decision = decide(dependency(update_type: "version-update:semver-major"), advisories_runner("rack@3.0.0" => [ "GHSA-1" ]))

    refute decision.merge
    assert_equal "fixes GHSA-1, but version-update:semver-major is not in security-update-types", decision.reason
  end

  def test_security_update_with_no_update_type_does_not_allow_the_merge
    decision = decide(dependency(update_type: ""), advisories_runner("rack@3.0.0" => [ "GHSA-1" ]))

    refute decision.merge
    assert_includes decision.reason, "the unknown update type is not in security-update-types"
  end

  def test_update_type_of_the_input_allows_the_merge
    decision = decide(dependency, advisories_runner({}), update_types: [ "version-update:semver-patch" ])

    assert decision.merge
  end

  def test_other_update_does_not_allow_the_merge
    decision = decide(dependency, advisories_runner({}))

    refute decision.merge
    assert_equal "fixes no advisory, and version-update:semver-patch is not in update-types", decision.reason
  end

  def test_error_of_the_api_does_not_allow_the_merge
    runner = FakeRunner.new
    runner.fail(ADVISORIES, "HTTP 502")
    decision = nil
    output = standard_output { decision = decide(dependency, runner) }

    refute decision.merge
    assert decision.error
    assert_includes output, "::warning::The advisories of rack are not available"
  end

  def test_refusal_of_fetch_metadata
    assert_includes DependabotMerge.refusal(metadata_outcome: "failure", commits: "1"), "dependabot/fetch-metadata refused the pull request"
  end

  # fetch-metadata examines only the first commit.
  def test_refusal_of_a_second_commit
    assert_equal "The pull request has 2 commits, not 1: a person or another bot changed it", DependabotMerge.refusal(metadata_outcome: "success", commits: "2")
  end

  def test_no_refusal_of_one_commit_of_dependabot
    assert_nil DependabotMerge.refusal(metadata_outcome: "success", commits: "1")
  end

  def process(dependencies, runner, update_types: [])
    code = nil
    output = standard_output do
      code = DependabotMerge.process(
        dependencies, update_types: update_types, security_update_types: SECURITY_UPDATE_TYPES, number: "12", head: "abc123", base: "main", run: runner
      )
    end
    [ code, output ]
  end

  # A group of a security update and an update with no advisory: no auto-merge.
  def test_auto_merge_needs_all_the_dependencies
    runner = advisories_runner("rack@3.0.0" => [ "GHSA-1" ])
    code, _output = process([ dependency, dependency(name: "puma", from: "8.1.2", to: "8.2.1") ], runner)

    assert_equal 0, code
    assert_empty runner.calls_with([ "gh", "pr", "merge", "12", "--auto" ])
  end

  def test_security_updates_get_the_auto_merge
    runner = advisories_runner("rack@3.0.0" => [ "GHSA-1" ])
    code, _output = process([ dependency ], runner)

    assert_equal 0, code
    assert_equal [ "gh", "pr", "merge", "12", "--auto", "--squash", "--match-head-commit", "abc123" ], runner.calls_with([ "gh", "pr", "merge" ]).first
  end

  def test_no_dependency_gets_no_auto_merge
    runner = FakeRunner.new
    process([], runner)

    assert_empty runner.calls_with([ "gh", "pr", "merge", "12", "--auto" ])
  end

  # No event starts the run again: the error gives the signal.
  def test_error_of_the_api_fails_the_run_after_the_removal_of_the_auto_merge
    runner = FakeRunner.new
    runner.fail(ADVISORIES, "HTTP 502")
    runner.respond([ "gh", "pr", "view", "12" ], "github-actions")
    code, output = process([ dependency ], runner)

    assert_equal 1, code
    assert_equal [ [ "gh", "pr", "merge", "12", "--disable-auto" ] ], runner.calls_with([ "gh", "pr", "merge" ])
    assert_includes output, "::error::The advisory database of GitHub gave an error"
  end

  def test_auto_merge_of_the_workflow_is_removed
    runner = advisories_runner({})
    runner.respond([ "gh", "pr", "view", "12" ], "github-actions")
    process([ dependency ], runner)

    assert_equal [ [ "gh", "pr", "merge", "12", "--disable-auto" ] ], runner.calls_with([ "gh", "pr", "merge" ])
  end

  def test_auto_merge_of_a_person_stays
    runner = advisories_runner({})
    runner.respond([ "gh", "pr", "view", "12" ], "a-person")
    process([ dependency ], runner)

    assert_empty runner.calls_with([ "gh", "pr", "merge" ])
  end

  def test_refused_pull_request_loses_the_auto_merge_of_the_workflow
    runner = FakeRunner.new
    runner.respond([ "gh", "pr", "view", "12" ], "github-actions")
    code = nil
    output = standard_output { code = DependabotMerge.refuse("12", "The pull request has 2 commits, not 1", run: runner) }

    assert_equal 1, code
    assert_equal [ [ "gh", "pr", "merge", "12", "--disable-auto" ] ], runner.calls_with([ "gh", "pr", "merge" ])
    assert_includes output, "::error::The pull request has 2 commits, not 1: no auto-merge."
  end

  def test_repository_with_no_auto_merge_fails_with_the_help
    runner = advisories_runner("rack@3.0.0" => [ "GHSA-1" ])
    runner.fail([ "gh", "pr", "merge" ], "GraphQL: Auto merge is not allowed for this repository")
    code, output = process([ dependency ], runner)

    assert_equal 1, code
    assert_includes output, "Allow auto-merge"
  end
end
