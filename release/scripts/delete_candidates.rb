# Delete the candidates of the published versions.
#
# The release pull request pushes a new candidate after each push to main: CANDIDATE:tree-<git
# tree>. A release copies the candidate of its files to the package of the releases, with the same
# digest. After this copy, the candidate is no longer necessary.
#
# A candidate is an index with a tag. Its children are the images of the 2 platforms and their
# attestations: versions of the package with no tag. A build also pushes one index with no tag for
# each platform: no candidate refers to this index.
#
# The limit of the cleanup is the date of the commit of the newest release tag. If the newest
# published candidate (its tree is the tree of a release tag) is newer, the limit is the date of
# this candidate. The script deletes each version up to the limit. It keeps the newer candidates (the candidates of the next release pull
# request) and each child of these candidates, also an older child. It reads all the indexes before
# the first delete.
#
# GitHub refuses to delete the last version of a package. Thus, if no version stays, the script
# deletes the whole package, and the next candidate makes the package again (test of 2026-11-23).
# The new package has the default settings: a manual setting of the old package does not stay.
# GitHub also refuses to delete the last tagged version of a package. Thus, if no candidate stays
# and the package stays, the script keeps the newest deleted candidate complete. The candidates are
# in a separate package: the script cannot delete a release.
#
# The job cleanup and the runs of the release pull request share the concurrency group
# release-candidates of release-docker.yml. No candidate build pushes between the list of the
# versions and the delete of the package.
require "json"
require "time"
require_relative "actions"

module DeleteCandidates
  # The tags of the releases: the versions YYYY.M.N. The other tags have no effect.
  RELEASE_TAG_PATTERN = /\A\d{4}\.\d+\.\d+\z/
  # The git format of a tag: its name, the tree and the commit date of its commit. A light tag
  # gives %(tree), an annotated tag gives %(*tree).
  TAG_FORMAT = "%(refname:strip=2)%09%(tree)%(*tree)%09%(committerdate:iso-strict)%(*committerdate:iso-strict)"
  # The media types of an index: a child with one of these types has children too.
  INDEX_MEDIA_TYPES = [
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json"
  ].freeze
  # A 401 or a 404 on the package delete is an error of the configuration of the job, not a refusal.
  # GitHub gives 404 if the repository has the role Write, not Admin, on the package (test of
  # 2026-11-23).
  CONFIGURATION_ERROR = /HTTP 40[14]\b/

  # A version of a container package on GitHub. A candidate is an index with the tag tree-<tree>.
  # A platform image or an attestation has no tag.
  PackageVersion = Data.define(:id, :digest, :created_at, :tags) do
    def candidate?
      !tags.empty?
    end
  end
  # A release tag YYYY.M.N, with the tree and the commit date of its commit.
  ReleaseTag = Data.define(:name, :tree, :committed_at)

  module_function

  # The release tags. The checkout must have the tags and their commits. A tag YYYY.M.N with no
  # commit gives a warning, and the script ignores it.
  def release_tags(run:)
    lines = run.call([ "git", "for-each-ref", "--format=#{TAG_FORMAT}", "refs/tags" ]).lines(chomp: true)
    lines.filter_map do |line|
      name, tree, committed_at = line.split("\t")
      next unless RELEASE_TAG_PATTERN.match?(name)

      if tree.to_s.empty? || committed_at.to_s.empty?
        Actions.warning("The tag #{name} does not point to a commit: the cleanup ignores it.")
        next
      end
      ReleaseTag.new(name: name, tree: tree, committed_at: Time.iso8601(committed_at))
    end
  end

  # The newest candidate with the tree of a release, or nil.
  def newest_published_candidate(versions, release_tags)
    published_tags = release_tags.map { |tag| "tree-#{tag.tree}" }
    versions.reject { |version| (version.tags & published_tags).empty? }.max_by(&:created_at)
  end

  # The limit of the cleanup: the date of the commit of the newest release tag, or the date of the
  # newest published candidate if this candidate is newer. The job promote can wait for the build of
  # the head: the candidate then comes after the release commit. An older candidate that a cleanup
  # kept does not move the limit back.
  def cleanup_limit(versions, release_tags)
    published_candidate = newest_published_candidate(versions, release_tags)
    if published_candidate.nil?
      Actions.log("No candidate has the files of a release: the limit is the commit of the newest release tag.")
    end
    [ release_tags.map(&:committed_at).max, published_candidate&.created_at ].compact.max
  end

  # The digests of the children of the index digest in the package candidate (ghcr.io/<owner>/<name>),
  # and of the children of each child index.
  def index_children(candidate, digest, run:)
    index = JSON.parse(run.call([ "docker", "buildx", "imagetools", "inspect", "--raw", "#{candidate}@#{digest}" ]))
    Array(index["manifests"]).flat_map do |child|
      child_digest = child.fetch("digest")
      grandchildren = INDEX_MEDIA_TYPES.include?(child["mediaType"]) ? index_children(candidate, child_digest, run: run) : []
      [ child_digest, *grandchildren ]
    end
  end

  # The versions to delete: each version up to the limit, except the children of the newer
  # candidates.
  def versions_to_delete(versions, limit, kept_digests)
    versions.select { |version| version.created_at <= limit && !kept_digests.include?(version.digest) }
  end

  # The versions of a complete candidate: the newest candidate in versions and its children. Empty if
  # versions has no candidate.
  def complete_candidate(versions, candidate:, run:)
    newest_candidate = versions.select(&:candidate?).max_by(&:created_at)
    return [] if newest_candidate.nil?

    digests = [ newest_candidate.digest, *index_children(candidate, newest_candidate.digest, run: run) ]
    versions.select { |version| digests.include?(version.digest) }
  end

  # Deletes the whole package at path (the API path of the package). Returns false if GitHub
  # refuses the delete.
  def delete_package(path, versions, run:)
    run.call([ "gh", "api", "-X", "DELETE", path ])
    Actions.log("Deleted the package of the candidates (#{versions.size} versions): no candidate stays.")
    true
  rescue Actions::CommandError => error
    if error.stderr.match?(CONFIGURATION_ERROR)
      Actions.error("GitHub did not let the job delete the package of the candidates: give the repository " \
                    "the role Admin on this package (package settings, Manage Actions access).")
      raise
    end
    # Only a refusal (HTTP 4xx) keeps a candidate. After another error, GitHub can delete the package
    # all the same: the job stops.
    raise unless error.stderr.match?(/HTTP 4\d\d/)

    Actions.log(error.stderr)
    Actions.warning("GitHub refused to delete the package of the candidates: the newest deleted candidate stays complete.")
    false
  end

  # Deletes the published candidates of the package candidate (ghcr.io/<owner>/<name>), at path (the
  # API path of the package). Returns the deleted versions, or all the versions if the script
  # deleted the whole package.
  def delete_published_candidates(candidate, path, versions, release_tags, run:)
    limit = cleanup_limit(versions, release_tags)
    newer_candidates = versions.select { |version| version.candidate? && version.created_at > limit }
    kept_digests = newer_candidates.flat_map { |version| index_children(candidate, version.digest, run: run) }
    deleted_versions = versions_to_delete(versions, limit, kept_digests)
    if deleted_versions.empty?
      Actions.log("No version is older than the limit #{limit.iso8601}: nothing to delete.")
      return []
    end

    kept_complete = complete_candidate(deleted_versions, candidate: candidate, run: run)
    all_versions = deleted_versions.size == versions.size
    return versions if all_versions && delete_package(path, versions, run: run)

    # The package stays. GitHub refuses to delete its last tagged version (HTTP 400), and its last
    # version.
    kept_versions = (versions - deleted_versions).none?(&:candidate?) ? kept_complete : []
    kept_versions = [ deleted_versions.max_by(&:created_at) ] if all_versions && kept_versions.empty?
    unless kept_versions.empty?
      Actions.log("The package stays with no other candidate: the versions #{kept_versions.map(&:id).join(", ")} stay.")
      deleted_versions -= kept_versions
    end
    deleted_versions.each do |version|
      run.call([ "gh", "api", "-X", "DELETE", "#{path}/versions/#{version.id}" ])
      Actions.log("Deleted the candidate version #{version.id} (#{version.created_at.iso8601}).")
    end
    deleted_versions
  end

  # The versions in the output of "gh api --paginate --slurp": one JSON array for each page.
  def parse_versions(api_output)
    JSON.parse(api_output).flatten.map do |item|
      PackageVersion.new(
        id: item.fetch("id"),
        digest: item.fetch("name"),
        created_at: Time.iso8601(item.fetch("created_at")),
        tags: Array(item.dig("metadata", "container", "tags"))
      )
    end
  end

  # The API path of the candidate package (ghcr.io/<owner>/<name>). The packages of an organization
  # have a path orgs/, the packages of a user a path users/.
  def package_path(candidate, owner_type:)
    owner, name = candidate.delete_prefix("ghcr.io/").split("/", 2)
    owners = owner_type == "Organization" ? "orgs" : "users"
    "#{owners}/#{owner}/packages/container/#{name}"
  end

  # Deletes the published candidates of the package candidate (ghcr.io/<owner>/<name>). Returns the
  # exit code of the script.
  def clean(candidate, run:)
    owner = candidate.delete_prefix("ghcr.io/").split("/").first
    owner_type = run.call([ "gh", "api", "users/#{owner}", "--jq", ".type" ])
    path = package_path(candidate, owner_type: owner_type)
    begin
      api_output = run.call([ "gh", "api", "--paginate", "--slurp", "#{path}/versions" ])
    rescue Actions::CommandError => error
      raise unless error.stderr.include?("HTTP 404")

      # A token with no access to the package also gets a 404.
      Actions.warning("No candidate package, or the token cannot read it: nothing to delete.")
      return 0
    end

    tags = release_tags(run: run)
    return Actions.error("No release tag: the checkout of the job cleanup must fetch the tags.") if tags.empty?

    delete_published_candidates(candidate, path, parse_versions(api_output), tags, run: run)
    0
  end

  def main
    clean(Actions.read_environment("CANDIDATE"), run: Actions.runner)
  end
end

exit DeleteCandidates.main if $PROGRAM_NAME == __FILE__
