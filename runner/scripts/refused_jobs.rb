# The failed jobs of a run, and the jobs that GitHub refused for the billing of the account.
#
# GitHub does not start a refused job: the job has the conclusion failure, no runner and no step.
# Its check run has an annotation that gives the reason (test of 2026-11-29). The id of a job is
# also the id of its check run.
#
# A step of a job that GitHub started can write the same text in an annotation (::error::). Thus a
# job is refused only if GitHub did not start it, and if an annotation contains a billing text of
# GitHub. A job with a runner or a step is never refused.
require "json"
require_relative "../../release/scripts/actions"

module RefusedJobs
  # The texts of the annotation of a job that GitHub refused for the billing. The annotation starts
  # with NOT_STARTED_TEXT, then gives one of these reasons:
  #   - the payments or the spending limit: the text of the test of 2026-11-29.
  #   - a locked account, and a budget that stops the use: texts of other accounts (GitHub
  #     discussions and issues, 2026).
  BILLING_MESSAGES = [
    "recent account payments have failed or your spending limit needs to be increased",
    "your account is locked due to a billing issue",
    "an Actions budget is preventing further use"
  ].freeze

  # The start of the annotation of a job that GitHub did not start.
  NOT_STARTED_TEXT = "The job was not started because"

  # A failed or cancelled job of a run. refused is true if GitHub refused the job for the billing.
  # other_refusal: if GitHub did not start the job for another reason, the annotation of GitHub
  # that gives this reason. Else nil. cancelled is true for a cancelled job, for example a job of a
  # matrix that fail-fast cancelled after a refusal.
  Job = Data.define(:id, :name, :labels, :refused, :other_refusal, :cancelled)

  module_function

  # True if an annotation of a job contains the text of a refusal for the billing. messages: the
  # messages of the annotations, one string for each annotation.
  def billing_refusal?(messages)
    messages.any? { |message| BILLING_MESSAGES.any? { |text| message.include?(text) } }
  end

  # True if GitHub started the job: the job has a runner or a step. data: a job of the API, with
  # runner_name (empty or null if no runner) and the number of steps.
  def started?(data)
    !data["runner_name"].to_s.empty? || data.fetch("steps").positive?
  end

  # The messages of the annotations of a check run. @json keeps a message with a new line as one
  # line of the output. An annotation with no message gives an empty string.
  def read_annotations(run:, repository:, check_run_id:)
    output = run.call([ "gh", "api", "--paginate", "repos/#{repository}/check-runs/#{check_run_id}/annotations", "--jq", '.[] | (.message // "") | @json' ])
    output.lines.map { |line| JSON.parse(line) }
  end

  # The failed and the cancelled jobs of the last attempt of the run. The script reads the
  # annotations only of the failed jobs that GitHub did not start.
  def read_failed_jobs(run:, repository:, run_id:)
    jobs = run.call([
      "gh", "api", "--paginate", "repos/#{repository}/actions/runs/#{run_id}/jobs?filter=latest&per_page=100",
      "--jq", '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled") | ' \
        "{id, name, labels, conclusion, runner_name, steps: (.steps // [] | length)}"
    ])
    jobs.lines.map do |line|
      data = JSON.parse(line)
      cancelled = data.fetch("conclusion") == "cancelled"
      messages = cancelled || started?(data) ? [] : read_annotations(run: run, repository: repository, check_run_id: data.fetch("id"))
      refused = billing_refusal?(messages)
      other_refusal = refused ? nil : messages.find { |message| message.include?(NOT_STARTED_TEXT) }
      Job.new(id: data.fetch("id"), name: data.fetch("name"), labels: data.fetch("labels"), refused: refused, other_refusal: other_refusal, cancelled: cancelled)
    end
  end

  # The names of the jobs, for a message.
  def names(jobs)
    jobs.map(&:name).join(", ")
  end
end
