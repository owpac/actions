# Update the gems of Gemfile.lock that have a security advisory: the job audit of
# bundler-audit-fix.yml.
#
# The script runs in the checkout of the default branch of the project, with the Ruby and the
# Bundler of the project (ruby/setup-ruby): bundle lock resolves the gems for this Ruby. It uses only
# the standard library of Ruby 3.2, as the other scripts: the project must use Ruby 3.2 or later.
#
#   1. Install bundler-audit (bundler_audit.rb), then audit Gemfile.lock with the last
#      ruby-advisory-db.
#   2. For the gems with an advisory, run bundle lock --update <gems> --conservative level after
#      level: --patch --strict, then --minor --strict, then with no level. After each level, audit
#      again: the next level updates only the gems that still have an advisory. Thus each gem gets
#      the update of the lowest level that removes its advisories: the last version of this level.
#      --conservative keeps the shared dependencies: if a fix needs a newer shared dependency, the
#      advisory stays. If bundle lock stops with an error, the script goes to the next level. If
#      the errors leave all the advisories, the script stops with the last error and writes no
#      result: the job pull-request does not run, and the open pull request stays.
#   3. Write result.json and the new Gemfile.lock in RESULT_DIRECTORY, for the job pull-request.
#
# result.json gives the state, the fixed advisories, and the advisories and the insecure sources
# that stay. The job pull-request reads the versions from the 2 Gemfile.lock files. The states:
#   - clean: no advisory and no insecure source.
#   - fixed: Gemfile.lock changed, and no advisory stays.
#   - partial: Gemfile.lock changed and removed advisories, but advisories or insecure sources
#     stay.
#   - unchanged: no update removed an advisory. The new versions of Gemfile.lock, if any, fix
#     nothing: the job pull-request opens no pull request.
#
# The script changes only Gemfile.lock of the folder: it runs no git command and needs no token.
# Thus it can run alone, for example in a test. AUDIT_CONFIG gives the ignore file of bundler-audit.
require "fileutils"
require "json"
require_relative "bundler_audit"

module BundlerAuditFix
  LOCKFILE = BundlerAudit::LOCKFILE
  # The options of bundle lock --update, level after level, from the smallest update.
  LEVELS = [
    [ "--patch", "--strict" ],
    [ "--minor", "--strict" ],
    []
  ].freeze

  # The content of result.json. fixed and remaining are lists of BundlerAudit::Finding.
  Result = Data.define(:state, :fixed, :remaining, :insecure_sources) do
    def to_h
      { state: state, fixed: fixed.map(&:to_h), remaining: remaining.map(&:to_h), insecure_sources: insecure_sources }
    end
  end

  module_function

  # Updates the gems with an advisory, level after level, and audits again after each level.
  # Returns the last report, and the errors of bundle lock.
  def update_gems(report, config:, run:)
    errors = []
    LEVELS.each do |options|
      gems = report.vulnerable_gems
      break if gems.empty?

      command = [ "bundle", "lock", "--update", *gems, "--conservative", *options ]
      BundlerAudit.say(command.join(" "))
      begin
        run.call(command)
      rescue Actions::CommandError => e
        errors << "#{command.join(" ")} stopped with an error: #{e.stderr.strip}"
        Actions.warning(errors.last)
        next
      end
      report = BundlerAudit.audit(config: config, update: false, run: run)
    end
    [ report, errors ]
  end

  # The error that stops the job audit, or nil: bundle lock stopped with an error, and no update
  # removed an advisory. Then the state unchanged is not sure: for example, bundle lock cannot read
  # a private source.
  def update_failure(result, errors)
    return nil if errors.empty? || result.state != "unchanged"

    "No update removes an advisory, and bundle lock stopped with an error. #{errors.last}"
  end

  # The result of the first and the last audits, with the changed versions of Gemfile.lock.
  def make_result(first, last, updates)
    fixed = first.findings.reject { |finding| last.findings.any? { |other| other.gem == finding.gem && other.id == finding.id } }
    state =
      if first.clean? then "clean"
      elsif updates.empty? || fixed.empty? then "unchanged"
      elsif last.clean? then "fixed"
      else "partial"
      end
    Result.new(state: state, fixed: fixed, remaining: last.findings, insecure_sources: last.insecure_sources)
  end

  # The text of a finding for the log: the gem, its version and the advisory.
  def finding_text(finding)
    "#{finding.gem} #{finding.version}: #{finding.id} #{finding.title}"
  end

  def main
    run = Actions.runner
    config = Actions.read_environment("AUDIT_CONFIG")
    result_directory = Actions.read_environment("RESULT_DIRECTORY")
    return Actions.error("The project has no #{LOCKFILE}: run bundle lock, then commit #{LOCKFILE}.") unless File.exist?(LOCKFILE)

    before = File.read(LOCKFILE)
    version = BundlerAudit.bundler_audit_version(before)
    return Actions.error("#{LOCKFILE} has no bundler-audit: add the gem bundler-audit to the Gemfile.") if version.nil?

    BundlerAudit.install(version, run: run)
    first = BundlerAudit.audit(config: config, update: true, run: run)
    first.findings.each { |finding| BundlerAudit.say("advisory: #{finding_text(finding)}") }
    first.insecure_sources.each { |source| BundlerAudit.say("insecure source: #{source}") }
    last, errors = update_gems(first, config: config, run: run)
    updates = BundlerAudit.changed_versions(BundlerAudit.locked_versions(before), BundlerAudit.locked_versions(File.read(LOCKFILE)))
    result = make_result(first, last, updates)
    failure = update_failure(result, errors)
    return Actions.error(failure) if failure

    FileUtils.mkdir_p(result_directory)
    File.write(File.join(result_directory, BundlerAudit::RESULT_FILE), "#{JSON.pretty_generate(result.to_h)}\n")
    FileUtils.cp(LOCKFILE, File.join(result_directory, LOCKFILE))
    updates.each { |gem, from, to| BundlerAudit.say("#{gem}: #{from || "(new)"} -> #{to || "(removed)"}") }
    result.remaining.each { |finding| Actions.warning("The advisory stays: #{finding_text(finding)}") }
    BundlerAudit.say("state #{result.state}")
    0
  end
end

exit BundlerAuditFix.main if $PROGRAM_NAME == __FILE__
