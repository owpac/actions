# Check the files of release-files.yml, in the job candidate and in the job release.
#
#   ruby check_files.rb join     the job candidate: join the files of the builds into the candidate
#   ruby check_files.rb verify   the job release: check the candidate before the release
#
# join reads PARTS: one folder for each build (the name of the build), with the files of the build. Each name of FILES must
# come from exactly one build. A file that is not in FILES, an empty file and a folder stop the
# script. The script copies the files into CANDIDATE/files. With CHECKSUMS_FILE, it also writes
# this file in CANDIDATE/files, with the SHA-256 of the other files (the format of sha256sum).
# Then it writes CANDIDATE/manifest.sha256 with the SHA-256 of all the files, and the summary of
# the job.
#
# verify reads CANDIDATE: the files of CANDIDATE/files must be the files of the manifest, with the
# same SHA-256.
require "digest"
require "fileutils"
require_relative "actions"

module CheckFiles
  MANIFEST = "manifest.sha256"
  FILES_FOLDER = "files"
  # A line of the manifest: the SHA-256, 2 spaces, then the name of the file.
  MANIFEST_LINE = /\A(\h{64})  (\S+)\z/

  # A file of the manifest: its name and its SHA-256.
  ManifestEntry = Data.define(:name, :sha256)

  module_function

  # The files of each build in parts: the path of each file, by name. Raises ArgumentError for a
  # folder in the files of a build.
  def part_files(parts)
    Dir.children(parts).sort.flat_map do |part|
      part_folder = File.join(parts, part)
      Dir.children(part_folder).sort.map do |name|
        path = File.join(part_folder, name)
        raise ArgumentError, "The build #{part} wrote the folder #{name}: write only files in output-directory." if File.directory?(path)

        [ name, path ]
      end
    end
  end

  # The errors of the files of the builds, for the names of the input files.
  def errors(files, names)
    paths_by_name = files.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    missing = names - paths_by_name.keys
    extra = paths_by_name.keys - names
    duplicates = paths_by_name.select { |_name, paths| paths.size > 1 }.keys
    empty = files.select { |_name, path| File.zero?(path) }.map(&:first)
    [
      ("No build wrote #{missing.join(", ")}." unless missing.empty?),
      ("The builds wrote files that are not in the input files: #{extra.join(", ")}." unless extra.empty?),
      ("More than one build wrote #{duplicates.join(", ")}." unless duplicates.empty?),
      ("These files are empty: #{empty.join(", ")}." unless empty.empty?)
    ].compact
  end

  # The lines of a file in the format of sha256sum, for the files of folder.
  def checksum_lines(folder, names)
    names.map { |name| "#{Digest::SHA256.file(File.join(folder, name)).hexdigest}  #{name}\n" }.join
  end

  # The entries of the manifest of candidate. Raises ArgumentError if the candidate has no manifest,
  # or for a line that is not "<SHA-256>  <name>".
  def read_manifest(candidate)
    path = File.join(candidate, MANIFEST)
    raise ArgumentError, "The candidate has no #{MANIFEST}." unless File.file?(path)

    File.read(path).each_line(chomp: true).reject(&:empty?).map do |line|
      match = MANIFEST_LINE.match(line)
      raise ArgumentError, "The line #{line.inspect} of #{MANIFEST} is not \"<SHA-256>  <name>\"." if match.nil?

      ManifestEntry.new(name: match[2], sha256: match[1])
    end
  end

  # The Markdown summary of the candidate.
  def summary(candidate, version:, key:, artifact:, upload:)
    rows = read_manifest(candidate).map do |entry|
      size = File.size(File.join(candidate, FILES_FOLDER, entry.name))
      "| `#{entry.name}` | #{size} | `#{entry.sha256}` |"
    end
    use = upload ? "The candidate `#{artifact}` has these files." : "A check of the build: no upload."
    <<~MARKDOWN
      ### Release files #{version}

      #{use} The key of the files of the build is `#{key}`.

      | File | Bytes | SHA-256 |
      |------|------:|---------|
      #{rows.join("\n")}
    MARKDOWN
  end

  # Joins the files of the builds in parts into candidate. Returns the errors (empty if the join
  # passed).
  def join(parts, candidate, names:, checksums_file:)
    files = part_files(parts)
    found_errors = errors(files, names)
    return found_errors unless found_errors.empty?

    folder = File.join(candidate, FILES_FOLDER)
    FileUtils.mkdir_p(folder)
    files.each { |name, path| FileUtils.cp(path, File.join(folder, name)) }
    all_names = names.dup
    unless checksums_file.empty?
      File.write(File.join(folder, checksums_file), checksum_lines(folder, names))
      all_names << checksums_file
    end
    File.write(File.join(candidate, MANIFEST), checksum_lines(folder, all_names))
    []
  end

  # The errors of the files of candidate, compared with its manifest.
  def verify(candidate)
    begin
      entries = read_manifest(candidate)
    rescue ArgumentError => error
      return [ error.message ]
    end
    folder = File.join(candidate, FILES_FOLDER)
    present = Dir.exist?(folder) ? Dir.children(folder).sort : []
    expected = entries.map(&:name)
    found_errors = []
    found_errors << "The candidate has no file #{(expected - present).join(", ")}." unless (expected - present).empty?
    found_errors << "The candidate has files that are not in its manifest: #{(present - expected).join(", ")}." unless (present - expected).empty?
    entries.each do |entry|
      path = File.join(folder, entry.name)
      next unless File.file?(path)

      found_errors << "The SHA-256 of #{entry.name} is not the SHA-256 of the manifest." unless Digest::SHA256.file(path).hexdigest == entry.sha256
    end
    found_errors
  end

  # Writes each error, and returns the exit code of the script.
  def report(found_errors)
    found_errors.each { |message| Actions.error(message) }
    found_errors.empty? ? 0 : 1
  end

  def main(command)
    case command
    when "join"
      candidate = Actions.read_environment("CANDIDATE")
      names = Actions.read_environment("FILES").each_line(chomp: true).map(&:strip).reject(&:empty?)
      exit_code = report(join(Actions.read_environment("PARTS"), candidate, names: names, checksums_file: ENV.fetch("CHECKSUMS_FILE", "").strip))
      return exit_code unless exit_code.zero?

      Actions.write_summary(summary(
        candidate,
        version: Actions.read_environment("VERSION"), key: Actions.read_environment("KEY"),
        artifact: Actions.read_environment("ARTIFACT"), upload: ENV["UPLOAD"] == "true"
      ))
      Actions.log("The files of the builds are correct: #{names.join(", ")}.")
      0
    when "verify"
      exit_code = report(verify(Actions.read_environment("CANDIDATE")))
      Actions.log("The files of the candidate have the SHA-256 of its manifest.") if exit_code.zero?
      exit_code
    else
      Actions.error("Give the command join or verify, not #{command.inspect}.")
    end
  end
end

exit CheckFiles.main(ARGV.first) if $PROGRAM_NAME == __FILE__
