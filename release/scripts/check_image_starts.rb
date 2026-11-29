# Start the image, and check that it answers GET /up.
#
# The jobs build run this check on the image of each platform, before they give it a tag: an image
# that does not start never gets a tag. The container starts as in a real installation: a bridge
# network and the port 3000. With START_DATABASE_URL, the database is a service of the job on the
# runner: the container finds it at host.docker.internal.
#
# The script checks the image 2 times. GET /up of Rails reads no database and does not check
# Solid Queue: an image can answer, then stop. For example, Solid Queue in Puma stops Puma if its
# database does not exist. Thus, after the first answer, the script waits STABLE_SECONDS. Then the
# container must still run and answer GET /up again.
#
# Environment:
#   IMAGE_REFERENCE         the image to start, already in Docker
#   START_DATABASE_URL      the URL of a PostgreSQL database, with no query (optional). The
#                           container gets DATABASE_URL, and CACHE_DATABASE_URL, QUEUE_DATABASE_URL
#                           and CABLE_DATABASE_URL: the same URL with the suffixes _cache, _queue
#                           and _cable (the databases of Solid Cache, Solid Queue and Solid Cable).
#   CONTAINER_ENVIRONMENT   the other variables of the container, one KEY=value on each line. The
#                           value <random> gives a new random value, for example for
#                           SECRET_KEY_BASE. A line replaces a variable of START_DATABASE_URL with
#                           the same name.
#   START_TIMEOUT_SECONDS   the time limit of the start (default 180)
#   STABLE_SECONDS          the time between the first answer and the 2nd check (default 15)
require "net/http"
require "securerandom"
require_relative "actions"

module CheckImageStarts
  CONTAINER_NAME = "release-start-test"
  PORT = 3000
  HEALTH_URL = URI("http://localhost:#{PORT}/up")
  RANDOM_VALUE = "<random>"
  DEFAULT_TIMEOUT_SECONDS = 180
  DEFAULT_STABLE_SECONDS = 15
  REQUEST_TIMEOUT_SECONDS = 5
  PAUSE_SECONDS = 2
  # The variables of the databases of a Rails app, and the suffix of the name of each database.
  DATABASE_SUFFIXES = {
    "DATABASE_URL" => "",
    "CACHE_DATABASE_URL" => "_cache",
    "QUEUE_DATABASE_URL" => "_queue",
    "CABLE_DATABASE_URL" => "_cable"
  }.freeze

  module_function

  # The lines of the env file of the container. <random> becomes a new random value.
  def environment_lines(container_environment)
    container_environment.each_line(chomp: true).map(&:strip).reject(&:empty?).map do |line|
      name, value = line.split("=", 2)
      value = SecureRandom.hex(64) if value == RANDOM_VALUE
      "#{name}=#{value}"
    end
  end

  # The lines of the variables of the databases, for the URL of the primary database. Empty if
  # the URL is empty.
  def database_lines(database_url)
    return [] if database_url.empty?

    DATABASE_SUFFIXES.map { |name, suffix| "#{name}=#{database_url}#{suffix}" }
  end

  # The lines with one line for each name. A later line replaces an earlier line with the same
  # name, at the position of the earlier line.
  def unique_lines(lines)
    lines.to_h { |line| line.split("=", 2) }.map { |name, value| "#{name}=#{value}" }
  end

  # Waits until the check passes. Returns :healthy, :stopped if the container stopped, or :timeout.
  # healthy, running, clock and pause are callables: the tests give fakes.
  def wait_until_healthy(healthy:, running:, timeout_seconds:, clock:, pause:)
    limit = clock.call + timeout_seconds
    loop do
      return :healthy if healthy.call
      return :stopped unless running.call
      return :timeout if clock.call >= limit

      pause.call
    end
  end

  # The 2nd check, after the first answer. Returns :healthy if the container still runs and answers,
  # :stopped_after_answer if the container stopped, or :no_second_answer. healthy, running and wait
  # are callables: the tests give fakes.
  def check_again(healthy:, running:, wait:)
    wait.call
    return :stopped_after_answer unless running.call

    healthy.call ? :healthy : :no_second_answer
  end

  # The message of a failed start, for a result of wait_until_healthy or check_again.
  def failure_reason(result, timeout_seconds:, stable_seconds:)
    case result
    when :stopped then "The container stopped before it answered GET /up"
    when :timeout then "The container did not answer GET /up in #{timeout_seconds} s"
    when :stopped_after_answer then "The container answered GET /up, then stopped in the next #{stable_seconds} s"
    when :no_second_answer then "The container answered GET /up, but it did not answer #{stable_seconds} s later"
    else raise ArgumentError, "Not a failure: #{result.inspect}"
    end
  end

  # True if GET /up at url gives 200. The short timeouts keep the time limit of the start correct: a
  # container that accepts the connection but does not answer stops the call after 5 s. An answer
  # that is not correct HTTP (Net::HTTPBadResponse, Net::ProtocolError) is not a pass: the loop
  # sends the request again.
  def health_check_passes?(url = HEALTH_URL)
    response = Net::HTTP.start(url.host, url.port, open_timeout: REQUEST_TIMEOUT_SECONDS, read_timeout: REQUEST_TIMEOUT_SECONDS) do |http|
      http.get(url.path)
    end
    response.is_a?(Net::HTTPOK)
  rescue SystemCallError, IOError, Net::ReadTimeout, Net::OpenTimeout, Net::HTTPBadResponse, Net::ProtocolError
    false
  end

  def container_running?
    Actions.run([ "docker", "inspect", "--format", "{{.State.Running}}", CONTAINER_NAME ]) == "true"
  rescue Actions::CommandError
    false
  end

  def main
    image = Actions.read_environment("IMAGE_REFERENCE")
    timeout_seconds = Integer(ENV.fetch("START_TIMEOUT_SECONDS", DEFAULT_TIMEOUT_SECONDS))
    stable_seconds = Integer(ENV.fetch("STABLE_SECONDS", DEFAULT_STABLE_SECONDS))
    env_file = File.join(Actions.read_environment("RUNNER_TEMP"), "container.env")
    lines = database_lines(ENV.fetch("START_DATABASE_URL", "")) + environment_lines(ENV.fetch("CONTAINER_ENVIRONMENT", ""))
    File.write(env_file, unique_lines(lines).join("\n") + "\n")

    Actions.run([
      "docker", "run", "--detach", "--name", CONTAINER_NAME, "--publish", "#{PORT}:#{PORT}",
      "--add-host", "host.docker.internal:host-gateway", "--env-file", env_file, image
    ])
    healthy = -> { health_check_passes? }
    running = -> { container_running? }
    result = wait_until_healthy(
      healthy: healthy,
      running: running,
      timeout_seconds: timeout_seconds,
      clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
      pause: -> { sleep PAUSE_SECONDS }
    )
    if result == :healthy
      Actions.log("#{image} answers #{HEALTH_URL}. Check again in #{stable_seconds} s.")
      result = check_again(healthy: healthy, running: running, wait: -> { sleep stable_seconds })
    end
    return finish_with_success(image, stable_seconds) if result == :healthy

    show_container_logs
    reason = failure_reason(result, timeout_seconds: timeout_seconds, stable_seconds: stable_seconds)
    Actions.error("#{image}: #{reason} (#{HEALTH_URL}). The logs of the container are above.")
  ensure
    remove_container(run: Actions.runner)
  end

  def finish_with_success(image, stable_seconds)
    Actions.log("#{image} still answers #{HEALTH_URL} after #{stable_seconds} s.")
    0
  end

  def show_container_logs
    output, = Open3.capture2e("docker", "logs", CONTAINER_NAME)
    Actions.log(output)
  end

  # Removes the container, if it exists. An error of docker rm gives a warning: it must not replace
  # the result of the check.
  def remove_container(run:)
    run.call([ "docker", "rm", "--force", CONTAINER_NAME ]) if container_exists?(run: run)
  rescue Actions::CommandError => error
    Actions.warning("The job did not remove the container #{CONTAINER_NAME}: #{error.stderr.strip}")
  end

  def container_exists?(run:)
    run.call([ "docker", "inspect", CONTAINER_NAME ])
    true
  rescue Actions::CommandError
    false
  end
end

exit CheckImageStarts.main if $PROGRAM_NAME == __FILE__
