require "tmpdir"
require_relative "../../release/test/test_helper"
require_relative "../scripts/apt_install"

# A runner of commands with their output in the log: it keeps the calls and gives the prepared exit
# codes, in order. The last exit code stays. A command with no prepared exit code gives 0.
class FakeStatusRunner
  attr_reader :calls

  def initialize
    @statuses = {}
    @calls = []
  end

  # The exit codes of the commands that contain part, in order.
  def respond(part, statuses)
    @statuses[part] = statuses.dup
  end

  def calls_with(part)
    @calls.select { |command| command.include?(part) }
  end

  def call(command)
    @calls << command
    part = @statuses.keys.find { |key| command.include?(key) }
    return 0 if part.nil?

    statuses = @statuses.fetch(part)
    statuses.size > 1 ? statuses.shift : statuses.first
  end
end

class AptInstallTest < Minitest::Test
  include CaptureOutput

  SYSTEM_KEY = "ubuntu24.04-amd64".freeze
  PRINT_URIS = <<~TEXT.freeze
    'http://archive.ubuntu.com/ubuntu/pool/universe/s/sl/sl_5.02-1_amd64.deb' sl_5.02-1_amd64.deb 13406 SHA256:#{"a" * 64}
    'http://archive.ubuntu.com/ubuntu/pool/universe/c/cowsay/cowsay_3.03+dfsg2-8_all.deb' cowsay_3.03+dfsg2-8_all.deb 18572 MD5Sum:#{"b" * 32}
  TEXT

  def setup
    @run = FakeStatusRunner.new
    @capture = FakeRunner.new
    @pauses = []
    @pause = ->(seconds) { @pauses << seconds }
    @directory = Dir.mktmpdir("apt-install-test")
    @archives = File.join(@directory, "archives")
    Dir.mkdir(@archives)
    @required_path = File.join(@directory, "required.txt")
  end

  def teardown
    FileUtils.rm_rf(@directory)
  end

  # The command as root: with sudo, except when the tests run as root.
  def root(*command)
    AptInstall.as_root(command)
  end

  def inputs(packages: [ "sl", "cowsay" ], attempts: 3, attempt_timeout: 60)
    AptInstall::Inputs.new(packages: packages, attempts: attempts, attempt_timeout: attempt_timeout)
  end

  def required_file(name, content)
    AptInstall::RequiredFile.new(name: name, size: content.bytesize, checksum: "SHA256:#{Digest::SHA256.hexdigest(content)}")
  end

  def write_archive(name, content)
    File.write(File.join(@archives, name), content)
  end

  def prepare(**options)
    AptInstall.prepare(inputs(**options), run: @run, capture: @capture, pause: @pause, required_path: @required_path,
      system_key: SYSTEM_KEY, archives: @archives)
  end

  def install(**options)
    AptInstall.install(inputs(**options), run: @run, pause: @pause, required_path: @required_path, archives: @archives)
  end

  # Inputs

  def test_the_packages_are_separated_by_spaces_or_new_lines
    result = AptInstall.read_inputs("PACKAGES" => "libvips42 ffmpeg\n gifsicle\n", "ATTEMPTS" => "3", "ATTEMPT_TIMEOUT_SECONDS" => "60")

    assert_equal inputs(packages: [ "libvips42", "ffmpeg", "gifsicle" ]), result
  end

  def test_empty_packages_give_an_error
    error = assert_raises(AptInstall::Failure) { AptInstall.read_inputs("PACKAGES" => " \n ", "ATTEMPTS" => "3", "ATTEMPT_TIMEOUT_SECONDS" => "60") }

    assert_equal "The input packages is empty: give one or more apt packages.", error.message
  end

  def test_an_option_in_the_packages_gives_an_error
    error = assert_raises(AptInstall::Failure) { AptInstall.read_inputs("PACKAGES" => "sl -oFoo=1", "ATTEMPTS" => "3", "ATTEMPT_TIMEOUT_SECONDS" => "60") }

    assert_equal 'The input packages contains "-oFoo=1": give only names of packages, not options.', error.message
  end

  def test_the_numbers_must_be_more_than_0
    [ "0", "abc", "", "3s", "-1" ].each do |value|
      error = assert_raises(AptInstall::Failure) { AptInstall.read_inputs("PACKAGES" => "sl", "ATTEMPTS" => value, "ATTEMPT_TIMEOUT_SECONDS" => "60") }

      assert_equal "The input attempts must be a number more than 0, not #{value.inspect}.", error.message
    end
  end

  # Attempts

  def test_a_command_runs_as_root_under_timeout
    assert AptInstall.with_attempts([ "apt-get", "update" ], inputs, run: @run, pause: @pause)

    assert_equal [ root("timeout", "--kill-after=10", "60", "apt-get", "update") ], @run.calls
    assert_empty @pauses
  end

  def test_root_runs_the_command_with_no_sudo
    assert_equal [ "apt-get", "update" ], AptInstall.as_root([ "apt-get", "update" ], uid: 0)
    assert_equal [ "sudo", "apt-get", "update" ], AptInstall.as_root([ "apt-get", "update" ], uid: 1001)
  end

  def test_a_blocked_attempt_gets_a_new_attempt_after_a_pause
    @run.respond("update", [ 124, 0 ])

    output = standard_output { assert AptInstall.with_attempts([ "apt-get", "update" ], inputs, run: @run, pause: @pause) }

    assert_equal 2, @run.calls.size
    assert_equal [ 5 ], @pauses
    assert_equal "::warning::apt-get update did not complete in 60 s (attempt 1 of 3).\n", output
  end

  def test_all_the_attempts_fail
    @run.respond("update", [ 100, 137, 124 ])

    output = standard_output { refute AptInstall.with_attempts([ "apt-get", "update" ], inputs, run: @run, pause: @pause) }

    assert_equal 3, @run.calls.size
    assert_equal [ 5, 10 ], @pauses
    assert_equal [
      "::warning::apt-get update failed with the exit code 100 (attempt 1 of 3).",
      "::warning::apt-get update did not complete in 60 s, or another process stopped it (exit code 137) (attempt 2 of 3).",
      "::warning::apt-get update did not complete in 60 s (attempt 3 of 3)."
    ], output.lines(chomp: true)
  end

  # The files and the key

  def test_print_uris_gives_the_files_sorted_by_name
    files = AptInstall.parse_print_uris(PRINT_URIS)

    assert_equal [ "cowsay_3.03+dfsg2-8_all.deb", "sl_5.02-1_amd64.deb" ], files.map(&:name)
    assert_equal [ 18572, 13406 ], files.map(&:size)
    assert_equal "MD5Sum:#{"b" * 32}", files.first.checksum
  end

  def test_print_uris_ignores_the_other_lines
    output = "NOTE: This is only a simulation!\n#{PRINT_URIS}\n"

    assert_equal 2, AptInstall.parse_print_uris(output).size
  end

  def test_an_unexpected_line_of_print_uris_gives_an_error
    error = assert_raises(AptInstall::Failure) { AptInstall.parse_print_uris("'http://example.org/a.deb' a.deb 12\n") }

    assert_equal "apt-get install --print-uris gave a line that the action cannot read: 'http://example.org/a.deb' a.deb 12", error.message
  end

  def test_the_list_of_the_required_files_gives_the_same_files
    files = AptInstall.parse_print_uris(PRINT_URIS)

    assert_equal files, AptInstall.parse_required(AptInstall.required_text(files))
  end

  def test_the_key_changes_with_a_new_version_of_a_file
    files = AptInstall.parse_print_uris(PRINT_URIS)
    new_files = AptInstall.parse_print_uris(PRINT_URIS.gsub("sl_5.02-1", "sl_5.02-2"))

    assert_match(/\Aapt-install-ubuntu24\.04-amd64-[0-9a-f]{64}\z/, AptInstall.cache_key(SYSTEM_KEY, files))
    assert_equal AptInstall.cache_key(SYSTEM_KEY, files), AptInstall.cache_key(SYSTEM_KEY, files.reverse.sort_by(&:name))
    refute_equal AptInstall.cache_key(SYSTEM_KEY, files), AptInstall.cache_key(SYSTEM_KEY, new_files)
    assert_equal "apt-install-ubuntu24.04-amd64-", AptInstall.restore_key(SYSTEM_KEY)
  end

  def test_the_system_comes_from_os_release_and_the_architecture
    os_release = <<~TEXT
      PRETTY_NAME="Ubuntu 26.04 LTS"
      ID=ubuntu
      VERSION_ID="26.04"

    TEXT

    assert_equal "ubuntu26.04-arm64", AptInstall.system_name(os_release, "arm64")
  end

  def test_a_system_with_no_version_number_gives_its_code_name
    assert_equal "debianforky-amd64", AptInstall.system_name("ID=debian\nVERSION_CODENAME=forky\n", "amd64")
  end

  def test_a_file_matches_only_with_its_size_and_its_checksum
    write_archive("a.deb", "content")
    file = required_file("a.deb", "content")
    path = File.join(@archives, "a.deb")

    assert AptInstall.file_matches?(path, file)
    assert AptInstall.file_matches?(path, file.with(checksum: "MD5Sum:#{Digest::MD5.hexdigest("content")}"))
    refute AptInstall.file_matches?(path, file.with(checksum: "SHA256:#{Digest::SHA256.hexdigest("CONTENT")}"))
    refute AptInstall.file_matches?(path, file.with(size: 8))
    refute AptInstall.file_matches?(path, file.with(checksum: "SHA3:abc"))
    refute AptInstall.file_matches?(File.join(@archives, "b.deb"), file)
  end

  # prepare

  def test_prepare_writes_the_required_files_and_gives_the_key
    @capture.respond(root("apt-get", "install", "--print-uris"), PRINT_URIS)

    standard_output { @outputs = prepare }

    files = AptInstall.parse_print_uris(PRINT_URIS)
    assert_equal({ "cache-key" => AptInstall.cache_key(SYSTEM_KEY, files), "cache-restore-key" => "apt-install-ubuntu24.04-amd64-" }, @outputs)
    assert_equal files, AptInstall.parse_required(File.read(@required_path))
    assert_equal root("timeout", "--kill-after=10", "60", "apt-get", "update", "-o", "APT::Update::Error-Mode=any"), @run.calls_with("update").first
  end

  def test_prepare_reads_the_files_with_an_empty_folder_of_archives
    standard_output { prepare }

    command = @capture.calls.first
    archives_option = command.find { |part| part.start_with?("Dir::Cache::Archives=") }
    refute_includes archives_option, @archives
    assert_equal [ "sl", "cowsay" ], command.last(2)
    assert_equal 1, @run.calls_with("rm").size
  end

  def test_prepare_continues_after_the_attempts_of_update
    @run.respond("update", [ 124 ])
    @capture.respond(root("apt-get", "install", "--print-uris"), PRINT_URIS)

    output = standard_output { prepare }

    assert_equal 3, @run.calls_with("update").size
    assert_includes output, "::warning::apt-get update did not complete: the action continues with the lists that the runner has."
    assert_includes output, "The packages need 2 files."
  end

  def test_prepare_with_installed_packages_gives_no_key
    output = standard_output { @outputs = prepare }

    assert_equal({ "cache-key" => "" }, @outputs)
    assert_equal "", File.read(@required_path)
    assert_includes output, "The packages are already installed: no download and no cache."
  end

  def test_prepare_with_a_package_that_does_not_exist_fails
    @capture.fail(root("apt-get", "install", "--print-uris"), "E: Unable to locate package nopackage")

    error = assert_raises(Actions::CommandError) { standard_output { prepare(packages: [ "nopackage" ]) } }

    assert_includes error.message, "E: Unable to locate package nopackage"
    assert_equal 1, @run.calls_with("rm").size
  end

  # install

  def test_install_downloads_only_the_missing_files
    files = [ required_file("a.deb", "a"), required_file("b.deb", "b") ]
    File.write(@required_path, AptInstall.required_text(files))
    write_archive("a.deb", "a")

    output = standard_output { @outputs = install }

    assert_equal({ "downloaded-files" => 1 }, @outputs)
    assert_includes output, "2 files: 1 in the cache, 1 to download."
    check, download, installation = @run.calls
    assert_equal root("apt-get", "check", "--quiet", "--quiet", "-o", "DPkg::Lock::Timeout=60"), check
    assert_equal root("timeout", "--kill-after=10", "60", "apt-get", "install",
      "-o", "Dir::Cache::Archives=#{@archives}/", "--download-only", "--no-install-recommends", "--yes", "sl", "cowsay"), download
    assert_equal root("env", "DEBIAN_FRONTEND=noninteractive", "apt-get", "install", "-o", "DPkg::Lock::Timeout=60",
      "-o", "Dir::Cache::Archives=#{@archives}/", "--no-download", "--no-install-recommends", "--yes", "sl", "cowsay"), installation
  end

  def test_install_with_a_full_cache_downloads_nothing
    files = [ required_file("a.deb", "a") ]
    File.write(@required_path, AptInstall.required_text(files))
    write_archive("a.deb", "a")

    standard_output { @outputs = install }

    assert_equal({ "downloaded-files" => 0 }, @outputs)
    assert_empty @run.calls_with("--download-only")
    assert_empty @run.calls_with("check")
    assert_equal 1, @run.calls_with("--no-download").size
  end

  def test_install_deletes_a_file_of_the_cache_with_another_checksum
    File.write(@required_path, AptInstall.required_text([ required_file("a.deb", "new") ]))
    write_archive("a.deb", "old")

    standard_output { @outputs = install }

    assert_equal({ "downloaded-files" => 1 }, @outputs)
    refute File.exist?(File.join(@archives, "a.deb"))
  end

  def test_install_keeps_only_the_files_of_the_packages
    File.write(@required_path, AptInstall.required_text([ required_file("a.deb", "a") ]))
    write_archive("a.deb", "a")
    write_archive("old_1.0_all.deb", "old")

    standard_output { install }

    assert_equal [ "a.deb" ], Dir.children(@archives)
  end

  def test_install_starts_the_downloads_if_the_lock_of_dpkg_is_not_free
    File.write(@required_path, AptInstall.required_text([ required_file("a.deb", "a") ]))
    @run.respond("check", [ 100 ])

    output = standard_output { install }

    assert_includes output, "::warning::The lock of dpkg is not free after 60 s: the downloads start."
    assert_equal 1, @run.calls_with("--download-only").size
  end

  def test_install_fails_after_the_attempts_of_the_download
    File.write(@required_path, AptInstall.required_text([ required_file("a.deb", "a") ]))
    @run.respond("--download-only", [ 124 ])

    error = assert_raises(AptInstall::Failure) { standard_output { install(attempts: 2) } }

    assert_equal "apt-get install --download-only did not complete after 2 attempts.", error.message
    assert_equal [ 5 ], @pauses
    assert_empty @run.calls_with("--no-download")
  end

  def test_install_fails_if_the_installation_fails
    @run.respond("--no-download", [ 100 ])

    error = assert_raises(AptInstall::Failure) { standard_output { install } }

    assert_match(/apt-get install .* failed with the exit code 100\.\z/, error.message)
  end
end
