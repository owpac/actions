require_relative "../../release/test/test_helper"
require_relative "../scripts/write_runner_variables"

class WriteRunnerVariablesTest < Minitest::Test
  REPOSITORY = "owpac/example"
  SWITCH = { "RUNNER_X64" => "ubicloud-standard-2", "RUNNER_ARM64" => "ubicloud-standard-2-arm" }.freeze
  DELETE = { "RUNNER_X64" => nil, "RUNNER_ARM64" => nil }.freeze

  def change(name, value)
    WriteRunnerVariables::Change.new(name: name, value: value)
  end

  def test_set_writes_the_missing_variables
    changes = WriteRunnerVariables.changes({ "RELEASE_APP_CLIENT_ID" => "Iv1" }, SWITCH)

    assert_equal [ change("RUNNER_X64", "ubicloud-standard-2"), change("RUNNER_ARM64", "ubicloud-standard-2-arm") ], changes
  end

  def test_set_writes_only_a_variable_with_another_value
    changes = WriteRunnerVariables.changes({ "RUNNER_X64" => "ubicloud-standard-2", "RUNNER_ARM64" => "ubicloud-standard-4-arm" }, SWITCH)

    assert_equal [ change("RUNNER_ARM64", "ubicloud-standard-2-arm") ], changes
  end

  def test_set_with_the_wanted_values_changes_nothing
    assert_empty WriteRunnerVariables.changes(SWITCH.dup, SWITCH)
  end

  def test_delete_deletes_only_the_variables_that_exist
    changes = WriteRunnerVariables.changes({ "RUNNER_X64" => "ubicloud-standard-2", "RELEASE_APP_CLIENT_ID" => "Iv1" }, DELETE)

    assert_equal [ change("RUNNER_X64", nil) ], changes
  end

  def test_delete_with_no_variable_changes_nothing
    assert_empty WriteRunnerVariables.changes({}, DELETE)
  end

  def test_commands
    assert_equal [ "gh", "variable", "set", "RUNNER_X64", "--body", "ubicloud-standard-2", "--repo", REPOSITORY ],
      WriteRunnerVariables.command(change("RUNNER_X64", "ubicloud-standard-2"), repository: REPOSITORY)
    assert_equal [ "gh", "variable", "delete", "RUNNER_X64", "--repo", REPOSITORY ],
      WriteRunnerVariables.command(change("RUNNER_X64", nil), repository: REPOSITORY)
  end

  def test_wanted_values
    assert_equal SWITCH, WriteRunnerVariables.wanted_values("set", runner_x64: "ubicloud-standard-2", runner_arm64: "ubicloud-standard-2-arm")
    assert_equal DELETE, WriteRunnerVariables.wanted_values("delete", runner_x64: "ubicloud-standard-2", runner_arm64: "ubicloud-standard-2-arm")
    assert_nil WriteRunnerVariables.wanted_values("keep", runner_x64: "ubicloud-standard-2", runner_arm64: "ubicloud-standard-2-arm")
  end

  def test_read_variables
    runner = FakeRunner.new
    runner.respond([ "gh", "variable", "list" ], JSON.generate([ { "name" => "RUNNER_X64", "value" => "ubicloud-standard-2" } ]))

    assert_equal({ "RUNNER_X64" => "ubicloud-standard-2" }, WriteRunnerVariables.read_variables(run: runner, repository: REPOSITORY))
    assert_equal [ [ "gh", "variable", "list", "--repo", REPOSITORY, "--json", "name,value" ] ], runner.calls
  end
end
