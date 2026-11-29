# Write the version of the release in other files than VERSION, for example Cargo.toml.
#
# The input version-files of release-pr.yml gives one file on each line: the path, a space, then a
# Ruby regular expression with one group. The group is the version in the file: the script replaces
# the text of the group with the new version. The empty lines and the lines that start with # have
# no effect. In the expression, ^ and $ match at the start and at the end of each line, and \n
# matches a new line. Example:
#
#   app/Cargo.lock ^name = "app"\nversion = "(.+)"$
#
# Each file must have exactly one match. If one file has 0 matches or more than one, the script
# raises an error before release_pr.rb writes a file: the branch release does not change. VERSION and
# CHANGELOG.md cannot be in the input: release_pr.rb writes them.
require_relative "actions"

module VersionFiles
  # A file of the input version-files, and the expression of its version.
  Entry = Data.define(:path, :pattern)
  # The files that release_pr.rb writes itself.
  RELEASE_FILES = [ "VERSION", "CHANGELOG.md" ].freeze

  module_function

  # The entries of the input version-files. Raises ArgumentError for a line with no expression,
  # an expression that Ruby refuses, or the path VERSION or CHANGELOG.md.
  def parse(text)
    lines = text.each_line(chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
    lines.map do |line|
      path, source = line.split(/\s+/, 2)
      raise ArgumentError, "The line #{line.inspect} of the input version-files has no expression." if source.nil?
      if RELEASE_FILES.include?(path.delete_prefix("./"))
        raise ArgumentError, "The input version-files cannot give #{path}: the workflow release-pr writes this file."
      end

      pattern = begin
        Regexp.new(source)
      rescue RegexpError => error
        raise ArgumentError, "The expression of #{path} in the input version-files is not correct: #{error.message}"
      end
      Entry.new(path: path, pattern: pattern)
    end
  end

  # The content with the version in place of the group of pattern. Raises ArgumentError if the
  # content does not have exactly one match, or if the match has no group.
  def replace(content, version, entry)
    matches = []
    content.scan(entry.pattern) { matches << Regexp.last_match }
    unless matches.size == 1
      raise ArgumentError, "#{entry.path} has #{matches.size} matches of #{entry.pattern.source.inspect}, not 1."
    end

    match = matches.first
    if match.size < 2 || match.begin(1).nil?
      raise ArgumentError, "The expression of #{entry.path} has no group: give the version in parentheses."
    end

    "#{content[0...match.begin(1)]}#{version}#{content[match.end(1)..]}"
  end

  # The new content of each file of entries, by path. The function reads all the files, and writes
  # nothing. A file can have more than one line in the input: each line changes the content of the
  # previous line.
  def contents(version, entries)
    entries.each_with_object({}) do |entry, new_contents|
      unless new_contents.key?(entry.path) || File.file?(entry.path)
        raise ArgumentError, "The file #{entry.path} of the input version-files does not exist."
      end

      content = new_contents.fetch(entry.path) { File.read(entry.path) }
      new_contents[entry.path] = replace(content, version, entry)
    end
  end
end
