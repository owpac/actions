require_relative "test_helper"
require_relative "../scripts/delete_candidates"

class DeleteCandidatesTest < Minitest::Test
  include CaptureOutput

  PATH = "users/owpac/packages/container/example-candidate"
  CANDIDATE = "ghcr.io/owpac/example-candidate"
  RELEASE_KEY = "84c255f97bd23bdd6f625e4a173459c4d968b382"
  OLDER_RELEASE_KEY = "1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c"
  PACKAGE_DELETE = [ "gh", "api", "-X", "DELETE", PATH ]
  OWNER_TYPE = [ "gh", "api", "users/owpac", "--jq", ".type" ]
  VERSIONS_LIST = [ "gh", "api", "--paginate", "--slurp", "#{PATH}/versions" ]
  TAG_LIST = [ "git", "for-each-ref", "--format=#{DeleteCandidates::TAG_FORMAT}", "refs/tags" ]
  INSPECT = [ "docker", "buildx", "imagetools", "inspect", "--raw" ]
  INDEX = "application/vnd.oci.image.index.v1+json"
  MANIFEST = "application/vnd.oci.image.manifest.v1+json"

  def setup
    @runner = FakeRunner.new
  end

  def version(id, day, hour, minute: 0, tags: [])
    DeleteCandidates::PackageVersion.new(id: id, digest: "sha256:#{id}", created_at: Time.utc(2026, 11, day, hour, minute), tags: tags)
  end

  # A candidate, and the response of the read of its index.
  def candidate(id, day, hour, key, minute: 0, children: [], prefix: "key")
    respond_index("sha256:#{id}", children.map { |child| { "mediaType" => MANIFEST, "digest" => child.digest } })
    version(id, day, hour, minute: minute, tags: [ "#{prefix}-#{key}" ])
  end

  def respond_index(digest, manifests)
    @runner.respond([ *INSPECT, "#{CANDIDATE}@#{digest}" ], JSON.generate("mediaType" => INDEX, "manifests" => manifests))
  end

  def release_tag(day, hour)
    DeleteCandidates::ReleaseTag.new(name: "2026.11.#{day}", committed_at: Time.utc(2026, 11, day, hour))
  end

  def delete_published_candidates(versions, release_tags = [ release_tag(22, 20) ])
    @output = standard_output do
      @deleted = DeleteCandidates.delete_published_candidates(CANDIDATE, PATH, versions, release_tags, RELEASE_KEY, run: @runner)
    end
    @deleted
  end

  def deleted_paths
    @runner.calls_with([ "gh", "api", "-X", "DELETE" ]).map(&:last)
  end

  def version_paths(*versions)
    versions.map { |version| "#{PATH}/versions/#{version.id}" }
  end

  def test_only_the_published_candidate_deletes_the_package
    its_platform = version(102, 22, 18, minute: 50)
    its_other_platform = version(103, 22, 18, minute: 40)
    published = candidate(101, 22, 19, RELEASE_KEY, children: [ its_platform, its_other_platform ])

    deleted = delete_published_candidates([ published, its_platform, its_other_platform ])

    assert_equal [ published, its_platform, its_other_platform ], deleted
    assert_equal [ PATH ], deleted_paths
  end

  def test_newer_candidate_of_the_next_release_stays
    its_platform = version(102, 22, 18, minute: 50)
    published = candidate(101, 22, 19, RELEASE_KEY, children: [ its_platform ])
    next_platform = version(202, 23, 9, minute: 50)
    next_candidate = candidate(201, 23, 10, "9f8e7d", children: [ next_platform ])

    deleted = delete_published_candidates([ next_candidate, next_platform, published, its_platform ])

    assert_equal [ published, its_platform ], deleted
    assert_equal version_paths(published, its_platform), deleted_paths
  end

  def test_no_version_deletes_nothing
    assert_empty delete_published_candidates([])
    assert_empty @runner.calls
  end

  def test_candidate_that_a_newer_push_replaced_is_deleted
    replaced_platform = version(52, 22, 9, minute: 50)
    replaced = candidate(51, 22, 10, "aaa111", children: [ replaced_platform ])
    published = candidate(101, 22, 19, RELEASE_KEY)
    next_candidate = candidate(201, 23, 10, "9f8e7d")

    deleted = delete_published_candidates([ next_candidate, published, replaced, replaced_platform ])

    assert_equal [ published, replaced, replaced_platform ], deleted
  end

  def test_untagged_version_between_a_replaced_and_the_published_candidate_is_deleted
    replaced = candidate(51, 22, 10, "aaa111")
    platform_of_a_failed_build = version(60, 22, 12)
    published = candidate(101, 22, 19, RELEASE_KEY)
    next_candidate = candidate(201, 23, 10, "9f8e7d")

    deleted = delete_published_candidates([ next_candidate, published, platform_of_a_failed_build, replaced ])

    assert_equal [ published, platform_of_a_failed_build, replaced ], deleted
  end

  def test_old_child_of_a_newer_candidate_stays
    published = candidate(101, 22, 19, RELEASE_KEY)
    # A failed platform build of the next candidate that ran again 2 days later.
    old_platform = version(150, 21, 10)
    new_platform = version(202, 23, 9, minute: 50)
    next_candidate = candidate(201, 23, 10, "9f8e7d", children: [ old_platform, new_platform ])

    deleted = delete_published_candidates([ next_candidate, new_platform, published, old_platform ])

    assert_equal [ published ], deleted
  end

  def test_no_published_candidate_gives_the_limit_of_the_release_tag
    old_platform = version(52, 22, 9, minute: 50)
    old_candidate = candidate(51, 22, 10, "aaa111", children: [ old_platform ])
    next_platform = version(202, 23, 9, minute: 50)
    next_candidate = candidate(201, 23, 10, "9f8e7d", children: [ next_platform ])

    deleted = delete_published_candidates([ next_candidate, next_platform, old_candidate, old_platform ])

    assert_equal [ old_candidate, old_platform ], deleted
    assert_includes @output, "the limit is the commit of the newest release tag"
  end

  def test_no_published_candidate_with_a_refused_package_delete_keeps_the_newest_candidate_complete
    @runner.fail(PACKAGE_DELETE, "gh: Forbidden (HTTP 403)")
    old_platform = version(52, 22, 9, minute: 50)
    old_candidate = candidate(51, 22, 10, "aaa111", children: [ old_platform ])
    newest_platform = version(62, 22, 14, minute: 50)
    newest_candidate = candidate(61, 22, 15, "bbb222", children: [ newest_platform ])

    deleted = delete_published_candidates([ newest_candidate, newest_platform, old_candidate, old_platform ])

    assert_equal [ old_candidate, old_platform ], deleted
    assert_equal [ PATH, *version_paths(old_candidate, old_platform) ], deleted_paths
  end

  def test_published_candidate_stays_complete_if_only_an_image_with_no_tag_stays
    its_platform = version(102, 22, 18, minute: 50)
    platform_index = version(103, 22, 18, minute: 55)
    published = candidate(101, 22, 19, RELEASE_KEY, children: [ its_platform ])
    # A platform image of a build that did not complete, after the release commit.
    newer_platform = version(301, 22, 20, minute: 10)

    deleted = delete_published_candidates([ newer_platform, published, platform_index, its_platform ])

    assert_equal [ platform_index ], deleted
    assert_includes @output, "The package stays with no other candidate: the versions 101, 102 stay."
  end

  def test_candidate_of_an_older_release_does_not_move_the_limit_back
    # A cleanup kept the candidate of 2026.11.20. 2026.11.22 built its image after the merge.
    kept_candidate = candidate(11, 20, 19, OLDER_RELEASE_KEY)
    replaced = candidate(51, 22, 10, "aaa111")
    head_of_the_merge = candidate(61, 22, 15, "bbb222")
    next_candidate = candidate(201, 23, 10, "9f8e7d")
    release_tags = [ release_tag(20, 20), release_tag(22, 20) ]

    deleted = delete_published_candidates([ next_candidate, head_of_the_merge, replaced, kept_candidate ], release_tags)

    assert_equal [ head_of_the_merge, replaced, kept_candidate ], deleted
  end

  def test_candidate_of_the_key_after_the_release_commit_is_the_limit
    # The job promote waited for the build of the head: the candidate comes after the merge.
    its_platform = version(102, 22, 20, minute: 5)
    published = candidate(101, 22, 20, RELEASE_KEY, minute: 10, children: [ its_platform ])
    next_candidate = candidate(201, 23, 10, "9f8e7d")

    deleted = delete_published_candidates([ next_candidate, published, its_platform ])

    assert_equal [ published, its_platform ], deleted
  end

  # The candidates of a version of owpac/actions before the key have the tag tree-<tree>.
  def test_candidates_before_the_key_are_candidates_as_the_others
    older = candidate(51, 22, 10, "aaa111", prefix: "tree")
    newer = candidate(201, 23, 10, "bbb222", prefix: "tree")

    deleted = delete_published_candidates([ newer, older ])

    assert_equal [ older ], deleted
  end

  def test_versions_with_no_tag_up_to_the_limit_go_and_no_version_stays_for_them
    platform_of_a_failed_build = version(60, 22, 12)
    newer_platform = version(301, 22, 21)

    deleted = delete_published_candidates([ newer_platform, platform_of_a_failed_build ])

    assert_equal [ platform_of_a_failed_build ], deleted
    refute_includes @output, "The package stays"
  end

  def test_refused_package_delete_with_no_candidate_keeps_the_newest_version
    @runner.fail(PACKAGE_DELETE, "gh: Validation Failed (HTTP 422)")
    older_platform = version(60, 22, 12)
    newest_platform = version(61, 22, 13)

    deleted = delete_published_candidates([ newest_platform, older_platform ])

    assert_equal [ older_platform ], deleted
    assert_includes @output, "the versions 61 stay"
  end

  def test_candidates_of_the_release_and_of_an_older_release_are_deleted
    older_published = candidate(11, 20, 19, OLDER_RELEASE_KEY)
    published = candidate(101, 22, 19, RELEASE_KEY)
    next_candidate = candidate(201, 23, 10, "9f8e7d")
    release_tags = [ release_tag(20, 20), release_tag(22, 20) ]

    deleted = delete_published_candidates([ next_candidate, published, older_published ], release_tags)

    assert_equal [ published, older_published ], deleted
  end

  def test_refused_package_delete_keeps_the_published_candidate_complete
    @runner.fail(PACKAGE_DELETE, "gh: Forbidden (HTTP 403)")
    replaced = candidate(51, 22, 10, "aaa111")
    its_platform = version(102, 22, 18, minute: 50)
    published = candidate(101, 22, 19, RELEASE_KEY, children: [ its_platform ])

    deleted = delete_published_candidates([ published, its_platform, replaced ])

    assert_equal [ replaced ], deleted
    assert_equal [ PATH, *version_paths(replaced) ], deleted_paths
    assert_includes @output, "::warning::GitHub refused to delete the package of the candidates"
  end

  def test_refused_package_delete_keeps_an_old_child_of_the_published_candidate
    @runner.fail(PACKAGE_DELETE, "gh: Validation Failed (HTTP 422)")
    # A failed platform build of the published candidate that ran again 2 days later.
    old_platform = version(90, 20, 10)
    platform_index = version(103, 22, 18, minute: 30)
    published = candidate(101, 22, 19, RELEASE_KEY, children: [ old_platform ])

    deleted = delete_published_candidates([ published, platform_index, old_platform ])

    assert_equal [ platform_index ], deleted
  end

  def test_configuration_error_of_the_package_delete_stops_the_job
    # GitHub gives "Package not found" if the repository has the role Write on the package.
    [ "gh: Bad credentials (HTTP 401)", "gh: Package not found. (HTTP 404)" ].each do |stderr|
      @runner = FakeRunner.new
      @runner.fail(PACKAGE_DELETE, stderr)
      published = candidate(101, 22, 19, RELEASE_KEY)

      output = standard_output do
        assert_raises(Actions::CommandError) do
          DeleteCandidates.delete_published_candidates(CANDIDATE, PATH, [ published ], [ release_tag(22, 20) ], RELEASE_KEY, run: @runner)
        end
      end
      assert_equal [ PATH ], deleted_paths
      assert_includes output, "::error::GitHub did not let the job delete the package of the candidates"
    end
  end

  def test_other_error_of_the_package_delete_stops_the_job
    @runner.fail(PACKAGE_DELETE, "gh: Server Error (HTTP 502)")
    published = candidate(101, 22, 19, RELEASE_KEY)

    error = assert_raises(Actions::CommandError) { delete_published_candidates([ published ]) }
    assert_includes error.message, "HTTP 502"
    assert_equal [ PATH ], deleted_paths
  end

  def test_error_of_an_index_read_deletes_nothing
    published = candidate(101, 22, 19, RELEASE_KEY)
    next_candidate = candidate(201, 23, 10, "9f8e7d")
    @runner.fail([ *INSPECT, "#{CANDIDATE}@#{next_candidate.digest}" ], "ERROR: manifest unknown")

    assert_raises(Actions::CommandError) { delete_published_candidates([ next_candidate, published ]) }
    assert_empty deleted_paths
  end

  def test_children_of_a_child_index_are_read
    respond_index("sha256:101", [ { "mediaType" => INDEX, "digest" => "sha256:110" }, { "mediaType" => MANIFEST, "digest" => "sha256:120" } ])
    respond_index("sha256:110", [ { "mediaType" => MANIFEST, "digest" => "sha256:111" } ])

    children = DeleteCandidates.index_children(CANDIDATE, "sha256:101", run: @runner)

    assert_equal [ "sha256:110", "sha256:111", "sha256:120" ], children
  end

  def clean
    @output = standard_output { @exit_code = DeleteCandidates.clean(CANDIDATE, RELEASE_KEY, run: @runner) }
    @exit_code
  end

  def test_clean_deletes_the_published_candidate
    @runner.respond(OWNER_TYPE, "User")
    @runner.respond(VERSIONS_LIST, <<~JSON)
      [[{"id": 201, "name": "sha256:201", "created_at": "2026-11-23T10:00:00Z", "metadata": {"container": {"tags": ["key-9f8e7d"]}}},
        {"id": 101, "name": "sha256:101", "created_at": "2026-11-22T19:00:00Z", "metadata": {"container": {"tags": ["key-#{RELEASE_KEY}"]}}}]]
    JSON
    @runner.respond(TAG_LIST, "2026.11.1\t2026-11-22T20:00:00Z")
    @runner.respond(INSPECT, '{"manifests": []}')

    assert_equal 0, clean
    assert_equal [ "#{PATH}/versions/101" ], deleted_paths
  end

  def test_clean_of_a_deleted_package_deletes_nothing
    @runner.respond(OWNER_TYPE, "User")
    @runner.fail(VERSIONS_LIST, "gh: Not Found (HTTP 404)")

    assert_equal 0, clean
    assert_empty deleted_paths
    assert_includes @output, "::warning::No candidate package, or the token cannot read it"
  end

  def test_clean_with_no_release_tag_fails
    @runner.respond(OWNER_TYPE, "User")
    @runner.respond(VERSIONS_LIST, "[[]]")
    @runner.respond(TAG_LIST, "")

    assert_equal 1, clean
    assert_includes @output, "::error::No release tag"
  end

  def test_release_tags_are_the_version_tags_with_their_commit_dates
    @runner.respond(TAG_LIST, "2026.11.1\t2026-11-20T20:00:00+01:00\n" \
                              "v1-test\t2026-11-21T10:00:00Z\n" \
                              "2026.11.2\t2026-11-22T20:00:00Z")

    expected = [
      DeleteCandidates::ReleaseTag.new(name: "2026.11.1", committed_at: Time.utc(2026, 11, 20, 19)),
      DeleteCandidates::ReleaseTag.new(name: "2026.11.2", committed_at: Time.utc(2026, 11, 22, 20))
    ]
    assert_equal expected, DeleteCandidates.release_tags(run: @runner)
    assert_equal [ TAG_LIST ], @runner.calls
  end

  def test_release_tag_with_no_commit_gives_a_warning
    @runner.respond(TAG_LIST, "2026.11.1\t\n2026.11.2\t2026-11-22T20:00:00Z")

    @output = standard_output { @tags = DeleteCandidates.release_tags(run: @runner) }

    assert_equal [ "2026.11.2" ], @tags.map(&:name)
    assert_includes @output, "::warning::The tag 2026.11.1 does not point to a commit"
  end

  def test_no_release_tag_gives_no_tag
    @runner.respond(TAG_LIST, "v1-test\t2026-11-21T10:00:00Z")

    assert_empty DeleteCandidates.release_tags(run: @runner)
  end

  def test_versions_of_all_the_pages_are_read
    pages = <<~JSON
      [[{"id": 1, "name": "sha256:1", "created_at": "2026-11-20T10:00:00Z", "metadata": {"container": {"tags": ["key-9f8e7d"]}}}],
       [{"id": 2, "name": "sha256:2", "created_at": "2026-11-20T09:00:00Z", "metadata": {"container": {"tags": []}}}]]
    JSON

    expected = [ version(1, 20, 10, tags: [ "key-9f8e7d" ]), version(2, 20, 9) ]
    assert_equal expected, DeleteCandidates.parse_versions(pages)
  end

  def test_version_with_no_tags_has_an_empty_list
    pages = '[[{"id": 3, "name": "sha256:3", "created_at": "2026-11-20T08:00:00Z", "metadata": {"container": {"tags": null}}}]]'

    assert_equal [ version(3, 20, 8) ], DeleteCandidates.parse_versions(pages)
  end

  def test_package_path_of_a_user
    assert_equal PATH, DeleteCandidates.package_path("ghcr.io/owpac/example-candidate", owner_type: "User")
  end

  def test_package_path_of_an_organization
    assert_equal "orgs/acme/packages/container/example-candidate", DeleteCandidates.package_path("ghcr.io/acme/example-candidate", owner_type: "Organization")
  end
end
