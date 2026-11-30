# Read a list of patterns with the syntax of .dockerignore, and tell which files it excludes.
#
# The rules are the rules of BuildKit, the builder of Docker (moby/patternmatcher, and the walker of
# tonistiigi/fsutil):
#   - A line that starts with # is a comment. Empty lines have no effect.
#   - Each pattern gets the cleaning of filepath.Clean of Go, then loses its / at the start: a
#     pattern is relative to the root of the list (the context of Docker).
#   - A pattern with ! at the start is an exception: it includes the files again.
#   - * gives each character except /, ? gives one character except /, and ** gives each number of
#     folders.
#   - A pattern that matches a folder also matches each file in this folder.
#   - The patterns apply in their order: the last pattern that matches a file decides.
#
# The module does not read [, ], \ and ^ (character classes and escapes): a list with one of these
# characters, with a line "!" only, or with bytes that are not UTF-8, gives a warning and excludes
# nothing. Thus an error of the module puts more files in a key, never fewer: a build too many,
# never an old file in a release.
require_relative "actions"

module IgnoreRules
  # The characters that the module does not read.
  UNSUPPORTED = /[\[\]\\^]/

  # A pattern of the list. kind is :exact, :prefix, :suffix or :regexp, as in moby/patternmatcher.
  Pattern = Data.define(:text, :exclusion, :kind, :regexp) do
    def match?(path)
      case kind
      when :exact then path == text
      when :prefix then path.start_with?(text.delete_suffix("**"))
      when :suffix
        suffix = text.delete_prefix("**")
        path.end_with?(suffix) || (suffix.start_with?("/") && path == suffix.delete_prefix("/"))
      else regexp.match?(path)
      end
    end
  end

  # The files that a list of patterns excludes. A matcher keeps the result of each folder: the
  # result of a file depends on the results of its folders, as in the walker of BuildKit.
  class Matcher
    def initialize(patterns)
      @patterns = patterns
      @results = {}
    end

    # True if the list excludes the file at path, relative to the root of the list.
    def excluded?(path)
      return false if @patterns.empty?

      result(path).first
    end

    private

    # [excluded, the patterns that match the path] (MatchesUsingParentResults of
    # moby/patternmatcher). A pattern that matches a folder also matches each path in this folder.
    def result(path)
      @results[path] ||= begin
        parent = File.dirname(path)
        parent_matches = parent == "." ? nil : result(parent).last
        evaluate(path, parent_matches)
      end
    end

    def evaluate(path, parent_matches)
      excluded = false
      matches = @patterns.each_with_index.map do |pattern, index|
        match = parent_matches ? parent_matches[index] : false
        unless match
          # An exclusion that does not apply yet, or an exception for a file that is not excluded,
          # has no effect.
          next false if pattern.exclusion != excluded

          match = pattern.match?(path)
        end
        excluded = !pattern.exclusion if match
        match
      end
      [ excluded, matches ]
    end
  end

  # The matcher of an empty list: it excludes nothing, and keeps no result.
  EXCLUDES_NOTHING = Matcher.new([]).freeze

  module_function

  # The matcher of the list text. source names the list in the warnings, for example
  # ".dockerignore". A list that the module cannot read gives a warning and excludes nothing.
  def parse(text, source:)
    Matcher.new(patterns(text))
  rescue ArgumentError => error
    Actions.warning("#{source}: #{error.message} This list excludes no file from the key: more commits give a new build.")
    EXCLUDES_NOTHING
  end

  # The patterns of the list (ReadAll of moby/patternmatcher/ignorefile). Raises ArgumentError for
  # a pattern that the module cannot read.
  def patterns(text)
    lines = text.dup.force_encoding(Encoding::UTF_8).delete_prefix("﻿").each_line(chomp: true)
    lines.filter_map do |line|
      # A comment starts at the first character: " # a" is a pattern.
      next if line.start_with?("#")
      raise ArgumentError, "The list has bytes that are not UTF-8." unless line.valid_encoding?

      line = line.strip
      next if line.empty?

      exclusion = line.start_with?("!")
      line = line.delete_prefix("!").strip if exclusion
      raise ArgumentError, "The line \"!\" has no pattern." if line.empty?
      raise ArgumentError, "The pattern #{line.inspect} has [, ], \\ or ^: the release workflows cannot read it." if line.match?(UNSUPPORTED)

      line = clean_path(line)
      line = line.delete_prefix("/") if line.length > 1
      compile(line, exclusion: exclusion)
    end
  end

  # The path, with the rules of filepath.Clean of Go: no empty part, no ".", each ".." removes the
  # part before it, no / at the end. An empty result is ".".
  def clean_path(path)
    rooted = path.start_with?("/")
    parts = []
    path.split("/").each do |part|
      next if part.empty? || part == "."

      if part != ".."
        parts << part
      elsif !parts.empty? && parts.last != ".."
        parts.pop
      elsif !rooted
        parts << ".."
      end
    end
    cleaned = (rooted ? "/" : "") + parts.join("/")
    cleaned.empty? ? "." : cleaned
  end

  # The pattern of text (compile of moby/patternmatcher).
  def compile(text, exclusion:)
    source = +"\\A"
    kind = :exact
    characters = text.chars
    index = 0
    position = 0
    while position < characters.size
      character = characters[position]
      position += 1
      if character == "*" && characters[position] == "*"
        position += 1
        # "**/" is "**".
        position += 1 if characters[position] == "/"
        if position >= characters.size
          if kind == :exact
            kind = :prefix
          else
            source << ".*"
            kind = :regexp
          end
        else
          source << "(?:.*/)?"
          kind = :regexp
        end
        kind = :suffix if index.zero?
      elsif character == "*"
        source << "[^/]*"
        kind = :regexp
      elsif character == "?"
        source << "[^/]"
        kind = :regexp
      else
        source << Regexp.escape(character)
      end
      index += 1
    end
    regexp = kind == :regexp ? Regexp.new("#{source}\\z") : nil
    Pattern.new(text: text, exclusion: exclusion, kind: kind, regexp: regexp)
  end
end
