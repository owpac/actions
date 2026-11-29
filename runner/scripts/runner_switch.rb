# Decide the switch of the Linux jobs of the project: the job switch of runner-switch.yml.
#
# The event of the workflow of the project gives the decision:
#   - workflow_dispatch: the input runners. switch writes the variables RUNNER_X64 and
#     RUNNER_ARM64, github deletes them.
#   - workflow_run (a run of the project that failed): if GitHub refused Linux jobs of the run for
#     the billing, write the variables, then run the failed jobs again. A new attempt reads the new
#     variables (test of 2026-11-29). Only the first attempt runs again: no loop of new attempts.
#
# The script writes the outputs variables (set, delete or keep) and rerun (true or false). The next
# steps of the job write the variables with the token of the GitHub App, then run the failed jobs
# again with GITHUB_TOKEN.
require_relative "refused_jobs"

module RunnerSwitch
  # The labels of the Linux runners of GitHub: the variables move only the jobs on these runners.
  GITHUB_LINUX_LABEL = /\Aubuntu-/

  # variables: set, delete or keep. level: log, warning or error (the script then fails).
  Decision = Data.define(:variables, :rerun, :level, :message)

  module_function

  # The decision of a manual run: the input runners.
  def manual_decision(runners)
    case runners
    when "switch"
      Decision.new(variables: "set", rerun: false, level: :log, message: "Manual run: the Linux jobs go to the runners of the switch.")
    when "github"
      Decision.new(variables: "delete", rerun: false, level: :log, message: "Manual run: the Linux jobs go back to the runners of GitHub.")
    else
      keep(:error, "The input runners is #{runners.inspect}: give switch or github.")
    end
  end

  # The decision after a run of the project that failed. switch_labels: the runners of the switch.
  def run_decision(failed_jobs, run_attempt:, switch_labels:)
    refused = failed_jobs.select(&:refused)
    return keep(:log, "GitHub refused no job of the run for the billing: no switch.") if refused.empty?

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
      return Decision.new(variables: "set", rerun: false, level: :warning, message: message)
    end

    Decision.new(variables: "set", rerun: true, level: :log, message: "GitHub refused #{names} for the billing: switch the Linux jobs, then run the failed jobs again.")
  end

  def keep(level, message)
    Decision.new(variables: "keep", rerun: false, level: level, message: message)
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
    Actions.write_outputs("variables" => decision.variables, "rerun" => decision.rerun)
    decision.level == :error ? 1 : 0
  end
end

exit RunnerSwitch.main if $PROGRAM_NAME == __FILE__
