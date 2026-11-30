require "digest"
require "fileutils"
require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/check_files"

class CheckFilesTest < Minitest::Test
  def setup
    @folder = Dir.mktmpdir
    @parts = File.join(@folder, "parts")
    @candidate = File.join(@folder, "candidate")
  end

  def teardown
    FileUtils.remove_entry(@folder)
  end

  def write_part(build, files)
    files.each do |name, content|
      path = File.join(@parts, build, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
  end

  def join(names, checksums_file: "")
    CheckFiles.join(@parts, @candidate, names: names, checksums_file: checksums_file)
  end

  def test_join_copies_the_files_of_all_the_builds
    write_part("x64", "app-x64.bin" => "x64")
    write_part("arm64", "app-arm64.bin" => "arm64")

    assert_empty join([ "app-x64.bin", "app-arm64.bin" ])
    assert_equal "x64", File.read(File.join(@candidate, "files", "app-x64.bin"))
    assert_equal [ "app-x64.bin", "app-arm64.bin" ], CheckFiles.read_manifest(@candidate).map(&:name)
  end

  def test_join_writes_the_checksums_file
    write_part("x64", "app-x64.bin" => "x64")
    write_part("arm64", "app-arm64.bin" => "arm64")

    assert_empty join([ "app-x64.bin", "app-arm64.bin" ], checksums_file: "SHA256SUMS")

    expected = "#{Digest::SHA256.hexdigest("x64")}  app-x64.bin\n#{Digest::SHA256.hexdigest("arm64")}  app-arm64.bin\n"
    assert_equal expected, File.read(File.join(@candidate, "files", "SHA256SUMS"))
    assert_equal [ "app-x64.bin", "app-arm64.bin", "SHA256SUMS" ], CheckFiles.read_manifest(@candidate).map(&:name)
  end

  def test_join_refuses_a_missing_file
    write_part("x64", "app-x64.bin" => "x64")

    assert_equal [ "No build wrote app-arm64.bin." ], join([ "app-x64.bin", "app-arm64.bin" ])
    refute Dir.exist?(@candidate)
  end

  def test_join_refuses_a_file_that_is_not_in_the_input
    write_part("x64", "app-x64.bin" => "x64", "debug.log" => "log")

    assert_equal [ "The builds wrote files that are not in the input files: debug.log." ], join([ "app-x64.bin" ])
  end

  def test_join_refuses_a_file_of_2_builds
    write_part("x64", "app.bin" => "x64")
    write_part("arm64", "app.bin" => "arm64")

    assert_equal [ "More than one build wrote app.bin." ], join([ "app.bin" ])
  end

  def test_join_refuses_an_empty_file
    write_part("x64", "app.bin" => "")

    assert_equal [ "These files are empty: app.bin." ], join([ "app.bin" ])
  end

  def test_join_refuses_a_folder
    write_part("x64", "target/app.bin" => "x64")

    error = assert_raises(ArgumentError) { join([ "app.bin" ]) }
    assert_includes error.message, "the folder target"
  end

  def test_verify_passes_for_the_files_of_the_manifest
    write_part("x64", "app.bin" => "x64")
    join([ "app.bin" ])

    assert_empty CheckFiles.verify(@candidate)
  end

  def test_verify_refuses_a_changed_file
    write_part("x64", "app.bin" => "x64")
    join([ "app.bin" ])
    File.write(File.join(@candidate, "files", "app.bin"), "other")

    assert_equal [ "The SHA-256 of app.bin is not the SHA-256 of the manifest." ], CheckFiles.verify(@candidate)
  end

  def test_verify_refuses_a_missing_file_and_an_extra_file
    write_part("x64", "app.bin" => "x64")
    join([ "app.bin" ])
    FileUtils.mv(File.join(@candidate, "files", "app.bin"), File.join(@candidate, "files", "other.bin"))

    found_errors = CheckFiles.verify(@candidate)

    assert_includes found_errors, "The candidate has no file app.bin."
    assert_includes found_errors, "The candidate has files that are not in its manifest: other.bin."
  end

  def test_summary_gives_the_size_and_the_sha256_of_each_file
    write_part("x64", "app.bin" => "x64")
    join([ "app.bin" ])

    summary = CheckFiles.summary(@candidate, version: "2026.12.1", key: "abc", artifact: "release-files-2026.12.1-abc", upload: true)

    assert_includes summary, "The candidate `release-files-2026.12.1-abc` has these files."
    assert_includes summary, "| `app.bin` | 3 | `#{Digest::SHA256.hexdigest("x64")}` |"
  end

  def test_verify_refuses_a_line_of_the_manifest_that_is_not_correct
    FileUtils.mkdir_p(File.join(@candidate, "files"))
    File.write(File.join(@candidate, "manifest.sha256"), "abc app.bin\n")

    assert_equal [ 'The line "abc app.bin" of manifest.sha256 is not "<SHA-256>  <name>".' ], CheckFiles.verify(@candidate)
  end

  def test_verify_refuses_a_candidate_with_no_manifest
    FileUtils.mkdir_p(@candidate)

    assert_equal [ "The candidate has no manifest.sha256." ], CheckFiles.verify(@candidate)
  end

  def test_files_are_the_lines_of_the_input
    assert_equal [ "app.bin", "app.bin.sha256" ], CheckFiles.parse_files("app.bin\n\n  app.bin.sha256\n", checksums_file: "")
  end

  def test_files_refuse_an_empty_list
    assert_raises(ArgumentError) { CheckFiles.parse_files("\n", checksums_file: "") }
  end

  def test_files_refuse_a_folder
    error = assert_raises(ArgumentError) { CheckFiles.parse_files("build/app.bin", checksums_file: "") }

    assert_includes error.message, "no folder"
  end

  def test_files_refuse_a_name_2_times
    error = assert_raises(ArgumentError) { CheckFiles.parse_files("app.bin\napp.bin", checksums_file: "") }

    assert_includes error.message, "more than one time"
  end

  def test_checksums_file_must_not_be_in_the_files
    assert_raises(ArgumentError) { CheckFiles.parse_files("app.bin\nSHA256SUMS", checksums_file: "SHA256SUMS") }
  end

  def test_files_ignore_the_comments
    assert_equal [ "app.bin" ], CheckFiles.parse_files("# the firmware\napp.bin\n", checksums_file: "")
  end
end
