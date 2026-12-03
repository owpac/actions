# Decide the switch of the Linux jobs of the project: the job switch of runner-switch.yml.
#
# The event of the workflow of the project gives the decision:
#   - workflow_dispatch: the input runners. switch writes the variables RUNNER_X64 and
#     RUNNER_ARM64, github deletes them.
#   - workflow_run (a run of the project that failed): if GitHub refused Linux jobs of the run for
#     the billing, write the variables, then run the refused jobs again. A new attempt reads the new
#     variables (test of 2026-11-29). Only the first attempt runs again: no loop of new attempts.
#
# The jobs that failed for another reason (real failures) do not run again, if possible. The API
# runs one job and its dependent jobs again, but only one job for each attempt: a second call
# gives HTTP 403 "The workflow run containing this job is already running" (test of 2026-12-03).
# The rerun of one job does not run the cancelled jobs again, for example the jobs of a matrix
# that fail-fast cancelled after a refusal. Thus:
#   - no real failure: run the failed and the cancelled jobs again (rerun-failed-jobs).
#   - real failures, 1 refused Linux job and no cancelled job: run only this job again.
#   - real failures, and 2 refused Linux jobs or more or cancelled jobs: rerun-failed-jobs, also
#     for the real failures, with a warning.
#
# The script writes the outputs variables (set, delete or keep), rerun (none, failed-jobs or job)
# and rerun-job-id (the job of rerun job). The next steps of the job write the variables with the
# token of the GitHub App, then run the jobs again with GITHUB_TOKEN.
require_relative "refused_jobs"

module RunnerSwitch
  # The labels of the Linux runners of GitHub: the variables move only the jobs on these runners.
  GITHUB_LINUX_LABEL = /\Aubuntu-/

  # variables: set, delete or keep. rerun: none, failed-jobs (all the failed jobs) or job (only the
  # job rerun_job_id). level: log, warning or error (the script then fails).
  Decision = Data.define(:variables, :rerun, :rerun_job_id, :level, :message)

  module_function

  # The decision of a manual run: the input runners.
  def manual_decision(runners)
    case runners
    when "switch"
      Decision.new(variables: "set", rerun: "none", rerun_job_id: nil, level: :log, message: "Manual run: the Linux jobs go to the runners of the switch.")
    when "github"
      Decision.new(variables: "delete", rerun: "none", rerun_job_id: nil, level: :log, message: "Manual run: the Linux jobs go back to the runners of GitHub.")
    else
      keep(:error, "The input runners is #{runners.inspect}: give switch or github.")
    end
  end

  # The decision after a run of the project that failed. switch_labels: the runners of the switch.
  def run_decision(failed_jobs, run_attempt:, switch_labels:)
    refused = failed_jobs.select(&:refused)
    return no_billing_refusal(failed_jobs) if refused.empty?

    on_switch = refused.select { |job| job.labels.intersect?(switch_labels) }
    unless on_switch.empty?
      return keep(:error, "GitHub refused #{RefusedJobs.names(on_switch)} for the billing, also on the runners of the switch (#{switch_labels.join(", ")}).")
    end

    on_github = refused.select { |job| job.labels.any? { |label| label.match?(GITHUB_LINUX_LABEL) } }
    if on_github.empty?
      return keep(:warning, "GitHub refused #{RefusedJobs.names(refused)} for the billing. These jobs have no Linux runner of GitHub: the switch does not move them.")
    end

    names = RefusedJobs.names(on_github)
    if run_attempt > 1
      message = "GitHub refused #{names} for the billing at the attempt #{run_attempt}: no new attempt. Make sure that these jobs read RUNNER_X64 or RUNNER_ARM64."
      return Decision.new(variables: "set", rerun: "none", rerun_job_id: nil, level: :warning, message: message)
    end

    rerun_decision(on_github, failed_jobs)
  end

  # The jobs to run again after the switch. on_github: the refused Linux jobs. failed_jobs: all the
  # failed and cancelled jobs of the run. A job that GitHub did not start for another reason is
  # not a real failure: it gives a warning.
  def rerun_decision(on_github, failed_jobs)
    names = RefusedJobs.names(on_github)
    switch = "GitHub refused #{names} for the billing: switch the Linux jobs"
    real_failures = failed_jobs.reject { |job| job.refused || job.other_refusal || job.cancelled }
    cancelled = failed_jobs.select(&:cancelled)
    other = other_refusals(failed_jobs)
    level = other ? :warning : :log

    if real_failures.empty?
      set_variables("failed-jobs", nil, level, [ "#{switch}, then run the failed jobs again.", other ])
    elsif on_github.size == 1 && cancelled.empty?
      set_variables("job", on_github.first.id, level,
        [ "#{switch}, then run #{names} again. #{RefusedJobs.names(real_failures)} failed for another reason: these jobs do not run again.", other ])
    else
      why = on_github.size > 1 ? "GitHub runs only one job again for each attempt" : "the rerun of one job does not run the cancelled jobs again"
      set_variables("failed-jobs", nil, :warning,
        [ "#{switch}, then run the failed jobs again. #{RefusedJobs.names(real_failures)} failed for another reason, but these jobs also run again: #{why}.", other ])
    end
  end

  # A decision that writes the variables. sentences: the parts of the message, nil for no part.
  def set_variables(rerun, rerun_job_id, level, sentences)
    Decision.new(variables: "set", rerun: rerun, rerun_job_id: rerun_job_id, level: level, message: sentences.compact.join(" "))
  end

  # The warning for the jobs that GitHub did not start for another reason: their text can be a new
  # billing text of GitHub. nil if there is no such job.
  def other_refusals(failed_jobs)
    other = failed_jobs.select(&:other_refusal)
    return nil if other.empty?

    reasons = other.map { |job| "#{job.name} (#{job.other_refusal.inspect})" }.join(", ")
    "GitHub did not start #{reasons}. These texts are not billing texts of runner-switch."
  end

  # The decision if GitHub refused no job for the billing.
  def no_billing_refusal(failed_jobs)
    other = other_refusals(failed_jobs)
    return keep(:log, "GitHub refused no job of the run for the billing: no switch.") if other.nil?

    keep(:warning, "#{other} No switch.")
  end

  def keep(level, message)
    Decision.new(variables: "keep", rerun: "none", rerun_job_id: nil, level: level, message: message)
  end

  # Reads the run of the project, and gives the decision.
  def examine_run(run:, repository:, run_id:, switch_labels:)
    run_attempt = Integer(run.call([ "gh", "api", "repos/#{repository}/actions/runs/#{run_id}", "--jq", ".run_attempt" ]))
    failed_jobs = RefusedJobs.read_failed_jobs(run: run, repository: repository, run_id: run_id)
    run_decision(failed_jobs, run_attempt: run_attempt, switch_labels: switch_labels)
  end

  def report(decision)
    case decision.level
    when :log then Actions.log(decision.message)
    when :warning then Actions.warning(decision.message)
    when :error then Actions.error(decision.message)
    end
  end

  def main
    event = Actions.read_environment("EVENT_NAME")
    switch_labels = [ Actions.read_environment("SWITCH_RUNNER_X64"), Actions.read_environment("SWITCH_RUNNER_ARM64") ]
    decision =
      case event
      when "workflow_dispatch"
        manual_decision(Actions.read_environment("RUNNERS"))
      when "workflow_run"
        examine_run(
          run: Actions.runner,
          repository: Actions.read_environment("REPOSITORY"),
          run_id: Actions.read_environment("RUN_ID"),
          switch_labels: switch_labels
        )
      else
        keep(:error, "The job switch does not read the event #{event}.")
      end
    report(decision)
    Actions.write_outputs("variables" => decision.variables, "rerun" => decision.rerun, "rerun-job-id" => decision.rerun_job_id.to_s)
    decision.level == :error ? 1 : 0
  end
end

exit RunnerSwitch.main if $PROGRAM_NAME == __FILE__
