require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/install_git_cliff"

class InstallGitCliffTest < Minitest::Test
  def test_archive_of_each_processor_of_the_runners
    assert_equal "https://github.com/orhun/git-cliff/releases/download/v2.14.2/git-cliff-2.14.2-x86_64-unknown-linux-gnu.tar.gz",
      InstallGitCliff.archive("x86_64").url
    assert_equal "https://github.com/orhun/git-cliff/releases/download/v2.14.2/git-cliff-2.14.2-aarch64-unknown-linux-gnu.tar.gz",
      InstallGitCliff.archive("aarch64").url
  end

  def test_each_archive_has_a_sha512
    InstallGitCliff::ARCHIVES.each_value do |_target, sha512|
      assert_match(/\A\h{128}\z/, sha512)
    end
  end

  def test_other_processor_is_an_error
    error = assert_raises(KeyError) { InstallGitCliff.archive("riscv64") }
    assert_includes error.message, "riscv64"
  end

  def test_checksum_compares_the_sha512_of_the_file
    Dir.mktmpdir do |folder|
      path = File.join(folder, "archive")
      File.write(path, "git-cliff")

      assert InstallGitCliff.correct_checksum?(path, Digest::SHA512.hexdigest("git-cliff"))
      refute InstallGitCliff.correct_checksum?(path, Digest::SHA512.hexdigest("other"))
    end
  end
end
