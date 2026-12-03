require_relative "../../release/test/test_helper"
require_relative "../scripts/refused_jobs"

class RefusedJobsTest < Minitest::Test
  REPOSITORY = "owpac/example"
  # The annotation of a job that GitHub refused (test of 2026-11-29).
  BILLING_ANNOTATION = "The job was not started because recent account payments have failed or your spending limit needs " \
    "to be increased. Please check the 'Billing & plans' section in your settings"
  JOBS_COMMAND = [ "gh", "api", "--paginate", "repos/#{REPOSITORY}/actions/runs/7/jobs?filter=latest&per_page=100" ].freeze

  def annotations_command(check_run_id)
    [ "gh", "api", "--paginate", "repos/#{REPOSITORY}/check-runs/#{check_run_id}/annotations" ]
  end

  # The output of the API for the messages: one JSON string for each annotation.
  def annotations_output(*messages)
    messages.map { |message| JSON.generate(message) }.join("\n")
  end

  def test_billing_annotation_is_a_refusal
    assert RefusedJobs.billing_refusal?([ BILLING_ANNOTATION ])
    assert RefusedJobs.billing_refusal?([ "Process completed with exit code 1.", BILLING_ANNOTATION ])
  end

  def test_other_annotation_is_not_a_refusal
    refute RefusedJobs.billing_refusal?([ "Process completed with exit code 1." ])
    refute RefusedJobs.billing_refusal?([ "" ])
    refute RefusedJobs.billing_refusal?([])
  end

  def test_job_with_a_runner_or_a_step_is_started
    assert RefusedJobs.started?({ "runner_name" => "runner-1", "steps" => 4 })
    assert RefusedJobs.started?({ "runner_name" => "", "steps" => 1 })
    refute RefusedJobs.started?({ "runner_name" => "", "steps" => 0 })
    refute RefusedJobs.started?({ "runner_name" => nil, "steps" => 0 })
  end

  def test_read_annotations_keeps_a_message_with_a_new_line
    runner = FakeRunner.new
    runner.respond(annotations_command(11), annotations_output("Line 1\n\nLine 2", BILLING_ANNOTATION))

    messages = RefusedJobs.read_annotations(run: runner, repository: REPOSITORY, check_run_id: 11)

    assert_equal [ "Line 1\n\nLine 2", BILLING_ANNOTATION ], messages
  end

  def test_read_failed_jobs
    runner = FakeRunner.new
    jobs = [
      { "id" => 11, "name" => "CI / test", "labels" => [ "ubuntu-24.04" ], "runner_name" => "", "steps" => 0 },
      { "id" => 12, "name" => "lint", "labels" => [ "ubuntu-latest" ], "runner_name" => nil, "steps" => 0 }
    ]
    runner.respond(JOBS_COMMAND, jobs.map { |data| JSON.generate(data) }.join("\n"))
    runner.respond(annotations_command(11), annotations_output(BILLING_ANNOTATION))
    runner.respond(annotations_command(12), annotations_output("The job exceeded the maximum time limit."))

    failed_jobs = RefusedJobs.read_failed_jobs(run: runner, repository: REPOSITORY, run_id: "7")

    assert_equal [
      RefusedJobs::Job.new(id: 11, name: "CI / test", labels: [ "ubuntu-24.04" ], refused: true),
      RefusedJobs::Job.new(id: 12, name: "lint", labels: [ "ubuntu-latest" ], refused: false)
    ], failed_jobs
  end

  # A step can write the text of GitHub in an annotation: ::error::The job was not started because...
  def test_started_job_with_the_billing_text_is_not_refused
    runner = FakeRunner.new
    jobs = [ { "id" => 13, "name" => "test", "labels" => [ "ubuntu-24.04" ], "runner_name" => "runner-1", "steps" => 5 } ]
    runner.respond(JOBS_COMMAND, jobs.map { |data| JSON.generate(data) }.join("\n"))
    runner.respond(annotations_command(13), annotations_output(BILLING_ANNOTATION))

    failed_jobs = RefusedJobs.read_failed_jobs(run: runner, repository: REPOSITORY, run_id: "7")

    assert_equal [ RefusedJobs::Job.new(id: 13, name: "test", labels: [ "ubuntu-24.04" ], refused: false) ], failed_jobs
    assert_empty runner.calls_with(annotations_command(13))
  end
end
