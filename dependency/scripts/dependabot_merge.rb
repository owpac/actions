# Enable the auto-merge of a pull request of Dependabot if it fixes security advisories: the job
# merge of dependabot-merge.yml.
#
# The script first refuses a pull request that dependabot/fetch-metadata refused (METADATA_OUTCOME
# is not success), or a pull request with more than one commit (COMMITS): fetch-metadata examines
# only the first commit, and a second commit can come from a person or another bot. In these 2
# cases, the script removes the auto-merge of an earlier run, and fails.
#
# dependabot/fetch-metadata gives the updated dependencies (UPDATED_DEPENDENCIES, the output
# updated-dependencies-json). For each dependency, the script reads the advisories of the global
# advisory database of GitHub (GET /advisories, a public API) that affect the old version and the
# new version. The dependency fixes an advisory if an advisory affects the old version and not the
# new version. The API needs no permission: GITHUB_TOKEN of a run of Dependabot can read it.
#
# The script enables the auto-merge (squash) only if each dependency:
#   - fixes an advisory, with an update type of SECURITY_UPDATE_TYPES (the input
#     security-update-types), or
#   - has an update type of UPDATE_TYPES (the input update-types).
# If not, the script removes an auto-merge that an earlier run enabled. It keeps an auto-merge that
# a person enabled.
#
# In doubt, the dependency fixes no advisory: an empty version, or an ecosystem with no name in
# ECOSYSTEMS. If the API gives an error, the run fails after the removal of the auto-merge. GH_TOKEN,
# NUMBER, HEAD_SHA and BASE give the token, the pull request, its head and its base branch: the
# auto-merge refuses a pull request with a newer head.
require "json"
require_relative "fix_pull_request"

module DependabotMerge
  # The ecosystem of the branch of Dependabot (dependabot/<ecosystem>/...) and its name in the
  # advisory database.
  ECOSYSTEMS = {
    "bundler" => "rubygems",
    "cargo" => "rust",
    "github_actions" => "actions",
    "npm_and_yarn" => "npm",
    "pip" => "pip",
    "uv" => "pip"
  }.freeze
  UPDATE_TYPES = [ "version-update:semver-patch", "version-update:semver-minor", "version-update:semver-major" ].freeze
  # The login of the bot of GITHUB_TOKEN, as the API gives it.
  WORKFLOW_BOTS = [ "github-actions", "github-actions[bot]" ].freeze

  Dependency = Data.define(:name, :ecosystem, :previous_version, :new_version, :update_type)
  # merge: true if the dependency allows the auto-merge. reason: the text for the summary. error:
  # true if the advisory database gave an error.
  Decision = Data.define(:dependency, :merge, :reason, :error)

  module_function

  # The dependencies of the output updated-dependencies-json of dependabot/fetch-metadata.
  def parse_dependencies(json)
    JSON.parse(json).map do |dependency|
      Dependency.new(
        name: dependency.fetch("dependencyName"),
        ecosystem: dependency["packageEcosystem"].to_s,
        previous_version: dependency["prevVersion"].to_s,
        new_version: dependency["newVersion"].to_s,
        update_type: dependency["updateType"].to_s
      )
    end
  end

  # The update types of an input of the workflow, one on each line. input is the name of the input.
  # Raises ArgumentError for an unknown update type.
  def parse_update_types(text, input:)
    update_types = Actions.input_lines(text)
    unknown = update_types - UPDATE_TYPES
    raise ArgumentError, "Unknown update types in the input #{input}: #{unknown.join(", ")}. Give #{UPDATE_TYPES.join(", ")}." unless unknown.empty?

    update_types
  end

  # The GHSA IDs of the advisories that affect the version of a package.
  def advisories(ecosystem, name, version, run:)
    run.call([
      "gh", "api", "--paginate", "--method", "GET", "/advisories",
      "-f", "ecosystem=#{ecosystem}", "-f", "affects=#{name}@#{version}", "-f", "per_page=100", "--jq", ".[].ghsa_id"
    ]).lines(chomp: true).reject(&:empty?)
  end

  # The GHSA IDs of the advisories that the update removes. Empty for an ecosystem with no name in
  # ECOSYSTEMS or an empty version. Raises Actions::CommandError if the API gives an error.
  def fixed_advisories(dependency, run:)
    ecosystem = ECOSYSTEMS[dependency.ecosystem]
    return [] if ecosystem.nil? || dependency.previous_version.empty? || dependency.new_version.empty?

    advisories(ecosystem, dependency.name, dependency.previous_version, run: run) -
      advisories(ecosystem, dependency.name, dependency.new_version, run: run)
  end

  # The decision for one dependency.
  def decide(dependency, update_types:, security_update_types:, run:)
    fixed = fixed_advisories(dependency, run: run)
    type = dependency.update_type
    type_text = type.empty? ? "the unknown update type" : type
    if !fixed.empty? && security_update_types.include?(type)
      decision(dependency, merge: true, reason: "fixes #{fixed.join(", ")}")
    elsif update_types.include?(type)
      decision(dependency, merge: true, reason: "#{type} is in update-types")
    elsif !fixed.empty?
      decision(dependency, merge: false, reason: "fixes #{fixed.join(", ")}, but #{type_text} is not in security-update-types")
    else
      decision(dependency, merge: false, reason: "fixes no advisory, and #{type_text} is not in update-types")
    end
  rescue Actions::CommandError => e
    Actions.warning("The advisories of #{dependency.name} are not available: #{e.message}")
    Decision.new(dependency: dependency, merge: false, reason: "the advisory database gave an error", error: true)
  end

  def decision(dependency, merge:, reason:)
    Decision.new(dependency: dependency, merge: merge, reason: reason, error: false)
  end

  # The summary of the job: a table of the decisions.
  def summary(decisions, merge:)
    rows = decisions.map do |decision|
      dependency = decision.dependency
      "| #{dependency.name} | #{dependency.previous_version} | #{dependency.new_version} | #{decision.merge ? "yes" : "no"} | #{decision.reason} |"
    end
    result = merge ? "The workflow enabled the auto-merge." : "The workflow did not enable the auto-merge."
    [ result, "", "| Dependency | From | To | Auto-merge | Reason |", "|------------|------|----|------------|--------|", *rows ].join("\n")
  end

  # Removes the auto-merge of the pull request, if the bot of the workflow enabled it.
  def disable_auto_merge_of_workflow(number, run:)
    enabled_by = run.call([ "gh", "pr", "view", number, "--json", "autoMergeRequest", "--jq", ".autoMergeRequest.enabledBy.login // empty" ])
    return unless WORKFLOW_BOTS.include?(enabled_by)

    run.call([ "gh", "pr", "merge", number, "--disable-auto" ])
    Actions.log("Removed the auto-merge that an earlier run enabled.")
  end

  # Decides for the dependencies, then enables or removes the auto-merge of the pull request
  # number. Returns the exit code of the script.
  def process(dependencies, update_types:, security_update_types:, number:, head:, base:, run:)
    decisions = dependencies.map { |dependency| decide(dependency, update_types: update_types, security_update_types: security_update_types, run: run) }
    merge = !decisions.empty? && decisions.all?(&:merge)
    decisions.each { |decision| Actions.log("#{decision.dependency.name}: #{decision.reason}") }
    Actions.write_summary(summary(decisions, merge: merge))
    unless merge
      disable_auto_merge_of_workflow(number, run: run)
      return decisions.any?(&:error) ? Actions.error("The advisory database of GitHub gave an error: run the workflow again.") : 0
    end

    error = FixPullRequest.enable_auto_merge(number, head: head, base: base, run: run)
    return Actions.error(error) if error

    Actions.log("Enabled the auto-merge of ##{number}.")
    0
  end

  # Why the script refuses the pull request before it reads the dependencies, or nil.
  # metadata_outcome is the outcome of the step of dependabot/fetch-metadata, and commits the number
  # of commits of the pull request.
  def refusal(metadata_outcome:, commits:)
    return "dependabot/fetch-metadata refused the pull request, for example for a commit of another author" unless metadata_outcome == "success"
    return "The pull request has #{commits} commits, not 1: a person or another bot changed it" unless commits == "1"

    nil
  end

  # Refuses the pull request: removes the auto-merge of an earlier run. Returns the exit code of the
  # script.
  def refuse(number, reason, run:)
    disable_auto_merge_of_workflow(number, run: run)
    Actions.error("#{reason}: no auto-merge.")
  end

  def main
    run = Actions.runner
    number = Actions.read_environment("NUMBER")
    reason = refusal(metadata_outcome: ENV.fetch("METADATA_OUTCOME", ""), commits: Actions.read_environment("COMMITS"))
    return refuse(number, reason, run: run) if reason

    process(
      parse_dependencies(Actions.read_environment("UPDATED_DEPENDENCIES")),
      update_types: parse_update_types(ENV.fetch("UPDATE_TYPES", ""), input: "update-types"),
      security_update_types: parse_update_types(ENV.fetch("SECURITY_UPDATE_TYPES", ""), input: "security-update-types"),
      number: number,
      head: Actions.read_environment("HEAD_SHA"),
      base: Actions.read_environment("BASE"),
      run: run
    )
  end
end

exit DependabotMerge.main if $PROGRAM_NAME == __FILE__
