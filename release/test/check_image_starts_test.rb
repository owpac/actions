require "socket"
require_relative "test_helper"
require_relative "../scripts/check_image_starts"

class CheckImageStartsTest < Minitest::Test
  include CaptureOutput

  # A clock that advances by 1 second at each read.
  def clock
    seconds = 0
    -> { seconds += 1 }
  end

  def wait(healthy:, running: -> { true }, timeout_seconds: 10)
    CheckImageStarts.wait_until_healthy(healthy: healthy, running: running, timeout_seconds: timeout_seconds, clock: clock, pause: -> { })
  end

  def test_image_that_answers_is_healthy
    answers = [ false, false, true ]

    assert_equal :healthy, wait(healthy: -> { answers.shift })
  end

  def test_container_that_stops_fails_at_once
    assert_equal :stopped, wait(healthy: -> { false }, running: -> { false })
  end

  def test_image_that_never_answers_reaches_the_time_limit
    assert_equal :timeout, wait(healthy: -> { false }, timeout_seconds: 5)
  end

  def check_again(answers, running: -> { true })
    waits = 0
    result = CheckImageStarts.check_again(healthy: -> { answers.shift }, running: running, wait: -> { waits += 1 })
    [ result, waits ]
  end

  def test_container_that_still_answers_passes_the_second_check
    assert_equal [ :healthy, 1 ], check_again([ true ])
  end

  # The image of an app that answers GET /up, then stops: for example Solid Queue in Puma with no
  # database of the queue.
  def test_container_that_stops_after_its_answer_fails_the_second_check
    assert_equal [ :stopped_after_answer, 1 ], check_again([ true ], running: -> { false })
  end

  def test_container_that_no_longer_answers_fails_the_second_check
    assert_equal [ :no_second_answer, 1 ], check_again([ false ])
  end

  def test_failure_reasons
    expected_reasons = {
      stopped: "The container stopped before it answered GET /up",
      timeout: "The container did not answer GET /up in 180 s",
      stopped_after_answer: "The container answered GET /up, then stopped in the next 15 s",
      no_second_answer: "The container answered GET /up, but it did not answer 15 s later"
    }

    expected_reasons.each do |result, reason|
      assert_equal reason, CheckImageStarts.failure_reason(result, timeout_seconds: 180, stable_seconds: 15)
    end
  end

  def test_healthy_is_not_a_failure
    assert_raises(ArgumentError) { CheckImageStarts.failure_reason(:healthy, timeout_seconds: 180, stable_seconds: 15) }
  end

  def test_environment_lines_keep_the_values
    lines = CheckImageStarts.environment_lines("DATABASE_URL=postgres://a:b@host:5432/db?x=1\n\n  BASE_URL=http://localhost:3000  \n")

    assert_equal [ "DATABASE_URL=postgres://a:b@host:5432/db?x=1", "BASE_URL=http://localhost:3000" ], lines
  end

  def test_database_url_gives_the_4_databases_of_rails
    lines = CheckImageStarts.database_lines("postgres://release:start-test@host.docker.internal:5432/release_production")

    assert_equal [
      "DATABASE_URL=postgres://release:start-test@host.docker.internal:5432/release_production",
      "CACHE_DATABASE_URL=postgres://release:start-test@host.docker.internal:5432/release_production_cache",
      "QUEUE_DATABASE_URL=postgres://release:start-test@host.docker.internal:5432/release_production_queue",
      "CABLE_DATABASE_URL=postgres://release:start-test@host.docker.internal:5432/release_production_cable"
    ], lines
  end

  def test_no_database_url_gives_no_line
    assert_empty CheckImageStarts.database_lines("")
  end

  def test_later_line_replaces_the_variable_at_its_position
    lines = CheckImageStarts.unique_lines([ "DATABASE_URL=postgres://a", "QUEUE_DATABASE_URL=postgres://b", "DATABASE_URL=postgres://c", "BASE_URL=x=y" ])

    assert_equal [ "DATABASE_URL=postgres://c", "QUEUE_DATABASE_URL=postgres://b", "BASE_URL=x=y" ], lines
  end

  # A local server that sends answer to the first client, then closes the connection. Returns the
  # URL of GET /up on this server.
  def server_url(answer)
    server = TCPServer.new("127.0.0.1", 0)
    @server_thread = Thread.new do
      client = server.accept
      client.gets
      client.write(answer)
      client.close
      server.close
    end
    URI("http://127.0.0.1:#{server.addr[1]}/up")
  end

  def teardown
    @server_thread&.join(5)
  end

  def test_answer_200_passes_the_health_check
    assert CheckImageStarts.health_check_passes?(server_url("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nup"))
  end

  # Net::HTTPBadResponse: the check fails, and the loop sends the request again.
  def test_answer_that_is_not_http_fails_the_health_check
    refute CheckImageStarts.health_check_passes?(server_url("not an HTTP answer\r\n\r\n"))
  end

  def test_closed_connection_fails_the_health_check
    refute CheckImageStarts.health_check_passes?(server_url(""))
  end

  def test_error_of_docker_rm_gives_a_warning
    runner = FakeRunner.new
    runner.fail([ "docker", "rm" ], "Error response from daemon: removal of container is already in progress\n")

    output = standard_output { CheckImageStarts.remove_container(run: runner) }

    assert_equal [ "docker", "rm", "--force", "release-start-test" ], runner.calls.last
    assert_includes output, "::warning::The job did not remove the container release-start-test: Error response from daemon"
  end

  def test_missing_container_is_not_removed
    runner = FakeRunner.new
    runner.fail([ "docker", "inspect" ], "No such object")

    CheckImageStarts.remove_container(run: runner)

    assert_equal [ [ "docker", "inspect", "release-start-test" ] ], runner.calls
  end

  def test_random_value_is_new_and_long
    lines = CheckImageStarts.environment_lines("SECRET_KEY_BASE=<random>")

    assert_match(/\ASECRET_KEY_BASE=\h{128}\z/, lines.first)
  end
end
