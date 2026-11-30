require "json"
require_relative "test_helper"
require_relative "../scripts/delete_artifacts"

class DeleteArtifactsTest < Minitest::Test
  include CaptureOutput

  REPOSITORY = "owpac/example"
  LIST = [ "gh", "api", "--paginate", "--slurp", "repos/#{REPOSITORY}/actions/artifacts?per_page=100" ].freeze
  KEY = "b" * 64

  def setup
    @runner = FakeRunner.new
  end

  def artifact(id, name, expired: false)
    { "id" => id, "name" => name, "expired" => expired }
  end

  def clean(*artifacts)
    @runner.respond(LIST, JSON.generate([ { "artifacts" => artifacts } ]))
    standard_output { @deleted = DeleteArtifacts.clean(REPOSITORY, "2026.12.2", run: @runner) }
  end

  def deleted_ids
    @runner.calls_with([ "gh", "api", "-X", "DELETE" ]).map { |command| command.last.split("/").last.to_i }
  end

  def test_deletes_the_candidates_of_the_version_and_of_the_older_versions
    output = clean(
      artifact(1, "release-files-2026.12.2-#{KEY}"),
      artifact(2, "release-files-2026.12.1-#{KEY}"),
      artifact(3, "release-files-2026.11.9-#{KEY}")
    )

    assert_equal [ 1, 2, 3 ], deleted_ids
    assert_includes output, "Deleted 3 candidates"
  end

  def test_keeps_the_candidates_of_a_newer_version
    clean(artifact(1, "release-files-2026.12.3-#{KEY}"), artifact(2, "release-files-2026.12.10-#{KEY}"))

    assert_empty deleted_ids
  end

  def test_keeps_the_other_artifacts
    clean(artifact(1, "release-files-part-default"), artifact(2, "digests-amd64"), artifact(3, "release-files-2026.12.1-short"))

    assert_empty deleted_ids
  end

  def test_ignores_an_expired_candidate
    clean(artifact(1, "release-files-2026.12.1-#{KEY}", expired: true))

    assert_empty deleted_ids
  end

  def test_a_refused_delete_gives_a_warning_and_continues
    @runner.fail([ "gh", "api", "-X", "DELETE", "repos/#{REPOSITORY}/actions/artifacts/1" ], "gh: Forbidden (HTTP 403)")

    output = clean(artifact(1, "release-files-2026.12.1-#{KEY}"), artifact(2, "release-files-2026.12.2-#{KEY}"))

    assert_equal [ 1, 2 ], deleted_ids
    assert_equal 1, @deleted
    assert_includes output, "::warning::GitHub did not delete the candidate release-files-2026.12.1-#{KEY}"
  end

  def test_an_error_of_the_list_gives_a_warning
    @runner.fail(LIST, "gh: Bad credentials (HTTP 401)")

    output = standard_output { @deleted = DeleteArtifacts.clean(REPOSITORY, "2026.12.2", run: @runner) }

    assert_equal 0, @deleted
    assert_includes output, "::warning::GitHub did not give the artifacts"
  end
end
