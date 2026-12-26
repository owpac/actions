# The code that the 2 jobs of bundler-audit-fix.yml share: run bundler-audit on Gemfile.lock and
# read its report, and read the versions of Gemfile.lock.
#
# bundler-audit compares the gems of Gemfile.lock with ruby-advisory-db. The script installs the
# version of bundler-audit of Gemfile.lock: the check bundler-audit of the project uses the same
# version. bundler-audit reads only Gemfile.lock: the gems of the project need no installation.
#
# bundler-audit stops with the exit code 1 if it finds an advisory, and also after an error. The
# report file tells the difference: an error writes no report.
#
# The job audit runs this file with the Ruby of the project, and the job pull-request with the Ruby
# of the runner. The file reads Gemfile.lock as text, with no Bundler: the 2 Bundler versions can
# be different.
require "json"
require "tmpdir"
require_relative "../../release/scripts/actions"

module BundlerAudit
  LOCKFILE = "Gemfile.lock"
  # The result of the job audit for the job pull-request.
  RESULT_FILE = "result.json"

  # An advisory of a gem of Gemfile.lock. id is the GHSA ID if the advisory has one, else the CVE
  # ID, else the ID of ruby-advisory-db.
  Finding = Data.define(:gem, :version, :id, :url, :title, :patched_versions)

  # The result of an audit: the advisories of the gems, and the insecure sources (http:// or git://).
  Report = Data.define(:findings, :insecure_sources) do
    # The names of the gems with an advisory, in alphabetical order.
    def vulnerable_gems
      findings.map(&:gem).uniq.sort
    end

    def clean?
      findings.empty? && insecure_sources.empty?
    end
  end

  # A gem of the specs of a source of Gemfile.lock: 4 spaces, the name, then the version and the
  # platform in parentheses, for example "    nokogiri (1.19.7-x86_64-linux-gnu)". The lines of
  # the dependencies of a gem have 6 spaces.
  LOCKED_SPEC = /^    ([^\s(]+) \(([^)\s]+)\)$/

  module_function

  # Writes a line of the log, with the name of the workflow.
  def say(message)
    Actions.log("bundler-audit-fix: #{message}")
  end

  # Each gem line of the specs of the content of Gemfile.lock: [name, version, platform]. As for
  # Bundler, the text after the first "-" is the platform. A line with no platform has the platform
  # "ruby".
  def locked_specs(lockfile)
    lockfile.scan(LOCKED_SPEC).map do |name, text|
      version, platform = text.split("-", 2)
      [ name, version, platform || "ruby" ]
    end
  end

  # The version of each gem of the content of Gemfile.lock: { name => version }. For a gem with more
  # than one platform, the highest version.
  def locked_versions(lockfile)
    locked_specs(lockfile).group_by(&:first).transform_values do |specs|
      specs.map { |_name, version, _platform| version }.max_by { |version| Gem::Version.new(version) }
    end
  end

  # The gems with a new version, a new gem or a removed gem, from 2 results of locked_versions:
  # [gem, from, to], in alphabetical order. A new gem has no from, a removed gem no to.
  def changed_versions(before, after)
    (before.keys | after.keys).sort.filter_map do |gem|
      [ gem, before[gem], after[gem] ] unless before[gem] == after[gem]
    end
  end

  # The version of the gem bundler-audit in the content of Gemfile.lock, or nil.
  def bundler_audit_version(lockfile)
    locked_versions(lockfile)["bundler-audit"]
  end

  def install(version, run:)
    run.call([ "gem", "install", "bundler-audit", "--version", version, "--no-document" ])
  end

  # The ID of an advisory of the JSON report: GHSA-..., CVE-... or the ID of ruby-advisory-db.
  def advisory_id(advisory)
    return "GHSA-#{advisory["ghsa"]}" unless advisory["ghsa"].to_s.empty?
    return "CVE-#{advisory["cve"]}" unless advisory["cve"].to_s.empty?

    advisory.fetch("id")
  end

  # Reads the JSON report of bundler-audit check --format json.
  def parse(json)
    results = JSON.parse(json).fetch("results")
    findings = results.select { |result| result.fetch("type") == "unpatched_gem" }.map do |result|
      advisory = result.fetch("advisory")
      Finding.new(
        gem: result.fetch("gem").fetch("name"),
        version: result.fetch("gem").fetch("version"),
        id: advisory_id(advisory),
        url: advisory["url"].to_s,
        title: advisory["title"].to_s,
        patched_versions: Array(advisory["patched_versions"])
      )
    end
    insecure_sources = results.select { |result| result.fetch("type") == "insecure_source" }.map { |result| result.fetch("source") }
    Report.new(findings: findings, insecure_sources: insecure_sources)
  end

  # Runs bundler-audit on Gemfile.lock of the current folder, and returns its report. With update,
  # bundler-audit downloads the last ruby-advisory-db first. config is the ignore file of
  # bundler-audit: a missing file ignores no advisory.
  def audit(config:, update:, run:)
    Dir.mktmpdir("bundler-audit") do |directory|
      report = File.join(directory, "report.json")
      command = [ "bundler-audit", "check", "--quiet", "--format", "json", "--output", report, "--config", config ]
      command << "--update" if update
      begin
        run.call(command)
      rescue Actions::CommandError
        raise unless File.size?(report)
      end
      raise ArgumentError, "bundler-audit wrote no report" unless File.size?(report)

      parse(File.read(report))
    end
  end
end
