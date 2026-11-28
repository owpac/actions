# The configuration of git-cliff for the changelog and the notes of the releases.
#
# release/cliff.toml is a template. The scripts write a copy of it for the project that calls the
# workflow: the name of the project replaces @PROJECT_NAME@, and the GitHub repository (owner/name)
# replaces @REPOSITORY@. Each call of git-cliff gives this copy with --config: the project has no
# cliff.toml of its own. Without --config, git-cliff uses its default settings, with no error.
#
# Environment:
#   REPOSITORY     the GitHub repository of the project (owner/name)
#   PROJECT_NAME   the name of the project in the changelog. If it is empty, the scripts use the
#                  name of the repository.
#   RUNNER_TEMP    the folder of the copy
require_relative "actions"

module Cliff
  TEMPLATE = File.expand_path("../cliff.toml", __dir__)
  PLACEHOLDER = /@[A-Z_]+@/

  module_function

  # The name of the project: the given name, or the name of the repository without its owner. A
  # run of a schedule has no github.event.repository: the workflow cannot give the name itself.
  def project_name(name, repository)
    name = name.to_s.strip
    name.empty? ? repository.split("/").last : name
  end

  # The template with the name of the project and its repository. Raises ArgumentError if a
  # placeholder stays.
  def fill(template, name:, repository:)
    config = template.gsub("@PROJECT_NAME@", name).gsub("@REPOSITORY@", repository)
    placeholder = config[PLACEHOLDER]
    raise ArgumentError, "The template of git-cliff has an unknown placeholder: #{placeholder}" if placeholder

    config
  end

  # Writes the configuration of the project in folder, and returns its path.
  def write_config(folder, name:, repository:)
    path = File.join(folder, "cliff.toml")
    File.write(path, fill(File.read(TEMPLATE), name: name, repository: repository))
    path
  end

  # Writes the configuration of the project from the environment of the workflow, and returns its
  # path.
  def config_from_environment
    repository = Actions.read_environment("REPOSITORY")
    name = project_name(ENV.fetch("PROJECT_NAME", ""), repository)
    write_config(Actions.read_environment("RUNNER_TEMP"), name: name, repository: repository)
  end

  # The git-cliff command with the configuration of the project.
  def command(config, *arguments)
    [ "git", "cliff", "--config", config, *arguments ]
  end
end
