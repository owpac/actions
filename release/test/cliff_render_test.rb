require "open3"
require "tmpdir"
require_relative "test_helper"
require_relative "../scripts/cliff"

# A test of the template release/cliff.toml with the real git-cliff, on a temporary git repository.
# The job minitest of test.yml installs git-cliff. Without git-cliff, the test is skipped, except in
# GitHub Actions.
class CliffRenderTest < Minitest::Test
  # git reads no global configuration: no signature of the commits, no hook.
  GIT_ENVIRONMENT = { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1" }.freeze

  def setup
    _output, status = Open3.capture2e("git", "cliff", "--version")
    return if status.success?
    raise "git-cliff is not installed: the job must install it" if ENV["GITHUB_ACTIONS"] == "true"

    skip "git-cliff is not installed"
  rescue Errno::ENOENT
    skip "git is not installed"
  end

  # Runs a command in the repository, and returns its standard output.
  def run_in(repository, *command)
    output, error_output, status = Open3.capture3(GIT_ENVIRONMENT, *command, chdir: repository)
    raise "#{command.join(" ")} failed: #{error_output}" unless status.success?

    output
  end

  # Adds a commit with message to the repository.
  def commit(repository, message)
    File.write(File.join(repository, "file.txt"), "#{message}\n", mode: "a")
    run_in(repository, "git", "add", "file.txt")
    run_in(repository, "git", "commit", "--quiet", "--message", message)
  end

  # A repository with 3 commits and the tag 2026.11.1, then 2 commits and the tag 2026.11.2. Gives
  # the folder and the SHA of the 2nd commit.
  def with_repository
    Dir.mktmpdir do |repository|
      run_in(repository, "git", "init", "--quiet", "--initial-branch", "main")
      run_in(repository, "git", "config", "user.name", "Test")
      run_in(repository, "git", "config", "user.email", "test@example.com")
      commit(repository, "chore: start the project")
      commit(repository, "feat: add the menu")
      after_sha = run_in(repository, "git", "rev-parse", "HEAD").strip
      commit(repository, "fix: correct the list (#3)")
      run_in(repository, "git", "tag", "2026.11.1")
      commit(repository, "feat: add the page")
      commit(repository, "chore: release 2026.11.2")
      run_in(repository, "git", "tag", "2026.11.2")
      yield repository, after_sha
    end
  end

  def changelog(repository, after_sha: "", range: [])
    config = Cliff.write_config(repository, name: "Example", repository: "owpac/example", first_release_after_sha: after_sha)
    run_in(repository, "git", "cliff", "--config", config, *range, "--strip", "all")
  end

  # The section of version in text, up to the next section.
  def section(text, version)
    text[/^## \[v#{Regexp.escape(version)}\].*?(?=^## |\z)/m]
  end

  def test_first_release_lists_all_its_commits
    with_repository do |repository, _after_sha|
      text = changelog(repository)

      # The title has "v" and the version, with no date.
      assert_match %r{^## \[v2026\.11\.1\]\(https://github\.com/owpac/example/releases/tag/2026\.11\.1\)$}, text
      assert_includes text, "### Features\n\n- add the menu\n"
      assert_includes text, "### Bug fixes\n\n- correct the list ([#3](https://github.com/owpac/example/pull/3))\n"
      assert_includes text, "### Other\n\n- start the project\n"
      refute_includes text, "The git history"
    end
  end

  def test_first_release_after_a_sha_lists_only_the_commits_after_it
    with_repository do |repository, after_sha|
      first_release = section(changelog(repository, after_sha: after_sha, range: [ "#{after_sha}..HEAD" ]), "2026.11.1")

      assert_includes first_release, "The git history of `main` up to the commit " \
                                     "[`#{after_sha[0, 7]}`](https://github.com/owpac/example/commit/#{after_sha}) gives the older changes.\n"
      assert_includes first_release, "- correct the list"
      refute_includes first_release, "- add the menu"
      refute_includes first_release, "- start the project"
    end
  end

  def test_next_release_has_no_line_for_the_git_history
    with_repository do |repository, after_sha|
      second_release = section(changelog(repository, after_sha: after_sha, range: [ "#{after_sha}..HEAD" ]), "2026.11.2")

      assert_includes second_release, "### Features\n\n- add the page\n"
      refute_includes second_release, "The git history"
      refute_includes second_release, "release 2026.11.2"
    end
  end

  # The range of publish_release.rb: the previous release tag, then the tag of the version.
  def test_range_of_one_release_gives_only_its_section
    with_repository do |repository, after_sha|
      text = changelog(repository, after_sha: after_sha, range: [ "2026.11.1..2026.11.2" ])

      assert_includes section(text, "2026.11.2"), "- add the page"
      assert_nil section(text, "2026.11.1")
      refute_includes text, "The git history"
    end
  end
end
