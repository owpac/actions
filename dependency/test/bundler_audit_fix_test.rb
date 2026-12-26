require_relative "test_helper"
require_relative "../scripts/bundler_audit_fix"

class BundlerAuditFixTest < Minitest::Test
  include AuditReports
  include CaptureOutput

  # puma has a fix in a patch version. rack needs a minor version: the second level updates only
  # rack, and no third level runs.
  def test_each_level_updates_only_the_gems_that_still_have_an_advisory
    first = BundlerAudit.parse(report_json(advisory("rack", "3.0.0", id: "R"), advisory("puma", "8.1.2", id: "P")))
    run, calls = audit_runner([ report_json(advisory("rack", "3.0.9", id: "R")), report_json ])
    last = nil
    standard_output { last, _errors = BundlerAuditFix.update_gems(first, config: "c.yml", run: run) }

    assert last.clean?
    expected = [
      [ "bundle", "lock", "--update", "puma", "rack", "--conservative", "--patch", "--strict" ],
      [ "bundle", "lock", "--update", "rack", "--conservative", "--minor", "--strict" ]
    ]
    assert_equal expected, calls.select { |command| command.first == "bundle" }
  end

  def test_last_level_has_no_option_of_level
    first = BundlerAudit.parse(report_json(advisory("rack", "2.2.0", id: "R")))
    reports = Array.new(3) { report_json(advisory("rack", "2.2.9", id: "R")) }
    run, calls = audit_runner(reports)
    last = nil
    standard_output { last, _errors = BundlerAuditFix.update_gems(first, config: "c.yml", run: run) }

    assert_equal [ "rack" ], last.vulnerable_gems
    assert_equal [ "bundle", "lock", "--update", "rack", "--conservative" ], calls.select { |command| command.first == "bundle" }.last
  end

  # bundle lock found no resolution at the level patch: the next level runs.
  def test_error_of_bundle_lock_goes_to_the_next_level
    first = BundlerAudit.parse(report_json(advisory("rack", "3.0.0", id: "R")))
    run, calls = audit_runner([ report_json ])
    failing_run = lambda do |command, strip: true|
      next run.call(command, strip: strip) unless command.include?("--patch")

      calls << command
      raise Actions::CommandError.new(command, "Could not find a version\n")
    end
    last = errors = nil
    output = standard_output { last, errors = BundlerAuditFix.update_gems(first, config: "c.yml", run: failing_run) }

    assert last.clean?
    assert_equal 2, calls.count { |command| command.first == "bundle" }
    assert_equal [ "bundle lock --update rack --conservative --patch --strict stopped with an error: Could not find a version" ], errors
    assert_includes output, "::warning::#{errors.first}"
  end

  # For example, bundle lock cannot read a private source: the state unchanged is not sure.
  def test_errors_that_leave_all_the_advisories_stop_the_job
    rack = advisory("rack", "3.0.0", id: "R")
    result = result_of([ rack ], [ rack ], [])

    assert_equal "No update removes an advisory, and bundle lock stopped with an error. E", BundlerAuditFix.update_failure(result, [ "E" ])
    assert_nil BundlerAuditFix.update_failure(result, [])
    assert_nil BundlerAuditFix.update_failure(result_of([ rack ], [], [ [ "rack", "3.0.0", "3.2.9" ] ]), [ "E" ])
  end

  def test_clean_audit_updates_nothing
    run, calls = audit_runner([])
    BundlerAuditFix.update_gems(BundlerAudit.parse(report_json), config: "c.yml", run: run)

    assert_empty calls
  end

  def result_of(first_results, last_results, updates)
    BundlerAuditFix.make_result(BundlerAudit.parse(report_json(*first_results)), BundlerAudit.parse(report_json(*last_results)), updates)
  end

  def test_states_of_the_result
    rack = advisory("rack", "3.0.0", id: "R")
    puma = advisory("puma", "8.1.2", id: "P")
    update = [ [ "rack", "3.0.0", "3.2.9" ] ]

    assert_equal "clean", result_of([], [], []).state
    assert_equal "unchanged", result_of([ rack ], [ rack ], []).state
    assert_equal "fixed", result_of([ rack ], [], update).state
    assert_equal "partial", result_of([ rack, puma ], [ puma ], update).state
  end

  # The level patch gave a new version, but the advisory stays: no pull request.
  def test_new_version_that_fixes_no_advisory_is_unchanged
    rack = advisory("rack", "2.2.8", id: "R")

    assert_equal "unchanged", result_of([ rack ], [ advisory("rack", "2.2.9", id: "R") ], [ [ "rack", "2.2.8", "2.2.9" ] ]).state
  end

  def test_insecure_source_is_not_clean
    source = { "type" => "insecure_source", "source" => "http://gems.example.com/" }

    assert_equal "unchanged", result_of([ source ], [ source ], []).state
  end

  def test_fixed_advisories_are_the_advisories_that_do_not_stay
    rack = advisory("rack", "3.0.0", id: "R")
    puma = advisory("puma", "8.1.2", id: "P")
    result = result_of([ rack, puma ], [ advisory("puma", "8.2.0", id: "P") ], [ [ "rack", "3.0.0", "3.2.9" ] ])

    assert_equal [ "R" ], result.fixed.map(&:id)
    assert_equal [ "P" ], result.remaining.map(&:id)
  end

  # The job pull-request reads the versions from the 2 Gemfile.lock files, not from result.json.
  def test_result_json_gives_the_state_and_the_advisories
    result = result_of([ advisory("rack", "3.0.0", id: "R") ], [], [ [ "rack", "3.0.0", "3.2.9" ] ])

    assert_equal [ :state, :fixed, :remaining, :insecure_sources ], result.to_h.keys
    assert_equal "rack", result.to_h[:fixed].first[:gem]
  end

  def test_project_with_no_lockfile_gets_an_error
    ENV["AUDIT_CONFIG"] = "config/bundler-audit.yml"
    ENV["RESULT_DIRECTORY"] = "result"
    code = nil
    output = Dir.mktmpdir { |directory| Dir.chdir(directory) { standard_output { code = BundlerAuditFix.main } } }

    assert_equal 1, code
    assert_includes output, "::error::The project has no Gemfile.lock"
  ensure
    ENV.delete("AUDIT_CONFIG")
    ENV.delete("RESULT_DIRECTORY")
  end
end
