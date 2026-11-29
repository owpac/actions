require_relative "../../release/test/test_helper"
require_relative "../scripts/runner_switch"

class RunnerSwitchTest < Minitest::Test
  include CaptureOutput

  REPOSITORY = "owpac/example"
  SWITCH_LABELS = [ "ubicloud-standard-2", "ubicloud-standard-2-arm" ].freeze
  BILLING_ANNOTATION = "The job was not started because recent account payments have failed or your spending limit needs " \
    "to be increased. Please check the 'Billing & plans' section in your settings"

  def job(name, labels, refused: true)
    RefusedJobs::Job.new(id: name.length, name: name, labels: labels, refused: refused)
  end

  def decision(failed_jobs, run_attempt: 1)
    RunnerSwitch.run_decision(failed_jobs, run_attempt: run_attempt, switch_labels: SWITCH_LABELS)
  end

  def test_manual_switch_writes_the_variables
    result = RunnerSwitch.manual_decision("switch")

    assert_equal [ "set", false, :log ], [ result.variables, result.rerun, result.level ]
  end

  def test_manual_return_deletes_the_variables
    result = RunnerSwitch.manual_decision("github")

    assert_equal [ "delete", false, :log ], [ result.variables, result.rerun, result.level ]
  end

  def test_manual_run_with_another_value_fails
    result = RunnerSwitch.manual_decision("")

    assert_equal [ "keep", :error ], [ result.variables, result.level ]
    assert_equal 'The input runners is "": give switch or github.', result.message
  end

  def test_run_with_no_refused_job_keeps_the_variables
    result = decision([ job("test", [ "ubuntu-24.04" ], refused: false) ])

    assert_equal [ "keep", false, :log ], [ result.variables, result.rerun, result.level ]
  end

  def test_refused_linux_jobs_switch_and_run_again
    result = decision([ job("build amd64", [ "ubuntu-24.04" ]), job("build arm64", [ "ubuntu-24.04-arm" ]) ])

    assert_equal [ "set", true, :log ], [ result.variables, result.rerun, result.level ]
    assert_equal "GitHub refused build amd64, build arm64 for the billing: switch the Linux jobs, then run the failed jobs again.", result.message
  end

  def test_refused_linux_jobs_of_a_new_attempt_do_not_run_again
    result = decision([ job("test", [ "ubuntu-latest" ]) ], run_attempt: 2)

    assert_equal [ "set", false, :warning ], [ result.variables, result.rerun, result.level ]
  end

  def test_refused_job_on_the_runners_of_the_switch_fails
    result = decision([ job("test", [ "ubicloud-standard-2" ]), job("lint", [ "ubuntu-24.04" ]) ])

    assert_equal [ "keep", false, :error ], [ result.variables, result.rerun, result.level ]
    assert_equal "GitHub refused test for the billing, also on the runners of the switch (ubicloud-standard-2, ubicloud-standard-2-arm).", result.message
  end

  def test_refused_jobs_with_no_linux_runner_of_github_keep_the_variables
    result = decision([ job("ios", [ "macos-15" ]) ])

    assert_equal [ "keep", false, :warning ], [ result.variables, result.rerun, result.level ]
  end

  def test_refused_macos_job_does_not_stop_the_switch_of_the_linux_jobs
    result = decision([ job("ios", [ "macos-15" ]), job("test", [ "ubuntu-24.04" ]) ])

    assert_equal [ "set", true ], [ result.variables, result.rerun ]
  end

  def test_examine_run_reads_the_attempt_the_failed_jobs_and_their_annotations
    runner = FakeRunner.new
    runner.respond([ "gh", "api", "repos/#{REPOSITORY}/actions/runs/7" ], "1")
    jobs = [ { "id" => 11, "name" => "CI / test", "labels" => [ "ubuntu-24.04" ] }, { "id" => 12, "name" => "lint", "labels" => [ "ubuntu-24.04" ] } ]
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/actions/runs/7/jobs?filter=latest&per_page=100" ], jobs.map { |data| JSON.generate(data) }.join("\n"))
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs/11/annotations" ], BILLING_ANNOTATION)
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs/12/annotations" ], "Process completed with exit code 1.")

    result = RunnerSwitch.examine_run(run: runner, repository: REPOSITORY, run_id: "7", switch_labels: SWITCH_LABELS)

    assert_equal [ "set", true ], [ result.variables, result.rerun ]
    assert_equal "GitHub refused CI / test for the billing: switch the Linux jobs, then run the failed jobs again.", result.message
  end

  def test_examine_run_with_no_failed_job_keeps_the_variables
    runner = FakeRunner.new
    runner.respond([ "gh", "api", "repos/#{REPOSITORY}/actions/runs/7" ], "1")

    result = RunnerSwitch.examine_run(run: runner, repository: REPOSITORY, run_id: "7", switch_labels: SWITCH_LABELS)

    assert_equal "keep", result.variables
    assert_empty runner.calls_with([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs" ])
  end

  def test_error_is_written_as_an_annotation
    output = standard_output { RunnerSwitch.report(RunnerSwitch.keep(:error, "GitHub refused test.")) }

    assert_equal "::error::GitHub refused test.\n", output
  end
end
