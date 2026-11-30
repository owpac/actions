# Shared helpers of the tests of the release scripts. Run all the tests from the folder release:
# ruby -Iscripts -Itest -e 'Dir.glob("test/*_test.rb").sort.each { |file| require File.expand_path(file) }'
require "minitest/autorun"
require "stringio"
require_relative "../scripts/actions"

# A command runner that gives prepared outputs and keeps the calls. A response is the output of the
# command, or an Actions::CommandError to raise. The runner uses the response of the longest prefix
# of the command. A command with no response gives an empty output.
class FakeRunner
  attr_reader :calls

  def initialize
    @responses = {}
    @calls = []
  end

  def respond(prefix, response)
    @responses[prefix] = response
  end

  def fail(prefix, stderr = "")
    respond(prefix, Actions::CommandError.new(prefix, stderr))
  end

  # Gives the responses in order to the commands of prefix. The last response stays.
  def respond_in_order(prefix, responses)
    @responses[prefix] = responses.dup
  end

  # The calls that start with prefix.
  def calls_with(prefix)
    @calls.select { |command| command.first(prefix.size) == prefix }
  end

  def call(command, strip: true)
    @calls << command
    matching_prefixes = @responses.keys.select { |prefix| command.first(prefix.size) == prefix }
    return "" if matching_prefixes.empty?

    response = @responses.fetch(matching_prefixes.max_by(&:size))
    response = response.size > 1 ? response.shift : response.first if response.is_a?(Array)
    raise response if response.is_a?(Actions::CommandError)

    response
  end
end

module CaptureOutput
  # The standard output of the block.
  def standard_output
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end
end
