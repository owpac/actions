require_relative "../../release/test/test_helper"
require_relative "../scripts/refused_jobs"

class RefusedJobsTest < Minitest::Test
  REPOSITORY = "owpac/example"
  # The annotation of a job that GitHub refused (test of 2026-11-29).
  BILLING_ANNOTATION = "The job was not started because recent account payments have failed or your spending limit needs " \
    "to be increased. Please check the 'Billing & plans' section in your settings"

  def test_billing_annotation_is_a_refusal
    assert RefusedJobs.billing_refusal?(BILLING_ANNOTATION)
  end

  def test_other_annotation_is_not_a_refusal
    refute RefusedJobs.billing_refusal?("Process completed with exit code 1.")
    refute RefusedJobs.billing_refusal?("")
  end

  def test_read_failed_jobs
    runner = FakeRunner.new
    jobs = [ { "id" => 11, "name" => "CI / test", "labels" => [ "ubuntu-24.04" ] }, { "id" => 12, "name" => "lint", "labels" => [ "ubuntu-latest" ] } ]
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/actions/runs/7/jobs?filter=latest&per_page=100" ], jobs.map { |data| JSON.generate(data) }.join("\n"))
    runner.respond([ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs/11/annotations" ], "Process completed with exit code 1.\n#{BILLING_ANNOTATION}")

    failed_jobs = RefusedJobs.read_failed_jobs(run: runner, repository: REPOSITORY, run_id: "7")

    assert_equal [
      RefusedJobs::Job.new(id: 11, name: "CI / test", labels: [ "ubuntu-24.04" ], refused: true),
      RefusedJobs::Job.new(id: 12, name: "lint", labels: [ "ubuntu-latest" ], refused: false)
    ], failed_jobs
  end
end
