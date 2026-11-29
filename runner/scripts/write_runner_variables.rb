# Write or delete the repository variables RUNNER_X64 and RUNNER_ARM64: the runners of the Linux
# jobs of the project. The jobs switch and return of runner-switch.yml run this script with the
# token of the GitHub App: GITHUB_TOKEN cannot write the variables.
#
# The script changes only the variables that do not have the wanted value. Thus two runs at the same
# time give the same result.
require "json"
require_relative "../../release/scripts/actions"

module WriteRunnerVariables
  NAMES = [ "RUNNER_X64", "RUNNER_ARM64" ].freeze

  # A change of a variable. A value nil deletes the variable.
  Change = Data.define(:name, :value)

  module_function

  # The variables that do not have the wanted value. wanted gives a value for each name, or nil to
  # delete the variable.
  def changes(current, wanted)
    wanted.filter_map do |name, value|
      next if value.nil? ? !current.key?(name) : current[name] == value

      Change.new(name: name, value: value)
    end
  end

  def command(change, repository:)
    if change.value.nil?
      [ "gh", "variable", "delete", change.name, "--repo", repository ]
    else
      [ "gh", "variable", "set", change.name, "--body", change.value, "--repo", repository ]
    end
  end

  # The variables of the repository: {name => value}.
  def read_variables(run:, repository:)
    variables = JSON.parse(run.call([ "gh", "variable", "list", "--repo", repository, "--json", "name,value" ]))
    variables.to_h { |variable| [ variable.fetch("name"), variable.fetch("value") ] }
  end

  # The wanted values of the action set or delete.
  def wanted_values(action, runner_x64:, runner_arm64:)
    case action
    when "set" then { "RUNNER_X64" => runner_x64, "RUNNER_ARM64" => runner_arm64 }
    when "delete" then NAMES.to_h { |name| [ name, nil ] }
    end
  end

  def main
    run = Actions.runner
    repository = Actions.read_environment("REPOSITORY")
    action = Actions.read_environment("ACTION")
    wanted = wanted_values(
      action,
      runner_x64: Actions.read_environment("SWITCH_RUNNER_X64"),
      runner_arm64: Actions.read_environment("SWITCH_RUNNER_ARM64")
    )
    return Actions.error("The action is #{action.inspect}: give set or delete.") if wanted.nil?

    changes = changes(read_variables(run: run, repository: repository), wanted)
    Actions.log("The variables #{NAMES.join(" and ")} already have the wanted values.") if changes.empty?
    changes.each do |change|
      run.call(command(change, repository: repository))
      Actions.log(change.value.nil? ? "Deleted #{change.name}." : "#{change.name}=#{change.value}")
    end
    0
  end
end

exit WriteRunnerVariables.main if $PROGRAM_NAME == __FILE__
