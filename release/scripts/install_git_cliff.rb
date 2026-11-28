# Install git-cliff, for the changelog and the notes of the releases.
#
# owpac/actions fixes the version of git-cliff here, not the mise.toml of the project that calls
# the workflow. The script downloads the archive of the GitHub release for the processor of the
# runner, and compares its SHA-512 with the value below. Then it extracts git-cliff in
# RUNNER_TEMP/git-cliff, and adds this folder to GITHUB_PATH: the next steps of the job find
# git-cliff.
#
# To change the version, change VERSION and the 2 values of ARCHIVES. The file .sha512 of each
# archive of the GitHub release gives its SHA-512.
require "digest"
require "fileutils"
require_relative "actions"

module InstallGitCliff
  VERSION = "2.14.2"
  # The target of the archive, and its SHA-512, for each processor (uname -m).
  ARCHIVES = {
    "x86_64" => [
      "x86_64-unknown-linux-gnu",
      "26d1f7c8ea2400f2ccb0b2e7f321635f600b583bf4cd1f7afaa5e8c24068ad1088a2504e0a4d9f4333d4bb20a80329327d9462634343ee3af91e1a7fbdc6f18a"
    ],
    "aarch64" => [
      "aarch64-unknown-linux-gnu",
      "fd27768ea76fea8c3ba3f3247fef2f6604988b629f15e48bf40be5eaa08b8fef2e4087cc9c8af16bc522bc19cc369611fa7692101b513f63469ad58522708600"
    ]
  }.freeze

  # The archive for a processor: its URL and its SHA-512.
  Archive = Data.define(:url, :sha512)

  module_function

  # The archive for the processor machine (uname -m). Raises KeyError for another processor.
  def archive(machine)
    target, sha512 = ARCHIVES.fetch(machine) { raise KeyError, "No archive of git-cliff for the processor #{machine.inspect}" }
    url = "https://github.com/orhun/git-cliff/releases/download/v#{VERSION}/git-cliff-#{VERSION}-#{target}.tar.gz"
    Archive.new(url: url, sha512: sha512)
  end

  # True if the file has the SHA-512.
  def correct_checksum?(path, sha512)
    Digest::SHA512.file(path).hexdigest == sha512
  end

  def main
    archive = archive(Actions.run([ "uname", "-m" ]))
    folder = File.join(Actions.read_environment("RUNNER_TEMP"), "git-cliff")
    archive_path = File.join(folder, "git-cliff.tar.gz")
    FileUtils.mkdir_p(folder)
    Actions.run([ "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", "--output", archive_path, archive.url ])
    return Actions.error("The SHA-512 of #{archive.url} is not the expected value.") unless correct_checksum?(archive_path, archive.sha512)

    # The archive has the folder git-cliff-<version>, with the binary git-cliff in it.
    Actions.run([ "tar", "--extract", "--gzip", "--file", archive_path, "--directory", folder, "--strip-components", "1" ])
    File.open(Actions.read_environment("GITHUB_PATH"), "a") { |file| file.puts(folder) }
    Actions.log(Actions.run([ File.join(folder, "git-cliff"), "--version" ]))
    0
  end
end

exit InstallGitCliff.main if $PROGRAM_NAME == __FILE__
