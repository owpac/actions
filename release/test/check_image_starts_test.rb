require_relative "test_helper"
require_relative "../scripts/check_image_starts"

class CheckImageStartsTest < Minitest::Test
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

  def test_random_value_is_new_and_long
    lines = CheckImageStarts.environment_lines("SECRET_KEY_BASE=<random>")

    assert_match(/\ASECRET_KEY_BASE=\h{128}\z/, lines.first)
  end
end
