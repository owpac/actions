require "tmpdir"
require_relative "../../release/test/test_helper"
require_relative "../scripts/runner_switch"

class RunnerSwitchTest < Minitest::Test
  include CaptureOutput

  REPOSITORY = "owpac/example"
  SWITCH_LABELS = [ "ubicloud-standard-2", "ubicloud-standard-2-arm" ].freeze
  BILLING_ANNOTATION = "The job was not started because recent account payments have failed or your spending limit needs " \
    "to be increased. Please check the 'Billing & plans' section in your settings"

  def job(name, labels, refused: true, other_refusal: nil, cancelled: false)
    RefusedJobs::Job.new(id: name.length, name: name, labels: labels, refused: refused, other_refusal: other_refusal, cancelled: cancelled)
  end

  NEW_REASON = "The job was not started because of a new reason."

  def decision(failed_jobs, run_attempt: 1)
    RunnerSwitch.run_decision(failed_jobs, run_attempt: run_attempt, switch_labels: SWITCH_LABELS)
  end

  # The fields of a decision, with no message.
  def fields(result)
    [ result.variables, result.rerun, result.rerun_job_id, result.level ]
  end

  # Runs the block with these environment variables, then gives back the old values.
  def with_environment(variables)
    old_values = variables.keys.to_h { |name| [ name, ENV.fetch(name, nil) ] }
    variables.each { |name, value| ENV[name] = value }
    yield
  ensure
    old_values.each { |name, value| ENV[name] = value }
  end

  def test_manual_switch_writes_the_variables
    result = RunnerSwitch.manual_decision("switch")

    assert_equal [ "set", "none", nil, :log ], fields(result)
  end

  def test_manual_return_deletes_the_variables
    result = RunnerSwitch.manual_decision("github")

    assert_equal [ "delete", "none", nil, :log ], fields(result)
  end

  def test_manual_run_with_another_value_fails
    result = RunnerSwitch.manual_decision("")

    assert_equal [ "keep", :error ], [ result.variables, result.level ]
    assert_equal 'The input runners is "": give switch or github.', result.message
  end

  def test_run_with_no_refused_job_keeps_the_variables
    result = decision([ job("test", [ "ubuntu-24.04" ], refused: false) ])

    assert_equal [ "keep", "none", nil, :log ], fields(result)
  end

  def test_job_not_started_for_another_reason_gives_a_warning
    result = decision([ job("test", [ "ubuntu-24.04" ], refused: false, other_refusal: NEW_REASON) ])

    assert_equal [ "keep", "none", nil, :warning ], fields(result)
    assert_equal 'GitHub did not start test ("The job was not started because of a new reason."). ' \
      "These texts are not billing texts of runner-switch. No switch.", result.message
  end

  # A job that GitHub did not start for another reason is not a real failure.
  def test_job_not_started_for_another_reason_runs_again_with_the_refused_jobs
    result = decision([ job("build", [ "ubuntu-24.04" ]), job("scan", [ "ubuntu-24.04" ], refused: false, other_refusal: NEW_REASON) ])

    assert_equal [ "set", "failed-jobs", nil, :warning ], fields(result)
    assert_equal "GitHub refused build for the billing: switch the Linux jobs, then run the failed jobs again. " \
      'GitHub did not start scan ("The job was not started because of a new reason."). These texts are not billing texts of runner-switch.',
      result.message
  end

  def test_refused_job_and_cancelled_jobs_with_no_real_failure_run_the_failed_jobs_again
    result = decision([ job("test (a)", [ "ubuntu-24.04" ]), job("test (b)", [ "ubuntu-24.04" ], refused: false, cancelled: true) ])

    assert_equal [ "set", "failed-jobs", nil, :log ], fields(result)
  end

  # fail-fast cancels the other jobs of a matrix after a refusal: the rerun of one job does not run
  # them again.
  def test_one_refused_job_with_real_failures_and_cancelled_jobs_runs_the_failed_jobs_again_with_a_warning
    jobs = [ job("test (a)", [ "ubuntu-24.04" ]), job("test (b)", [ "ubuntu-24.04" ], refused: false, cancelled: true), job("lint", [ "self-hosted" ], refused: false) ]
    result = decision(jobs)

    assert_equal [ "set", "failed-jobs", nil, :warning ], fields(result)
    assert_equal "GitHub refused test (a) for the billing: switch the Linux jobs, then run the failed jobs again. " \
      "lint failed for another reason, but these jobs also run again: the rerun of one job does not run the cancelled jobs again.", result.message
  end

  def test_refused_linux_jobs_with_no_real_failure_run_the_failed_jobs_again
    result = decision([ job("build amd64", [ "ubuntu-24.04" ]), job("build arm64", [ "ubuntu-24.04-arm" ]) ])

    assert_equal [ "set", "failed-jobs", nil, :log ], fields(result)
    assert_equal "GitHub refused build amd64, build arm64 for the billing: switch the Linux jobs, then run the failed jobs again.", result.message
  end

  def test_one_refused_linux_job_with_real_failures_runs_only_this_job_again
    result = decision([ job("build amd64", [ "ubuntu-24.04" ]), job("lint", [ "ubuntu-24.04" ], refused: false) ])

    assert_equal [ "set", "job", "build amd64".length, :log ], fields(result)
    assert_equal "GitHub refused build amd64 for the billing: switch the Linux jobs, then run build amd64 again. " \
      "lint failed for another reason: these jobs do not run again.", result.message
  end

  def test_refused_linux_jobs_with_real_failures_run_the_failed_jobs_again_with_a_warning
    jobs = [ job("build amd64", [ "ubuntu-24.04" ]), job("build arm64", [ "ubuntu-24.04-arm" ]), job("lint", [ "ubuntu-24.04" ], refused: false) ]
    result = decision(jobs)

    assert_equal [ "set", "failed-jobs", nil, :warning ], fields(result)
    assert_equal "GitHub refused build amd64, build arm64 for the billing: switch the Linux jobs, then run the failed jobs again. " \
      "lint failed for another reason, but these jobs also run again: GitHub runs only one job again for each attempt.", result.message
  end

  def test_refused_linux_jobs_of_a_new_attempt_do_not_run_again
    result = decision([ job("test", [ "ubuntu-latest" ]) ], run_attempt: 2)

    assert_equal [ "set", "none", nil, :warning ], fields(result)
  end

  def test_refused_job_on_the_runners_of_the_switch_fails
    result = decision([ job("test", [ "ubicloud-standard-2" ]), job("lint", [ "ubuntu-24.04" ]) ])

    assert_equal [ "keep", "none", nil, :error ], fields(result)
    assert_equal "GitHub refused test for the billing, also on the runners of the switch (ubicloud-standard-2, ubicloud-standard-2-arm).", result.message
  end

  def test_refused_jobs_with_no_linux_runner_of_github_keep_the_variables
    result = decision([ job("ios", [ "macos-15" ]) ])

    assert_equal [ "keep", "none", nil, :warning ], fields(result)
  end

  # A refused macOS job is not a real failure: the failed jobs run again, and GitHub refuses the
  # macOS job again at no cost.
  def test_refused_macos_job_does_not_stop_the_switch_of_the_linux_jobs
    result = decision([ job("ios", [ "macos-15" ]), job("test", [ "ubuntu-24.04" ]) ])

    assert_equal [ "set", "failed-jobs" ], [ result.variables, result.rerun ]
  end

  def test_examine_run_reads_the_attempt_the_failed_jobs_and_their_annotations
    runner = FakeRunner.new
    runner.respond([ "gh", "api", "repos/#{REPOSITORY}/actions/runs/7" ], "1")
    jobs = [
      { "id" => 11, "name" => "CI / test", "labels" => [ "ubuntu-24.04" ], "conclusion" => "failure", "runner_name" => "", "steps" => 0 },
      { "id" => 12, "name" => "lint", "labels" => [ "ubuntu-24.04" ], "conclusion" => "failure", "runner_name" => "runner-1", "steps" => 3 }
    ]
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/actions/runs/7/jobs?filter=latest&per_page=100" ], jobs.map { |data| JSON.generate(data) }.join("\n"))
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs/11/annotations" ], JSON.generate(BILLING_ANNOTATION))

    result = RunnerSwitch.examine_run(run: runner, repository: REPOSITORY, run_id: "7", switch_labels: SWITCH_LABELS)

    assert_equal [ "set", "job", 11 ], [ result.variables, result.rerun, result.rerun_job_id ]
    assert_equal "GitHub refused CI / test for the billing: switch the Linux jobs, then run CI / test again. " \
      "lint failed for another reason: these jobs do not run again.", result.message
  end

  def test_examine_run_with_no_failed_job_keeps_the_variables
    runner = FakeRunner.new
    runner.respond([ "gh", "api", "repos/#{REPOSITORY}/actions/runs/7" ], "1")

    result = RunnerSwitch.examine_run(run: runner, repository: REPOSITORY, run_id: "7", switch_labels: SWITCH_LABELS)

    assert_equal "keep", result.variables
    assert_empty runner.calls_with([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs" ])
  end

  def test_main_writes_the_outputs_of_the_decision
    Dir.mktmpdir do |folder|
      output_path = File.join(folder, "output")
      environment = {
        "EVENT_NAME" => "workflow_dispatch", "RUNNERS" => "switch", "SWITCH_RUNNER_X64" => "x64",
        "SWITCH_RUNNER_ARM64" => "arm64", "GITHUB_OUTPUT" => output_path
      }
      status = nil
      with_environment(environment) { standard_output { status = RunnerSwitch.main } }

      assert_equal 0, status
      assert_equal "variables=set\nrerun=none\nrerun-job-id=\n", File.read(output_path)
    end
  end

  def test_error_is_written_as_an_annotation
    output = standard_output { RunnerSwitch.report(RunnerSwitch.keep(:error, "GitHub refused test.")) }

    assert_equal "::error::GitHub refused test.\n", output
  end
end
