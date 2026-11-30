# Delete the candidates of release-files.yml after the release of VERSION.
#
# A candidate is the artifact release-files-<version>-<key> of the release pull request. After the
# release of VERSION, the script deletes each candidate of VERSION and of an older version: an
# older version that has no release never gets one (for example the version of a month that ended).
# It keeps the candidates of a newer version: the next release pull request.
#
# The job release runs this script after the release, in the concurrency group release-candidates:
# no build of the release pull request runs at the same time. If GitHub refuses a delete, the script
# gives a warning and continues: the release is published, and each artifact expires after its
# retention-days.
require_relative "actions"
require_relative "find_candidate"
require_relative "release_tags"

module DeleteArtifacts
  CANDIDATE_NAME = /\A#{Regexp.escape(FindCandidate::PREFIX)}-(\d{4}\.\d+\.\d+)-\h{64}\z/

  module_function

  # The artifacts to delete after the release of version: the candidates of version and of the older
  # versions that have not expired.
  def artifacts_to_delete(artifacts, version)
    released = ReleaseTags.version_key(version)
    artifacts.select do |artifact|
      match = CANDIDATE_NAME.match(artifact.fetch("name"))
      match && !artifact.fetch("expired") && (ReleaseTags.version_key(match[1]) <=> released) <= 0
    end
  end

  # Deletes the candidates of version and of the older versions in repository. Returns the number of
  # deleted artifacts.
  def clean(repository, version, run:)
    begin
      api_output = run.call([ "gh", "api", "--paginate", "--slurp", "repos/#{repository}/actions/artifacts?per_page=100" ])
    rescue Actions::CommandError => error
      Actions.warning("GitHub did not give the artifacts: no cleanup. #{error.stderr.strip}")
      return 0
    end

    artifacts = FindCandidate.parse_artifacts(api_output)
    deleted = artifacts_to_delete(artifacts, version).count do |artifact|
      run.call([ "gh", "api", "-X", "DELETE", "repos/#{repository}/actions/artifacts/#{artifact.fetch("id")}" ])
      Actions.log("Deleted the candidate #{artifact.fetch("name")} (#{artifact.fetch("id")}).")
      true
    rescue Actions::CommandError => error
      Actions.warning("GitHub did not delete the candidate #{artifact.fetch("name")}: #{error.stderr.strip}")
      false
    end
    Actions.log("Deleted #{deleted} candidates of #{version} and of the older versions.")
    deleted
  end

  def main
    clean(Actions.read_environment("REPOSITORY"), Actions.read_environment("VERSION"), run: Actions.runner)
    0
  end
end

exit DeleteArtifacts.main if $PROGRAM_NAME == __FILE__
