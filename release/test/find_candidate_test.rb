require "json"
require_relative "test_helper"
require_relative "../scripts/find_candidate"

class FindCandidateTest < Minitest::Test
  REPOSITORY = "owpac/example"
  REPOSITORY_ID = 101
  NAME = "release-files-2026.12.1-#{"a" * 64}".freeze
  LIST = [ "gh", "api", "--paginate", "--slurp", "repos/#{REPOSITORY}/actions/artifacts?name=#{NAME}&per_page=100" ].freeze

  def setup
    @runner = FakeRunner.new
    @runner.respond([ "gh", "api", "repos/#{REPOSITORY}", "--jq", ".id" ], REPOSITORY_ID.to_s)
  end

  def artifact(id, created_at:, branch: "release", head_repository_id: REPOSITORY_ID, expired: false, name: NAME)
    {
      "id" => id, "name" => name, "expired" => expired, "created_at" => created_at,
      "workflow_run" => { "id" => id * 10, "repository_id" => REPOSITORY_ID, "head_repository_id" => head_repository_id, "head_branch" => branch }
    }
  end

  def list(*artifacts)
    @runner.respond(LIST, JSON.generate([ { "artifacts" => artifacts } ]))
  end

  def find
    FindCandidate.find(NAME, repository: REPOSITORY, run: @runner)
  end

  def test_name_of_the_candidate
    assert_equal "release-files-2026.12.1-abc", FindCandidate.artifact_name("2026.12.1", "abc")
  end

  def test_finds_the_newest_candidate_of_the_release_branch
    list(artifact(1, created_at: "2026-12-01T10:00:00Z"), artifact(2, created_at: "2026-12-02T10:00:00Z"))

    assert_equal FindCandidate::Candidate.new(id: 2, run_id: 20, created_at: "2026-12-02T10:00:00Z"), find
  end

  def test_ignores_an_artifact_of_a_fork
    list(artifact(1, created_at: "2026-12-01T10:00:00Z", head_repository_id: 999))

    assert_nil find
  end

  def test_ignores_an_artifact_of_another_branch
    list(artifact(1, created_at: "2026-12-01T10:00:00Z", branch: "feat/menu"))

    assert_nil find
  end

  def test_ignores_an_expired_artifact
    list(artifact(1, created_at: "2026-12-01T10:00:00Z", expired: true))

    assert_nil find
  end

  def test_ignores_an_artifact_with_another_name
    list(artifact(1, created_at: "2026-12-01T10:00:00Z", name: "#{NAME}-other"))

    assert_nil find
  end

  def test_reads_all_the_pages
    pages = [ { "artifacts" => [ artifact(1, created_at: "2026-12-01T10:00:00Z") ] }, { "artifacts" => [ artifact(2, created_at: "2026-12-03T10:00:00Z") ] } ]
    @runner.respond(LIST, JSON.generate(pages))

    assert_equal 2, find.id
  end
end
