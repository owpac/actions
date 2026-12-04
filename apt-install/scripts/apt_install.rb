# Install the apt packages of the action apt-install: a cache, a time limit and new attempts for each
# download. action.yml gives the method.
#
#   apt_install.rb prepare: updates the lists of apt, then gives the key of the cache.
#   apt_install.rb install: downloads the files that are not in the cache, then installs the packages.
#
# The steps give the inputs in PACKAGES, ATTEMPTS and ATTEMPT_TIMEOUT_SECONDS, and read the results
# in GITHUB_OUTPUT. The script runs with the Ruby of the image of the runner, before setup-ruby: it
# uses only the standard library of Ruby 3.2.
require "digest"
require "fileutils"
require "tmpdir"
require_relative "../../release/scripts/actions"

module AptInstall
  # The folder of the downloaded files, and of the cache. apt keeps its partial downloads in
  # partial/, and actions/cache keeps only the *.deb files.
  ARCHIVES = "/var/cache/apt-install".freeze
  # Another apt process can hold the lock of dpkg, for example at the start of a runner. apt-get
  # check waits for it, 60 s at most, before the downloads: the wait is not in the time limit of an
  # attempt. The installation waits for it too. apt-get update does not wait for the lock of the
  # lists: a new attempt starts after a pause.
  LOCK_OPTION = [ "-o", "DPkg::Lock::Timeout=60" ].freeze
  # timeout gives 124 when the time limit stops the command. It gives 137 when it must also send
  # KILL, 10 s later, or when another process stops the command.
  TIMEOUT_STATUS = 124
  KILL_STATUS = 137
  DIGESTS = { "SHA512" => Digest::SHA512, "SHA256" => Digest::SHA256, "SHA1" => Digest::SHA1, "MD5Sum" => Digest::MD5 }.freeze

  # An input that is not correct, or a step that failed: the message of the error.
  class Failure < StandardError; end

  Inputs = Data.define(:packages, :attempts, :attempt_timeout)

  # A file that the packages need: its name, its size and its checksum (for example SHA256:<hex>).
  RequiredFile = Data.define(:name, :size, :checksum) do
    def line = "#{name} #{size} #{checksum}"
  end

  module_function

  # The inputs of the action. The packages are separated by spaces or new lines.
  def read_inputs(environment)
    packages = environment.fetch("PACKAGES", "").split
    raise Failure, "The input packages is empty: give one or more apt packages." if packages.empty?

    option = packages.find { |package| package.start_with?("-") }
    raise Failure, "The input packages contains #{option.inspect}: give only names of packages, not options." if option

    Inputs.new(
      packages: packages,
      attempts: positive_number(environment.fetch("ATTEMPTS", ""), "attempts"),
      attempt_timeout: positive_number(environment.fetch("ATTEMPT_TIMEOUT_SECONDS", ""), "attempt-timeout-seconds")
    )
  end

  def positive_number(value, input)
    raise Failure, "The input #{input} must be a number more than 0, not #{value.inspect}." unless value.match?(/\A[1-9][0-9]*\z/)

    Integer(value, 10)
  end

  # apt needs root. A job in a container can run as root, with no sudo.
  def as_root(command, uid: Process.uid)
    uid.zero? ? command : [ "sudo", *command ]
  end

  def failure_reason(status, timeout)
    case status
    when TIMEOUT_STATUS then "did not complete in #{timeout} s"
    when KILL_STATUS then "did not complete in #{timeout} s, or another process stopped it (exit code #{KILL_STATUS})"
    else "failed with the exit code #{status}"
    end
  end

  # Runs an apt command as root under timeout, with new attempts and a pause of 5 s, then 10 s,
  # between them. Returns true if one attempt completes. run.call gives the exit code.
  def with_attempts(command, inputs, run:, pause:)
    inputs.attempts.times do |index|
      attempt = index + 1
      status = run.call(as_root([ "timeout", "--kill-after=10", inputs.attempt_timeout.to_s, *command ]))
      return true if status.zero?

      Actions.warning("#{command.first(2).join(" ")} #{failure_reason(status, inputs.attempt_timeout)} (attempt #{attempt} of #{inputs.attempts}).")
      pause.call(attempt * 5) if attempt < inputs.attempts
    end
    false
  end

  # The files of the output of apt-get install --print-uris, sorted by name. Each line of a file
  # starts with the quoted URI: 'URI' name size checksum. apt can also give other lines, for example
  # a note about a virtual package.
  def parse_print_uris(output)
    output.lines.select { |line| line.start_with?("'") }.map do |line|
      _uri, name, size, checksum = fields = line.split
      unless fields.size == 4 && size.match?(/\A[0-9]+\z/) && checksum.include?(":")
        raise Failure, "apt-get install --print-uris gave a line that the action cannot read: #{line.strip}"
      end

      RequiredFile.new(name: name, size: Integer(size, 10), checksum: checksum)
    end.sort_by(&:name)
  end

  # The files of the list that prepare writes: one line for each file, name size checksum.
  def parse_required(text)
    text.lines.map(&:split).reject(&:empty?).map do |name, size, checksum|
      RequiredFile.new(name: name, size: Integer(size, 10), checksum: checksum)
    end
  end

  def required_text(files)
    files.map { |file| "#{file.line}\n" }.join
  end

  # The system of the key: Ubuntu 24.04 on x64 gives ubuntu24.04-amd64. A system with no version
  # number, for example Debian testing, gives its code name.
  def system_name(os_release, architecture)
    fields = os_release.lines.filter_map { |line| line.strip.split("=", 2) if line.include?("=") }.to_h
    version = fields["VERSION_ID"] || fields["VERSION_CODENAME"] || "unknown"
    "#{fields.fetch("ID", "linux").delete('"')}#{version.delete('"')}-#{architecture}"
  end

  # The key changes when a file changes, for example after a new version of a package.
  def cache_key(system_key, files)
    "apt-install-#{system_key}-#{Digest::SHA256.hexdigest(required_text(files))}"
  end

  # The prefix of the keys of the same system: the cache of an older key gives a part of the files.
  def restore_key(system_key)
    "apt-install-#{system_key}-"
  end

  # True if the file at path has the size and the checksum of the list.
  def file_matches?(path, file)
    algorithm, hex = file.checksum.split(":", 2)
    digest = DIGESTS[algorithm]
    !digest.nil? && File.file?(path) && File.size(path) == file.size && digest.file(path).hexdigest == hex
  end

  # The files of the list that the folder does not have, or has with another size or checksum.
  def missing_files(files, archives)
    files.reject { |file| file_matches?(File.join(archives, file.name), file) }
  end

  # The .deb files of the folder that are not in the list.
  def extra_files(files, archives)
    names = files.map(&:name)
    Dir.glob(File.join(archives, "*.deb")).sort.reject { |path| names.include?(File.basename(path)) }
  end

  # Updates the lists, writes the list of the required files, and gives the key of the cache.
  def prepare(inputs, run:, capture:, pause:, required_path:, system_key:, archives: ARCHIVES)
    # actions/cache runs as the user of the runner: this user must be able to write the folder.
    run_or_fail(as_root([ "mkdir", "-p", archives ]), run: run)
    run_or_fail(as_root([ "chown", "#{Process.uid}:#{Process.gid}", archives ]), run: run)

    # With Error-Mode=any, a list that does not download gives an error, and a new attempt starts.
    # After the last attempt, the action continues with the lists of the image or of the last
    # update, like apt with no option: the source with the error can be a source that the packages
    # do not need.
    unless with_attempts([ "apt-get", "update", "-o", "APT::Update::Error-Mode=any" ], inputs, run: run, pause: pause)
      Actions.warning("apt-get update did not complete: the action continues with the lists that the runner has.")
    end

    files = read_required_files(inputs, capture: capture, run: run)
    File.write(required_path, required_text(files))
    if files.empty?
      Actions.log("The packages are already installed: no download and no cache.")
      return { "cache-key" => "" }
    end

    Actions.log("The packages need #{files.size} files.")
    { "cache-key" => cache_key(system_key, files), "cache-restore-key" => restore_key(system_key) }
  end

  # --print-uris gives the files that the packages need, except the files that are already in the
  # folder of the archives: an empty folder gives all the files. A package that does not exist
  # gives an error here, with no new attempt.
  def read_required_files(inputs, capture:, run:)
    empty_archives = Dir.mktmpdir("apt-install")
    output = capture.call(as_root([
      "apt-get", "install", "--print-uris", "--quiet", "--quiet", "--no-install-recommends", "--yes",
      "-o", "Dir::Cache::Archives=#{empty_archives}/", *inputs.packages
    ]))
    parse_print_uris(output)
  ensure
    # apt can write files of root in the folder.
    run.call(as_root([ "rm", "-rf", empty_archives ])) if empty_archives
  end

  # Downloads the files that are not in the folder, installs the packages, then keeps only their
  # files in the folder. Gives the number of downloaded files.
  def install(inputs, run:, pause:, required_path:, archives: ARCHIVES)
    files = File.exist?(required_path) ? parse_required(File.read(required_path)) : []
    # A file of the cache with another size or another checksum is deleted: apt downloads it again.
    missing = missing_files(files, archives)
    missing.each { |file| FileUtils.rm_f(File.join(archives, file.name)) }
    Actions.log("#{files.size} files: #{files.size - missing.size} in the cache, #{missing.size} to download.") unless files.empty?

    archives_option = [ "-o", "Dir::Cache::Archives=#{archives}/" ]
    if missing.any?
      # The download needs the lock of dpkg. If the lock is not free after the wait, an attempt fails
      # at once, and a new attempt starts after a pause.
      unless run.call(as_root([ "apt-get", "check", "--quiet", "--quiet", *LOCK_OPTION ])).zero?
        Actions.warning("The lock of dpkg is not free after 60 s: the downloads start.")
      end
      download = [ "apt-get", "install", *archives_option, "--download-only", "--no-install-recommends", "--yes", *inputs.packages ]
      raise Failure, "apt-get install --download-only did not complete after #{inputs.attempts} attempts." unless with_attempts(download, inputs, run: run, pause: pause)
    end
    # --no-download: apt installs only the files of the folder. It does not download a missing file
    # with no time limit.
    run_or_fail(as_root([
      "env", "DEBIAN_FRONTEND=noninteractive", "apt-get", "install", *LOCK_OPTION, *archives_option,
      "--no-download", "--no-install-recommends", "--yes", *inputs.packages
    ]), run: run)

    # The cache keeps only the files of these packages.
    extra_files(files, archives).each { |path| FileUtils.rm_f(path) }
    { "downloaded-files" => missing.size }
  end

  def run_or_fail(command, run:)
    status = run.call(command)
    raise Failure, "#{command.join(" ")} failed with the exit code #{status}." unless status.zero?
  end

  # Runs a command, with its output in the log of the step, and gives its exit code.
  def run_command(command)
    system(*command)
    status = Process.last_status
    status.exitstatus || 128 + status.termsig.to_i
  end

  def main(mode)
    inputs = read_inputs(ENV)
    required_path = File.join(ENV.fetch("RUNNER_TEMP", Dir.tmpdir), "apt-install-required-files.txt")
    outputs =
      case mode
      when "prepare"
        system_key = system_name(File.read("/etc/os-release"), Actions.run([ "dpkg", "--print-architecture" ]))
        prepare(inputs, run: method(:run_command), capture: Actions.runner, pause: method(:sleep), required_path: required_path, system_key: system_key)
      when "install"
        install(inputs, run: method(:run_command), pause: method(:sleep), required_path: required_path)
      else
        raise Failure, "Give the mode prepare or install, not #{mode.inspect}."
      end
    Actions.write_outputs(outputs)
    0
  rescue Failure, Actions::CommandError => error
    Actions.error(error.message)
  end
end

exit AptInstall.main(ARGV.first) if $PROGRAM_NAME == __FILE__
