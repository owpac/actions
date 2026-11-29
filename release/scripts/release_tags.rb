# The release tags: the versions YYYY.M.N (CalVer). The other tags have no effect.
require_relative "actions"

module ReleaseTags
  PATTERN = /\A(\d{4})\.(\d+)\.(\d+)\z/

  module_function

  # The numbers of a version YYYY.M.N, to sort the versions. Raises ArgumentError for another text.
  def version_key(version)
    match = PATTERN.match(version)
    raise ArgumentError, "Not a version YYYY.M.N: #{version.inspect}" if match.nil?

    match.captures.map(&:to_i)
  end

  # The release tags in tags, from the oldest to the newest.
  def sorted(tags)
    tags.grep(PATTERN).sort_by { |tag| version_key(tag) }
  end

  # The newest release tag, or nil.
  def newest(tags)
    sorted(tags).last
  end

  # The oldest release tag, or nil.
  def oldest(tags)
    sorted(tags).first
  end

  # The newest release tag before version, or nil.
  def previous(tags, version)
    sorted(tags).select { |tag| (version_key(tag) <=> version_key(version)).negative? }.last
  end

  # The tags of the git repository in the current folder.
  def from_git(run:)
    run.call([ "git", "tag", "--list" ]).lines(chomp: true)
  end

  # The tags of a GitHub repository (owner/name), from the API: the job needs no checkout.
  def from_github(repository, run:)
    refs = run.call([ "gh", "api", "--paginate", "repos/#{repository}/git/matching-refs/tags/", "--jq", ".[].ref" ])
    refs.lines(chomp: true).map { |ref| ref.delete_prefix("refs/tags/") }
  end
end
