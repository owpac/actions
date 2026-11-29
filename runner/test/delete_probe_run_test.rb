require_relative "../../release/test/test_helper"
require_relative "../scripts/delete_probe_run"

class DeleteProbeRunTest < Minitest::Test
  REPOSITORY = "owpac/example"
  WORKFLOW_PATH = ".github/workflows/runner-switch.yml"
  RUN_COMMAND = [ "gh", "api", "repos/#{REPOSITORY}/actions/runs/7" ].freeze

  def job(name, refused: true)
    RefusedJobs::Job.new(id: name.length, name: name, labels: [ "ubuntu-24.04" ], refused: refused)
  end

  def state(status: "completed", path: WORKFLOW_PATH)
    DeleteProbeRun::RunState.new(status: status, path: path)
  end

  def reason(run_state, failed_jobs)
    DeleteProbeRun.refusal_reason(run_state, failed_jobs, workflow_path: WORKFLOW_PATH)
  end

  def test_run_with_only_a_refused_probe_is_deleted
    assert_nil reason(state, [ job("runner-switch / probe") ])
  end

  def test_probe_of_a_workflow_that_is_not_called_is_deleted
    assert_nil reason(state, [ job("probe") ])
  end

  def test_run_of_another_workflow_stays
    assert_equal "The run is a run of .github/workflows/ci.yml, not of #{WORKFLOW_PATH}: no delete.",
      reason(state(path: ".github/workflows/ci.yml"), [ job("probe") ])
  end

  def test_run_that_did_not_end_stays
    assert_equal "The run is in_progress, not completed: no delete.", reason(state(status: "in_progress"), [ job("probe") ])
  end

  def test_run_with_a_probe_that_failed_for_another_reason_stays
    assert_equal "GitHub did not refuse the probe of the run: no delete.", reason(state, [ job("runner-switch / probe", refused: false) ])
  end

  def test_run_with_no_failed_job_stays
    assert_equal "GitHub did not refuse the probe of the run: no delete.", reason(state, [])
  end

  def test_run_with_another_failed_job_stays
    assert_equal "Other jobs of the run failed (runner-switch / switch): no delete.",
      reason(state, [ job("runner-switch / probe"), job("runner-switch / switch", refused: false) ])
  end

  def test_job_with_probe_in_its_name_is_not_the_probe
    assert_equal "GitHub did not refuse the probe of the run: no delete.", reason(state, [ job("runner-switch / probe-x64") ])
  end

  def test_wait_for_end_reads_the_run_until_it_is_completed
    runner = FakeRunner.new
    runner.respond_in_order(RUN_COMMAND, [
      JSON.generate({ "status" => "in_progress", "path" => WORKFLOW_PATH }),
      JSON.generate({ "status" => "completed", "path" => WORKFLOW_PATH })
    ])

    run_state = DeleteProbeRun.wait_for_end(run: runner, repository: REPOSITORY, run_id: "7", pause: 0)

    assert_equal state, run_state
    assert_equal 2, runner.calls_with(RUN_COMMAND).size
  end

  def test_wait_for_end_stops_after_the_last_read
    runner = FakeRunner.new
    runner.respond(RUN_COMMAND, JSON.generate({ "status" => "queued", "path" => WORKFLOW_PATH }))

    run_state = DeleteProbeRun.wait_for_end(run: runner, repository: REPOSITORY, run_id: "7", pause: 0)

    assert_equal "queued", run_state.status
    assert_equal DeleteProbeRun::WAIT_ATTEMPTS + 1, runner.calls_with(RUN_COMMAND).size
  end

  def test_workflow_path
    assert_equal WORKFLOW_PATH, DeleteProbeRun.workflow_path("#{REPOSITORY}/#{WORKFLOW_PATH}@refs/heads/main", repository: REPOSITORY)
  end
end
