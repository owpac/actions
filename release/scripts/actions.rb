# Helpers for the release scripts that run in GitHub Actions.
#
# The workflows give the values in environment variables, and read the results in the file
# GITHUB_OUTPUT. The scripts run the commands git, gh and docker with Actions.run: the tests give
# a fake runner in its place. The scripts use only the standard library of Ruby 3.2, the Ruby of
# the runners. The job audit of bundler-audit-fix.yml loads this file with the Ruby of the project:
# Ruby 3.2 or later.
require "open3"

# Ruby keeps the output of a pipe in a buffer. In GitHub Actions, the standard output is a pipe,
# thus each log line gets the time of the end of the script. With sync, each line goes out at once.
$stdout.sync = true

module Actions
  # A command stopped with an exit code that is not 0.
  class CommandError < StandardError
    attr_reader :command, :stderr

    def initialize(command, stderr)
      @command = command
      @stderr = stderr
      super("#{command.join(" ").inspect} failed: #{stderr.strip}")
    end
  end

  module_function

  # Runs a command, with no shell, and returns its standard output. Raises CommandError if the exit
  # code is not 0. With strip, the output has no spaces at the start and the end. The output can
  # have bytes that are not UTF-8, for example a file name: the spaces are removed byte by byte.
  def run(command, strip: true)
    output, error_output, status = Open3.capture3(*command)
    raise CommandError.new(command, error_output) unless status.success?

    strip ? output.b.strip.force_encoding(output.encoding) : output
  end

  # The runner of the scripts: an object with call(command).
  def runner
    method(:run)
  end

  # Returns the value of an environment variable that the workflow gives.
  def read_environment(name)
    ENV.fetch(name) { raise KeyError, "The workflow does not give the variable #{name.inspect}" }
  end

  # Gives results to the next steps and jobs of the workflow.
  def write_outputs(outputs)
    File.open(read_environment("GITHUB_OUTPUT"), "a") do |file|
      outputs.each { |name, value| file.puts("#{name}=#{value}") }
    end
  end

  # The lines of an input of a workflow (one item on each line), with no spaces at the start and at
  # the end. The empty lines and the lines that start with # have no effect.
  def input_lines(text)
    text.each_line(chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
  end

  # The items that are more than one time in list.
  def duplicates(list)
    list.tally.select { |_item, count| count > 1 }.keys
  end

  # The name of the bot user of a GitHub App: the author of its commits.
  def app_bot(app_slug)
    "#{app_slug}[bot]"
  end

  # Gives the next commits of the checkout the name of the bot user of a GitHub App, and its
  # noreply address with the ID of the bot user: GitHub then shows the avatar of the App.
  def use_app_identity(app_slug, run:)
    bot = app_bot(app_slug)
    bot_id = run.call([ "gh", "api", "users/#{app_slug}%5Bbot%5D", "--jq", ".id" ])
    run.call([ "git", "config", "user.name", bot ])
    run.call([ "git", "config", "user.email", "#{bot_id}+#{bot}@users.noreply.github.com" ])
  end

  # The number of the open pull request from branch to base, or an empty text. A pull request from a
  # fork can also have a branch with this name: the scripts never edit it.
  def open_pull_request_number(branch, base:, run:)
    run.call([
      "gh", "pr", "list", "--head", branch, "--base", base, "--state", "open",
      "--json", "number,isCrossRepository", "--jq", "map(select(.isCrossRepository | not)) | .[0].number // empty"
    ])
  end

  # Adds Markdown to the summary of the job, if the workflow gives GITHUB_STEP_SUMMARY.
  def write_summary(markdown)
    path = ENV.fetch("GITHUB_STEP_SUMMARY", "")
    return if path.empty?

    File.open(path, "a") { |file| file.puts(markdown) }
  end

  # Writes a line of the log of the step.
  def log(message)
    puts message
  end

  # Writes a warning: GitHub shows it on the summary page of the run.
  def warning(message)
    puts "::warning::#{message}"
  end

  # Writes an error that GitHub shows on the summary page of the run. Returns the exit code of a
  # failed script.
  def error(message)
    puts "::error::#{message}"
    1
  end
end
