# Open, update or close the pull request of bundler-audit-fix.yml: the job pull-request.
#
# The job audit (bundler_audit_fix.rb) gives result.json and the new Gemfile.lock in
# RESULT_DIRECTORY. This job runs in the checkout of the audited commit, with the token of the
# GitHub App (GH_TOKEN, and the credentials of the checkout). APP_SLUG gives the slug of the App:
# the commit has the name of the App. DEFAULT_BRANCH gives the base of the pull request.
#
# The job audit ran the code of third parties. Thus this script uses its 2 files with care:
#   - Gemfile.lock: the script reads the changed versions from the old and the new Gemfile.lock. It
#     refuses a new Gemfile.lock with other sources, other dependencies, a new gem or an older
#     version: a fix only updates the versions of the gems that it has.
#   - result.json: the state selects the action, and the advisories go into the text of the pull
#     request. The script refuses an unknown state.
#
# The states of result.json:
#   - clean: close the open pull request of the fix, and delete its branch. If a person changed the
#     branch, the script keeps it.
#   - unchanged: close the open pull request of the fix, which an older commit gave. The run fails:
#     a person ignores the advisory or changes the Gemfile.
#   - fixed or partial: write the branch bundler-audit-fix again from the audited commit, with the
#     new Gemfile.lock, and open or update its pull request. Then enable the auto-merge. If the
#     branch is already the audited commit with this Gemfile.lock, the script does not push: the
#     checks do not start again. With partial, the run fails after the pull request.
#
# The run also fails if the fix waits for a person. GitHub sends an email for a failed scheduled
# run:
#   - The last commit of the branch is not a commit of the App: a person changed the branch. The
#     script does not push, to keep the commit of the person.
#   - The pull request is open for more than MAX_OPEN_DAYS days: for example, a check fails with
#     the new version.
require "json"
require_relative "bundler_audit"
require_relative "fix_pull_request"

module BundlerAuditPullRequest
  BRANCH = "bundler-audit-fix"
  LOCKFILE = BundlerAudit::LOCKFILE
  STATES = [ "clean", "fixed", "partial", "unchanged" ].freeze
  # After this number of days, an open pull request of the fix waits for a person.
  MAX_OPEN_DAYS = 3
  # The sections of Gemfile.lock that a fix must keep. A fix changes the specs of the sources GEM,
  # PLATFORMS, CHECKSUMS and BUNDLED WITH only.
  KEPT_SECTIONS = [ "GIT", "PATH", "PLUGIN SOURCE", "DEPENDENCIES", "RUBY VERSION" ].freeze
  HELP = <<~TEXT.strip
    bundler-audit finds security advisories in the gems of %<base>s. The workflow bundler-audit-fix updates these gems with bundle lock --update --conservative: for each gem, the update of the lowest level (patch, minor, then major) that removes its advisories.
    The workflow updates this pull request each day, and closes it when %<base>s has no advisory. The auto-merge merges it after the required checks.
  TEXT
  IGNORE_HELP = "Add the advisories to the ignore file of bundler-audit, or change the Gemfile."
  REMAINING_HELP = "No update removes these advisories. #{IGNORE_HELP}"
  NEW_GEM_HELP = "Update these gems by hand: bundle update <gem> --conservative."
  PERSON_HELP = "The last commit of the branch #{BRANCH} is a commit of %<author>s, not of the App: the workflow does not " \
    "push, to keep this commit. Merge or close the pull request yourself, then delete the branch."
  OPEN_HELP = "The pull request #%<number>s is open for more than %<days>d days: read its checks, then merge or close it " \
    "yourself."

  module_function

  # The parts of a Gemfile.lock that a fix must keep: the sections of KEPT_SECTIONS, and the remote
  # of each source.
  def kept_parts(lockfile)
    sections = lockfile.split(/^(?=\S)/)
    kept = sections.select { |section| KEPT_SECTIONS.include?(section.lines.first.strip) }
    remotes = lockfile.scan(/^  remote: .*$/)
    [ kept, remotes ]
  end

  # The changed versions from the old Gemfile.lock to the new one: [gem, from, to].
  def lockfile_updates(old_lockfile, new_lockfile)
    BundlerAudit.changed_versions(BundlerAudit.locked_versions(old_lockfile), BundlerAudit.locked_versions(new_lockfile))
  end

  # The gems of the new Gemfile.lock that are not in the old one.
  def new_gems(old_lockfile, new_lockfile)
    (BundlerAudit.locked_specs(new_lockfile).map(&:first) - BundlerAudit.locked_specs(old_lockfile).map(&:first)).uniq
  end

  # The gems with an older version in a line of the new Gemfile.lock. The function compares each
  # line with the line of the same platform in the old Gemfile.lock, or with the highest old version
  # for a new platform. It reads each line: a second line of a gem cannot hide an older version.
  def older_gems(old_lockfile, new_lockfile)
    old_versions = BundlerAudit.locked_specs(old_lockfile).to_h { |name, version, platform| [ [ name, platform ], version ] }
    highest = BundlerAudit.locked_versions(old_lockfile)
    BundlerAudit.locked_specs(new_lockfile).filter_map do |name, version, platform|
      old_version = old_versions.fetch([ name, platform ], highest[name])
      name if old_version && Gem::Version.new(version) < Gem::Version.new(old_version)
    end.uniq
  end

  # The lines of specs that the script cannot read: lines with 4 spaces and no LOCKED_SPEC, for
  # example "    nokogiri (1.10.0)!" or a line with "\r". Bundler can read some of them: they can
  # hide a gem.
  def unread_specs(lockfile)
    lockfile.scan(/^ {4}(?! ).*$/).grep_v(BundlerAudit::LOCKED_SPEC)
  end

  # Why the new Gemfile.lock is not a fix of the old one, or nil.
  def lockfile_refusal(old_lockfile, new_lockfile)
    unless kept_parts(old_lockfile) == kept_parts(new_lockfile)
      return "The new #{LOCKFILE} changes its sources or its dependencies, not only the versions: no pull request."
    end
    return "The new #{LOCKFILE} has lines that the script cannot read: #{unread_specs(new_lockfile).map(&:inspect).join(", ")}." unless unread_specs(new_lockfile).empty?

    added = new_gems(old_lockfile, new_lockfile)
    return "The fix adds new gems: #{added.join(", ")}. #{NEW_GEM_HELP}" unless added.empty?

    older = older_gems(old_lockfile, new_lockfile)
    return "The new #{LOCKFILE} has older versions: #{older.join(", ")}. No pull request." unless older.empty?

    nil
  end

  # Why the workflow must not push the branch, or nil: a person added a commit to the branch.
  def person_refusal(app_slug, run:)
    return nil unless FixPullRequest.fetch(BRANCH, run: run)

    author = FixPullRequest.author(BRANCH, run: run)
    format(PERSON_HELP, author: author) unless author == Actions.app_bot(app_slug)
  end

  # The updates of the gems with an advisory, for the title. The body gives all the updates, for
  # example a dependency that a new version needs.
  def advisory_updates(result, updates)
    vulnerable = (result.fetch("fixed") + result.fetch("remaining")).map { |finding| finding.fetch("gem") }
    updates.select { |gem, _from, to| vulnerable.include?(gem) && to }
  end

  # The number of fixed advisories, as text: "1 security advisory", "5 security advisories".
  def advisories_text(count)
    count == 1 ? "1 security advisory" : "#{count} security advisories"
  end

  # The title of the pull request, and the subject of its commit.
  def title(result, updates)
    gems = advisory_updates(result, updates)
    subject =
      case gems.size
      when 0 then "the gems"
      when 1 then gems.first.then { |gem, from, to| "#{gem} from #{from} to #{to}" }
      when 2 then gems.map(&:first).join(" and ")
      else "#{gems.size} gems"
      end
    "fix(deps): update #{subject} for #{advisories_text(result.fetch("fixed").map { |finding| finding.fetch("id") }.uniq.size)}"
  end

  # A line of a list for an advisory: the gem, a link to the advisory, and its title.
  def finding_line(finding)
    id = finding.fetch("id")
    link = finding.fetch("url").empty? ? id : "[#{id}](#{finding.fetch("url")})"
    "- #{finding.fetch("gem")} #{finding.fetch("version")}: #{link} #{finding.fetch("title")}".rstrip
  end

  # The body of the pull request: the help, the updates, the fixed advisories, and the advisories
  # and the insecure sources that stay.
  def body(result, updates, base:)
    rows = updates.map { |gem, from, to| "| #{gem} | #{from} | #{to || "(removed)"} |" }
    parts = [
      format(HELP, base: base),
      [ "| Gem | From | To |", "|-----|------|----|", *rows ].join("\n"),
      [ "Fixed advisories:", "", *result.fetch("fixed").map { |finding| finding_line(finding) } ].join("\n")
    ]
    parts << remaining_text(result) unless all_fixed?(result)
    "#{parts.join("\n\n")}\n"
  end

  # True if no advisory and no insecure source stays.
  def all_fixed?(result)
    result.fetch("remaining").empty? && result.fetch("insecure_sources").empty?
  end

  # The advisories and the insecure sources that stay, with the help.
  def remaining_text(result)
    lines = [ "The advisories and the insecure sources that stay:", "", *result.fetch("remaining").map { |finding| finding_line(finding) } ]
    lines.concat(result.fetch("insecure_sources").map { |source| "- Insecure source: #{source}. Use https." })
    lines.push("", REMAINING_HELP) unless result.fetch("remaining").empty?
    lines.join("\n")
  end

  # The commit message: the title, then the updates.
  def commit_message(result, updates)
    lines = updates.map { |gem, from, to| "- #{gem}: #{from} -> #{to || "(removed)"}" }
    "#{title(result, updates)}\n\n#{lines.join("\n")}\n"
  end

  # Closes the open pull request of the fix with comment. If a person changed the branch, the
  # function keeps the branch. Returns the number of the closed pull request, or nil.
  def close_pull_request(comment, base:, app_slug:, run:)
    FixPullRequest.close(BRANCH, base: base, comment: comment, delete_branch: person_refusal(app_slug, run: run).nil?, run: run)
  end

  # The state clean: closes the open pull request of the fix. Returns the exit code of the script.
  def close_fix(base:, app_slug:, run:)
    number = close_pull_request("bundler-audit finds no advisory in #{base} now: this fix is not necessary.", base: base, app_slug: app_slug, run: run)
    BundlerAudit.say(number ? "no advisory: closed the pull request ##{number}" : "no advisory")
    0
  end

  # No update removes an advisory: closes the old pull request of the fix. Returns the exit code of
  # the script.
  def stop_unchanged(result, base:, app_slug:, run:)
    number = close_pull_request("No update removes the advisories of #{base} now: this fix is out of date.", base: base, app_slug: app_slug, run: run)
    BundlerAudit.say("closed the pull request ##{number}") if number
    Actions.write_summary(remaining_text(result))
    return Actions.error("No update of the gems removes an advisory. #{IGNORE_HELP}") unless result.fetch("remaining").empty?
    unless result.fetch("insecure_sources").empty?
      return Actions.error("#{LOCKFILE} has insecure sources: #{result.fetch("insecure_sources").join(", ")}. Use https in the Gemfile.")
    end

    Actions.error("#{BundlerAudit::RESULT_FILE} does not agree with #{LOCKFILE}: the state is #{result.fetch("state")}, but no version changed, or no advisory is fixed.")
  end

  # Pushes the branch and opens or updates the pull request. If the open pull request already has
  # the new Gemfile.lock, the function does not push. Returns the number and the head of the pull
  # request.
  def publish(result, updates, new_lockfile, base:, app_slug:, run:)
    pull_request_title = title(result, updates)
    pull_request_body = body(result, updates, base: base)
    number = Actions.open_pull_request_number(BRANCH, base: base, run: run)
    if !number.empty? && FixPullRequest.up_to_date?(BRANCH, { LOCKFILE => new_lockfile }, run: run)
      BundlerAudit.say("the pull request ##{number} is already the audited commit with this #{LOCKFILE}: no push")
      head = run.call([ "git", "rev-parse", "origin/#{BRANCH}" ])
    else
      File.write(LOCKFILE, new_lockfile)
      head = FixPullRequest.push(BRANCH, [ LOCKFILE ], commit_message(result, updates), app_slug: app_slug, run: run)
    end
    number = FixPullRequest.open_or_update(BRANCH, number, base: base, title: pull_request_title, body: pull_request_body, run: run)
    Actions.write_summary(pull_request_body)
    BundlerAudit.say("the pull request ##{number}: #{pull_request_title}")
    [ number, head ]
  end

  # The errors of a fix that waits for a person: advisories that stay, or a pull request that is
  # open for too long.
  def waiting_errors(result, number, now:, run:)
    errors = []
    errors << "Advisories or insecure sources stay after the update: read the pull request ##{number}." unless all_fixed?(result)
    errors << format(OPEN_HELP, number: number, days: MAX_OPEN_DAYS) if FixPullRequest.open_days(number, now: now, run: run) > MAX_OPEN_DAYS
    errors
  end

  # Closes, publishes or refuses the fix of result. old_lockfile is Gemfile.lock of the audited
  # commit, new_lockfile the Gemfile.lock of the job audit. Returns the exit code of the script.
  def process(result, old_lockfile:, new_lockfile:, base:, app_slug:, run:, now: Time.now)
    state = result.fetch("state")
    return Actions.error("#{BundlerAudit::RESULT_FILE} has an unknown state: #{state.inspect}.") unless STATES.include?(state)
    return close_fix(base: base, app_slug: app_slug, run: run) if state == "clean"

    updates = lockfile_updates(old_lockfile, new_lockfile)
    return stop_unchanged(result, base: base, app_slug: app_slug, run: run) if state == "unchanged" || updates.empty? || result.fetch("fixed").empty?

    refusal = lockfile_refusal(old_lockfile, new_lockfile) || person_refusal(app_slug, run: run)
    return Actions.error(refusal) if refusal

    number, head = publish(result, updates, new_lockfile, base: base, app_slug: app_slug, run: run)
    error = FixPullRequest.enable_auto_merge(number, head: head, base: base, run: run)
    return Actions.error(error) if error

    errors = waiting_errors(result, number, now: now, run: run)
    errors.each { |text| Actions.error(text) }
    errors.empty? ? 0 : 1
  end

  def main
    directory = Actions.read_environment("RESULT_DIRECTORY")
    process(
      JSON.parse(File.read(File.join(directory, BundlerAudit::RESULT_FILE))),
      old_lockfile: File.read(LOCKFILE),
      new_lockfile: File.read(File.join(directory, LOCKFILE)),
      base: Actions.read_environment("DEFAULT_BRANCH"),
      app_slug: Actions.read_environment("APP_SLUG"),
      run: Actions.runner
    )
  end
end

exit BundlerAuditPullRequest.main if $PROGRAM_NAME == __FILE__
