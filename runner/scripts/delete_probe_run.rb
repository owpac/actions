# Delete a run of runner-switch.yml in which GitHub refused the probe: the job delete-run of
# runner-switch.yml. The failed check of the probe then goes from the commit of main.
#
# A run cannot delete itself (HTTP 403, test of 2026-11-29). Thus the job hide-probe of the run
# sends the event repository_dispatch runner-switch-delete-run, and a new run deletes the run after
# its end.
#
# The script deletes the run only if it is a run of the same workflow file, and if its only failed
# job is the probe, refused for the billing.
require_relative "refused_jobs"

module DeleteProbeRun
  WAIT_ATTEMPTS = 30
  WAIT_PAUSE_SECONDS = 10
  # In a called workflow, the name of a job is "<job of the calling workflow> / <job>".
  PROBE_JOB = %r{(\A|/ )probe\z}

  # The status of a run (completed at the end), and the path of its workflow file.
  RunState = Data.define(:status, :path)

  module_function

  # Why the run must not be deleted, or nil if the delete can start.
  def refusal_reason(run_state, failed_jobs, workflow_path:)
    return "The run is a run of #{run_state.path}, not of #{workflow_path}: no delete." unless run_state.path == workflow_path
    return "The run is #{run_state.status}, not completed: no delete." unless run_state.status == "completed"

    probes = failed_jobs.select { |job| job.refused && job.name.match?(PROBE_JOB) }
    return "GitHub did not refuse the probe of the run: no delete." if probes.empty?

    others = failed_jobs - probes
    return "Other jobs of the run failed (#{RefusedJobs.names(others)}): no delete." unless others.empty?

    nil
  end

  def read_run(run:, repository:, run_id:)
    data = JSON.parse(run.call([ "gh", "api", "repos/#{repository}/actions/runs/#{run_id}", "--jq", "{status, path}" ]))
    RunState.new(status: data.fetch("status"), path: data.fetch("path"))
  end

  # The state of the run after its end, or after WAIT_ATTEMPTS reads.
  def wait_for_end(run:, repository:, run_id:, pause: WAIT_PAUSE_SECONDS)
    run_state = read_run(run: run, repository: repository, run_id: run_id)
    WAIT_ATTEMPTS.times do
      break if run_state.status == "completed"

      sleep pause
      run_state = read_run(run: run, repository: repository, run_id: run_id)
    end
    run_state
  end

  # The path of the workflow file in github.workflow_ref: <owner>/<repository>/<path>@<ref>.
  def workflow_path(workflow_ref, repository:)
    workflow_ref.split("@").first.delete_prefix("#{repository}/")
  end

  def main
    run = Actions.runner
    repository = Actions.read_environment("REPOSITORY")
    run_id = Actions.read_environment("RUN_ID")
    path = workflow_path(Actions.read_environment("WORKFLOW_REF"), repository: repository)

    run_state = wait_for_end(run: run, repository: repository, run_id: run_id)
    failed_jobs = run_state.status == "completed" ? RefusedJobs.read_failed_jobs(run: run, repository: repository, run_id: run_id) : []
    reason = refusal_reason(run_state, failed_jobs, workflow_path: path)
    if reason
      Actions.warning("Run #{run_id}: #{reason}")
      return 0
    end

    run.call([ "gh", "api", "--method", "DELETE", "repos/#{repository}/actions/runs/#{run_id}" ])
    Actions.log("Deleted the run #{run_id}: GitHub refused its probe for the billing.")
    0
  end
end

exit DeleteProbeRun.main if $PROGRAM_NAME == __FILE__
