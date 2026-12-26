# Shared helpers of the tests of the dependency scripts. Run all the tests from the folder dependency:
# ruby -e 'Dir.glob("test/*_test.rb").sort.each { |file| require File.expand_path(file) }'
require "json"
require_relative "../../release/test/test_helper"

module AuditReports
  # An advisory of the JSON report of bundler-audit.
  def advisory(gem, version, id:, ghsa: nil, cve: nil, patched: [ ">= 9.9.9" ])
    {
      "type" => "unpatched_gem",
      "gem" => { "name" => gem, "version" => version },
      "advisory" => {
        "id" => id, "ghsa" => ghsa, "cve" => cve, "url" => "https://example.com/#{id}",
        "title" => "A problem in #{gem}", "patched_versions" => patched
      }
    }
  end

  # The JSON report of bundler-audit with these results.
  def report_json(*results)
    JSON.generate("version" => "0.9.3", "created_at" => "2026-12-26", "results" => results)
  end

  # A runner for BundlerAudit.audit: each bundler-audit command writes the next report of reports
  # at the path of --output, then stops with the exit code 1 if the report has a result. The
  # runner keeps the calls.
  def audit_runner(reports)
    calls = []
    run = lambda do |command, strip: true|
      calls << command
      next "" unless command.first == "bundler-audit"

      report = reports.shift
      File.write(command[command.index("--output") + 1], report)
      raise Actions::CommandError.new(command, "") unless JSON.parse(report).fetch("results").empty?

      ""
    end
    [ run, calls ]
  end
end
