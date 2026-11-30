# Find the candidate of release-files.yml: the artifact of the release pull request with the files
# of a key.
#
# The job candidate of release-files.yml uploads the artifact release-files-<version>-<key>
# (plan_build.rb gives the key). A run of a fork, or of another branch, can also upload an artifact
# with this name. Thus the script keeps only an artifact that has not expired, from a run of the
# branch release of this repository.
#
# In the job release, the script gives the outputs artifact-id and run-id of the newest candidate of
# ARTIFACT. With no candidate, the job stops with an error: the release publishes only the files of
# the release pull request.
require "json"
require_relative "actions"
require_relative "find_version"

module FindCandidate
  PREFIX = "release-files"
  RECOVERY_HELP = "https://github.com/owpac/actions#a-release-of-files-with-no-candidate"

  # An artifact of the release pull request: its id, the run that uploaded it, and its date.
  Candidate = Data.define(:id, :run_id, :created_at)

  module_function

  # The name of the candidate of a version and a key.
  def artifact_name(version, key)
    "#{PREFIX}-#{version}-#{key}"
  end

  # The artifacts in the output of "gh api --paginate --slurp": one JSON object for each page.
  def parse_artifacts(api_output)
    JSON.parse(api_output).flat_map { |page| page.fetch("artifacts") }
  end

  # True if the artifact has not expired, and comes from a run of the branch release of the
  # repository repository_id (not from a fork).
  def release_artifact?(artifact, repository_id)
    workflow_run = artifact["workflow_run"] || {}
    !artifact.fetch("expired") &&
      workflow_run["head_branch"] == FindVersion::RELEASE_BRANCH &&
      workflow_run["repository_id"] == repository_id &&
      workflow_run["head_repository_id"] == repository_id
  end

  # The newest candidate with this name in repository (owner/name, with the id repository_id), or
  # nil.
  def find(name, repository:, repository_id:, run:)
    api_output = run.call([ "gh", "api", "--paginate", "--slurp", "repos/#{repository}/actions/artifacts?name=#{name}&per_page=100" ])
    artifacts = parse_artifacts(api_output).select { |artifact| artifact.fetch("name") == name && release_artifact?(artifact, repository_id) }
    newest = artifacts.max_by { |artifact| artifact.fetch("created_at") }
    return nil if newest.nil?

    Candidate.new(id: newest.fetch("id"), run_id: newest.dig("workflow_run", "id"), created_at: newest.fetch("created_at"))
  end

  def main
    name = Actions.read_environment("ARTIFACT")
    candidate = find(
      name,
      repository: Actions.read_environment("REPOSITORY"), repository_id: Actions.read_environment("REPOSITORY_ID").to_i, run: Actions.runner
    )
    if candidate.nil?
      return Actions.error("No candidate #{name} from the release pull request: the release publishes only the files that the " \
                           "release pull request built. Read #{RECOVERY_HELP}")
    end

    Actions.log("The candidate #{name} comes from the run #{candidate.run_id} (#{candidate.created_at}).")
    Actions.write_outputs("artifact-id" => candidate.id, "run-id" => candidate.run_id)
    0
  end
end

exit FindCandidate.main if $PROGRAM_NAME == __FILE__
