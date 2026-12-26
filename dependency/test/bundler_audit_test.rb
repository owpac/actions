require_relative "test_helper"
require_relative "../scripts/bundler_audit"

class BundlerAuditTest < Minitest::Test
  include AuditReports

  # A lockfile with a gem on 2 platforms, and the sections of a recent Bundler. The lines of
  # CHECKSUMS have 2 spaces: they are not specs.
  LOCKFILE = <<~LOCK
    GEM
      remote: https://rubygems.org/
      specs:
        nokogiri (1.19.7-aarch64-linux-gnu)
          racc (~> 1.4)
        nokogiri (1.19.7-x86_64-linux-gnu)
          racc (~> 1.4)
        puma (8.1.2)
          nio4r (~> 2.0)
        nio4r (2.7.5)
        racc (1.8.1)

    PLATFORMS
      aarch64-linux-gnu
      x86_64-linux-gnu

    DEPENDENCIES
      nokogiri
      puma

    CHECKSUMS
      nokogiri (1.19.7-aarch64-linux-gnu) sha256=8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e8f5e
      nokogiri (1.19.7-x86_64-linux-gnu) sha256=2586258625862586258625862586258625862586258625862586258625862586
      puma (8.1.2) sha256=0000000000000000000000000000000000000000000000000000000000000000
  LOCK

  def test_version_of_bundler_audit
    lockfile = "GEM\n  remote: https://rubygems.org/\n  specs:\n    bundler-audit (0.9.3)\n      thor (~> 1.0)\n"

    assert_equal "0.9.3", BundlerAudit.bundler_audit_version(lockfile)
  end

  def test_locked_specs_give_each_line_with_its_platform
    expected = [
      [ "nokogiri", "1.19.7", "aarch64-linux-gnu" ], [ "nokogiri", "1.19.7", "x86_64-linux-gnu" ],
      [ "puma", "8.1.2", "ruby" ], [ "nio4r", "2.7.5", "ruby" ], [ "racc", "1.8.1", "ruby" ]
    ]

    assert_equal expected, BundlerAudit.locked_specs(LOCKFILE)
  end

  def test_locked_versions_give_one_version_for_each_gem
    expected = { "nokogiri" => "1.19.7", "puma" => "8.1.2", "nio4r" => "2.7.5", "racc" => "1.8.1" }

    assert_equal expected, BundlerAudit.locked_versions(LOCKFILE)
  end

  # The order of the lines has no effect.
  def test_locked_version_of_a_gem_on_2_platforms_is_the_highest
    lockfile = LOCKFILE.sub("nokogiri (1.19.7-aarch64-linux-gnu)", "nokogiri (1.20.0-aarch64-linux-gnu)")

    assert_equal "1.20.0", BundlerAudit.locked_versions(lockfile).fetch("nokogiri")
  end

  def test_changed_versions_give_the_updated_new_and_removed_gems
    before = { "puma" => "8.1.2", "rack" => "3.0.0", "old" => "1.0" }
    after = { "puma" => "8.2.1", "rack" => "3.0.0", "new" => "2.0" }
    expected = [ [ "new", nil, "2.0" ], [ "old", "1.0", nil ], [ "puma", "8.1.2", "8.2.1" ] ]

    assert_equal expected, BundlerAudit.changed_versions(before, after)
  end

  def test_lockfile_with_no_bundler_audit
    assert_nil BundlerAudit.bundler_audit_version("GEM\n  specs:\n    rack (3.0.0)\n")
  end

  def test_advisory_id_is_the_ghsa_id_then_the_cve_id
    assert_equal "GHSA-65f5-mfpf-vfhj", BundlerAudit.advisory_id("id" => "CVE-2022-44570", "cve" => "2022-44570", "ghsa" => "65f5-mfpf-vfhj")
    assert_equal "CVE-2022-44570", BundlerAudit.advisory_id("id" => "OSVDB-1", "cve" => "2022-44570", "ghsa" => nil)
    assert_equal "OSVDB-1", BundlerAudit.advisory_id("id" => "OSVDB-1", "cve" => "", "ghsa" => nil)
  end

  def test_report_gives_the_advisories_and_the_insecure_sources
    json = report_json(
      advisory("rack", "3.0.0", id: "CVE-2022-44570", ghsa: "65f5-mfpf-vfhj", patched: [ ">= 3.0.4.1" ]),
      { "type" => "insecure_source", "source" => "http://gems.example.com/" }
    )
    report = BundlerAudit.parse(json)

    assert_equal [ "rack" ], report.vulnerable_gems
    finding = report.findings.first
    assert_equal [ "rack", "3.0.0", "GHSA-65f5-mfpf-vfhj" ], [ finding.gem, finding.version, finding.id ]
    assert_equal [ ">= 3.0.4.1" ], finding.patched_versions
    assert_equal [ "http://gems.example.com/" ], report.insecure_sources
    refute report.clean?
  end

  def test_empty_report_is_clean
    assert BundlerAudit.parse(report_json).clean?
  end

  def test_vulnerable_gems_are_unique_and_sorted
    report = BundlerAudit.parse(report_json(advisory("rack", "3.0.0", id: "A"), advisory("puma", "8.1.2", id: "B"), advisory("rack", "3.0.0", id: "C")))

    assert_equal [ "puma", "rack" ], report.vulnerable_gems
  end

  # bundler-audit stops with the exit code 1 when it finds an advisory: the report gives them.
  def test_audit_reads_the_report_after_the_exit_code_1
    run, calls = audit_runner([ report_json(advisory("rack", "3.0.0", id: "A")) ])
    report = BundlerAudit.audit(config: "config/bundler-audit.yml", update: true, run: run)

    assert_equal [ "rack" ], report.vulnerable_gems
    command = calls.first
    assert_equal [ "bundler-audit", "check", "--quiet", "--format", "json" ], command.first(5)
    assert_equal [ "--config", "config/bundler-audit.yml", "--update" ], command.last(3)
  end

  def test_audit_with_no_update
    run, calls = audit_runner([ report_json ])
    BundlerAudit.audit(config: "config/bundler-audit.yml", update: false, run: run)

    refute_includes calls.first, "--update"
  end

  # An error of bundler-audit (for example no download of the database) writes no report.
  def test_error_with_no_report_stops_the_audit
    run = ->(command, strip: true) { raise Actions::CommandError.new(command, "git clone failed") }
    error = assert_raises(Actions::CommandError) { BundlerAudit.audit(config: "c.yml", update: true, run: run) }

    assert_includes error.message, "git clone failed"
  end

  # bundler-audit stopped with the exit code 0, but wrote no report.
  def test_audit_with_no_report_stops
    run = ->(command, strip: true) { "" }

    assert_raises(ArgumentError) { BundlerAudit.audit(config: "c.yml", update: false, run: run) }
  end

  def test_install_gives_the_version
    runner = FakeRunner.new
    BundlerAudit.install("0.9.3", run: runner)

    assert_equal [ "gem", "install", "bundler-audit", "--version", "0.9.3", "--no-document" ], runner.calls.first
  end
end
