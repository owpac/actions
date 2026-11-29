# The failed jobs of a run, and the jobs that GitHub refused for the billing of the account.
#
# GitHub does not start a refused job: the job has the conclusion failure, no runner and no step.
# Its check run has an annotation that gives the reason (test of 2026-11-29). The id of a job is
# also the id of its check run.
require "json"
require_relative "../../release/scripts/actions"

module RefusedJobs
  # The texts of the annotation of a job that GitHub refused for the billing.
  BILLING_MESSAGES = [
    "recent account payments have failed or your spending limit needs to be increased"
  ].freeze

  # A failed job of a run. refused is true if GitHub refused the job for the billing.
  Job = Data.define(:id, :name, :labels, :refused)

  module_function

  # True if the annotations of a job give a refusal for the billing.
  def billing_refusal?(annotations)
    BILLING_MESSAGES.any? { |message| annotations.include?(message) }
  end

  # The failed jobs of the last attempt of the run, with their annotations.
  def read_failed_jobs(run:, repository:, run_id:)
    jobs = run.call([
      "gh", "api", "--paginate", "repos/#{repository}/actions/runs/#{run_id}/jobs?filter=latest&per_page=100",
      "--jq", '.jobs[] | select(.conclusion == "failure") | {id, name, labels}'
    ])
    jobs.lines.map do |line|
      data = JSON.parse(line)
      annotations = run.call([ "gh", "api", "--paginate", "repos/#{repository}/check-runs/#{data.fetch("id")}/annotations", "--jq", ".[].message" ])
      Job.new(id: data.fetch("id"), name: data.fetch("name"), labels: data.fetch("labels"), refused: billing_refusal?(annotations))
    end
  end

  # The names of the jobs, for a message.
  def names(jobs)
    jobs.map(&:name).join(", ")
  end
end
