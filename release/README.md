# The release scripts

This folder has the implementation of the reusable workflows: the Ruby scripts of each job, their tests, and the template of git-cliff. The [README at the root](../README.md) tells how a project uses the workflows. This file tells how they work.

The scripts use only the standard library of Ruby, and the Ruby of the runners (3.2). Each job loads the scripts of the commit of its workflow (`job.workflow_sha`), in the folder `.owpac-actions`.

The scripts serve 2 release workflows: `release-docker.yml` (an image) and `release-files.yml` (files). The 2 workflows share the mode, the version, the tags, the notes and the GitHub release. The sections from [From a push to a release](#from-a-push-to-a-release) to [The concurrency groups](#the-concurrency-groups) tell how `release-docker.yml` works. The section [release-files.yml](#release-filesyml) tells how `release-files.yml` works.

## The files

| File | Job | Work |
|------|-----|------|
| [`scripts/actions.rb`](scripts/actions.rb) | all | The shared helpers: run a command, read a variable, write an output, a warning or an error. |
| [`scripts/release_tags.rb`](scripts/release_tags.rb) | `release-pr`, `publish`, `latest`, `cleanup` | The release tags `YYYY.M.N`: sort them, and find the newest, the oldest and the previous release. |
| [`scripts/release_pr.rb`](scripts/release_pr.rb) | `release-pr` | Finds the next version, writes `VERSION` and `CHANGELOG.md` on the branch `release`, and opens or updates its pull request. |
| [`scripts/version_files.rb`](scripts/version_files.rb) | `release-pr` | Writes the version in the files of the input `version-files`. Each file must have exactly one match. |
| [`scripts/merge_release_pr.rb`](scripts/merge_release_pr.rb) | `release-merge` | Merges the release pull request if it is CLEAN, not a draft, and on the head of `main`. |
| [`scripts/find_version.rb`](scripts/find_version.rb) | `version` | Finds the mode of the run, the version, the release commit and the commit of the build of the image. `FILTER=false` keeps the mode `check` with no filter, for `release-files.yml`. |
| [`scripts/ignore_rules.rb`](scripts/ignore_rules.rb) | `version` | Reads a list with the syntax of `.dockerignore` (`.dockerignore` and the input `ignore-paths`), with the rules of BuildKit. |
| [`scripts/build_key.rb`](scripts/build_key.rb) | `version` | The key of the candidate, shared by the 2 workflows: the files that the build can read, except the files of `ignore-paths`. Also the decision to build the candidate in the release pull request. |
| [`scripts/plan_image.rb`](scripts/plan_image.rb) | `version` (image) | Gives the key of the image. Then it decides the build of the release pull request: no build if the candidate of the key exists. |
| [`scripts/plan_build.rb`](scripts/plan_build.rb) | `version` (files) | Gives the key of the files of the build, the name of the candidate, the matrix of the builds and the folder of the build action. Then it decides the build, with the filter of the pull requests. |
| [`scripts/find_candidate.rb`](scripts/find_candidate.rb) | `version`, `release` (files) | Finds the candidate of a key: an artifact of a run of the branch `release` of the repository. |
| [`scripts/check_files.rb`](scripts/check_files.rb) | `version`, `candidate`, `release` (files) | Reads the input `files`, joins the files of the builds, writes the manifest and the checksums file, then checks the candidate before the release. |
| [`scripts/check_image_starts.rb`](scripts/check_image_starts.rb) | `build` | Starts the image and sends `GET /up` 2 times, 15 s apart. |
| [`scripts/join_images.rb`](scripts/join_images.rb) | `merge` | Joins the images of the 2 platforms in one tag. |
| [`scripts/promote_candidate.rb`](scripts/promote_candidate.rb) | `promote` | Gives the image of the key of the release to `IMAGE:<version>`: it keeps an earlier image, or copies the candidate. |
| [`scripts/publish_release.rb`](scripts/publish_release.rb) | `publish`, `release` (files) | Pushes the tag, then publishes the GitHub release with the notes of git-cliff: a draft release, the upload of the files (only for a release with files), then the publication. |
| [`scripts/tag_latest.rb`](scripts/tag_latest.rb) | `latest` | Gives `IMAGE:latest` the digest of `IMAGE:<version>`, if the version is the newest release tag. It reads the tags with the API of GitHub: the job has no checkout of the project. |
| [`scripts/delete_candidates.rb`](scripts/delete_candidates.rb) | `cleanup` | Deletes the candidates of the published versions. |
| [`scripts/delete_artifacts.rb`](scripts/delete_artifacts.rb) | `release` (files) | Deletes the candidates of the published version and of the older versions. |
| [`scripts/install_git_cliff.rb`](scripts/install_git_cliff.rb) | `release-pr`, `publish`, `minitest` | Installs the fixed version of git-cliff, and checks its SHA-512. |
| [`scripts/cliff.rb`](scripts/cliff.rb), [`cliff.toml`](cliff.toml) | `release-pr`, `publish` | The template of git-cliff, and the copy for the project. |

The scripts of [`runner/scripts`](../runner/scripts) (the workflow `runner-switch.yml`) also use `scripts/actions.rb`, and their tests use `test/test_helper.rb`.

## From a push to a release

```mermaid
flowchart TD
  push["Push to main"] --> pr["release-pr: VERSION, CHANGELOG.md, branch release"]
  pr --> key{"version: a newer commit on the pull request, or a candidate key-KEY?"}
  key -- yes --> keep["No build: the pull request keeps its candidate and its state"]
  key -- no --> draft["draft (manual-test): convert the pull request to a draft"]
  draft --> cand["build, start test, merge: candidate key-KEY"]
  cand --> merge{"release-merge: CLEAN, not a draft, on the head of main?"}
  keep --> merge
  merge -- no --> wait["Next day"]
  merge -- yes --> main["Squash merge: the release commit on main"]
  main --> version["version: mode release"]
  version --> promote["promote: keep, copy, or nothing"]
  promote -- "ready" --> publish
  promote -- "not ready" --> build["build and merge: fallback build, start test"]
  build --> publish["publish: tag, then GitHub release"]
  publish --> latest["latest: IMAGE:latest"]
  publish --> cleanup["cleanup: delete the published candidates"]
```

A merge squashes the release pull request: the commit on `main` is new, but it has the same files. Thus a candidate has the key of its files in its tag and in the label `com.owpac.build-key`, not the hash of a commit.

`plan_image.rb` gives the key (`build_key.rb`): a SHA-256 of the lines of `git ls-tree -r` for the files of the key, and of the input `context`. The files of the key are the files of the Docker context that `.dockerignore` keeps (or `Dockerfile.dockerignore`), except the files of `ignore-paths`. `VERSION`, `.github/workflows/release*.yml`, and `Dockerfile`, `.dockerignore` and `Dockerfile.dockerignore` of the context always stay in the key. The key reads the commit that the job `build` builds: the release commit for a push, and the merge of the pull request for a pull request.

`ignore_rules.rb` reads the patterns with the rules of BuildKit (`moby/patternmatcher` and the walker of `tonistiigi/fsutil`). A test of 2026-11-30 compared its result with the files that BuildKit sends to a build, for 39 lists: the results were the same. The module does not read `[`, `]`, `\` and `^`: a list with one of these characters excludes nothing, and thus gives more builds, never an old file.

## The modes

`find_version.rb` gives the mode of each run of `release-docker.yml`:

| Event | Mode | Jobs |
|-------|------|------|
| Push to `main`, the version of `VERSION` has no complete release | `release` | `promote`, `build` and `merge` if necessary, `publish`, `latest`, `cleanup` |
| Push to `main`, the version is released, or `VERSION` has `0.0.0` | `none` | none |
| The release pull request (branch `release` of the repository) | `candidate` | `draft` (with `manual-test`), `build`, `merge` (push to `CANDIDATE`), only if no candidate of the key exists |
| Another pull request that changes a file of the image | `check` | `build` (no push) |
| Another pull request, or another event | `none` | none |

A release is complete when the GitHub release is published, because the job `publish` publishes it last. The GitHub release starts as a draft, and the API gives HTTP 404 for a draft release. Thus, for a push to `main`:

```mermaid
flowchart TD
  v{"VERSION is 0.0.0?"} -- yes --> none1["none"]
  v -- no --> tag{"The version has a tag?"}
  tag -- no --> rel1["release"]
  tag -- yes --> same{"The tag is on the release commit?"}
  same -- no --> none2["none"]
  same -- yes --> gh{"The GitHub release is published?"}
  gh -- no --> rel2["release: complete it"]
  gh -- yes --> none3["none"]
```

The release commit is the last commit that changed `VERSION` (`git log -1 -- VERSION`), not the head of `main`. A run of a newer push releases the same commit.

## The decision of the job promote

```mermaid
flowchart TD
  read{"Read the label com.owpac.build-key of IMAGE:VERSION"}
  read -- "same key as the release" --> ready["ready: keep the image, no copy and no build"]
  read -- "other key, or no label" --> warn["warning: a release that did not complete"]
  read -- "not found" --> first
  read -- "other error, 3 times" --> stop["The job fails: no job changes the image"]
  warn --> first{"IMAGE:latest exists?"}
  first -- "no: first release of the package" --> build["build and merge"]
  first -- yes --> c{"The candidate key-KEY exists?"}
  c -- no --> build
  c -- yes --> copy{"Copy the candidate to IMAGE:VERSION"}
  copy -- done --> ready2["ready"]
  copy -- error --> build
```

- A tag that does not exist and a package that does not exist give the same error, `not found` (test of 2026-11-28).
- After another error (a registry that does not answer, a refused token), the job reads the image again: 3 reads in total, 10 s apart. Then it fails.
- A copy from one source keeps the bytes of the index: the release has the digest of the candidate.
- GHCR refuses a copy to a package that does not exist (HTTP 403). Thus the first release of a package builds its image.
- The job `build` of a release runs only after a correct job `promote` with no output `ready`.

## The images

| Tag | Who gives it | When |
|-----|--------------|------|
| `CANDIDATE:key-<key>` | the job `merge` of the release pull request | after the start test of the 2 platforms |
| `IMAGE:<version>` | the job `promote` (copy) or the job `merge` (fallback build) | before the job `publish` |
| `IMAGE:latest` | the job `latest` | after a correct job `publish`, if the version is the newest release tag |

The build pushes each platform by digest, with no tag. Then it pulls this exact image for the start test: the tested image is the pushed image. Each image has the labels `org.opencontainers.image.revision`, `org.opencontainers.image.version` and `com.owpac.build-key`. The revision of a candidate is the head of the branch `release` that built it: a later commit that keeps the key keeps this candidate.

`CANDIDATE` is a separate package (`ghcr.io/<owner>/<repository>-candidate`): the job `cleanup` can never delete a release.

## The concurrency groups

| Group | Runs | Effect |
|-------|------|--------|
| `release-main` | each push to `main` | One release at a time: two runs never read the same last tag. |
| `release-candidates` (`queue: max`) | the release pull request, and the jobs `promote` and `cleanup` | `promote` waits for the build of the head of the pull request. `cleanup` never deletes the package during a build. |
| `release-<ref>-<database>` | each other pull request | The pull requests never cancel a release. A new push cancels the check of the older commit, except with `check-only`. |

## release-files.yml

```mermaid
flowchart TD
  pr["release-pr: VERSION, the version files, CHANGELOG.md, branch release"] --> version["version: mode candidate, key of the files of the build"]
  version --> head{"Newer commit on the pull request, or a candidate of the key?"}
  head -- yes --> keep["No build: the pull request keeps its candidate and its state"]
  head -- no --> draft["draft (manual-test): convert the pull request to a draft"]
  draft --> build["build: the build action of the project, on each runner"]
  build --> join["candidate: join and check the files, upload release-files-VERSION-KEY"]
  join --> merge{"release-merge: CLEAN, not a draft, on the head of main?"}
  keep --> merge
  merge -- yes --> main["Squash merge: the release commit on main"]
  main --> release["release: find and check the candidate of the key"]
  release -- "no candidate" --> stop["The job fails: the release never builds the files"]
  release --> publish["Tag, draft release, upload of the files, publication"]
  publish --> cleanup["Delete the candidates of this version and of the older versions"]
```

### The modes

`find_version.rb` with `FILTER=false` gives the same modes as for `release-docker.yml`, but a pull request keeps the mode `check`. `plan_build.rb` then filters it: the output `build` is `true` only if the pull request changes a file of the build. The jobs change:

| Mode | Jobs |
|------|------|
| `release` | `release`: find the candidate, publish the files, delete the candidates |
| `candidate` | `draft` (with `manual-test`), `build` and `candidate` (upload), only if no candidate of the key exists |
| `check` | `build` and `candidate` (no upload), only if the pull request changes a file of the build |
| `none` | none |

`check-pull-requests: false` gives `build: false` to the other pull requests. `check-only` keeps the filter and ignores `check-pull-requests`, for the tests of owpac/actions.

### The key and the candidate

`plan_build.rb` gives the key (`build_key.rb`): a SHA-256 of the lines of `git ls-tree -r` for the files of the key, and of 4 inputs. The inputs are `files`, `checksums-file`, `build-action` and the names of `builds`. The files of the key are all the files of the repository, except the files of `ignore-paths`. `VERSION`, `.github/workflows/release*.yml` and the folder of the build action always stay in the key.

The filter of the other pull requests uses other files: `VERSION`, `.github/workflows/release*.yml`, the folder of the build action, and the globs of `paths`.

- A release pull request builds the head of the pull request, not its merge with `main`. The squash merge on `main` has the same files: the release commit has the same key.
- The candidate is the artifact `release-files-<version>-<key>`. It has the folder `files/` and the file `manifest.sha256`, with the SHA-256 of each file.
- `find_candidate.rb` keeps only an artifact that has not expired, from a run of the branch `release` of the repository. A fork can also have a branch `release`, and its run can upload an artifact with the same name.
- Each build uploads its files in the artifact `release-files-part-<key>-<name>` (1 day), in a folder with the name of the build. The job `candidate` joins the parts of its key: 2 calls of the workflow in the same run do not mix their parts.

### The concurrency groups of release-files.yml

| Group | Runs | Effect |
|-------|------|--------|
| `release-main` | each push to `main` | One release at a time. |
| `release-candidates` (`queue: max`) | the release pull request, and the job `release` | `release` waits for the build of the head of the pull request. The cleanup never runs during a build. |
| `release-<ref>-files` | each other pull request | The pull requests never cancel a release. A new push cancels the check of the older commit, except with `check-only`. |

## The changelog and the notes

- `release_pr.rb` writes all of `CHANGELOG.md` again at each run, from the release tags (`git cliff --output`). A commit that came late goes into the section of its release.
- The body of the release pull request has the notes of the next version (`git cliff <last tag>..HEAD --unreleased`).
- `publish_release.rb` writes the notes after the tag, with the range `<previous release tag>..<version>`, also in a new run of an older release. If git-cliff gives no section, the notes use `CHANGELOG.md` of the release commit (`git show <commit>:CHANGELOG.md`).
- The first release has no previous release tag. With the input `first-release-after-sha`, the scripts give the range `<sha>..<end>` to git-cliff, and the template adds one line for the older history. With no input, git-cliff reads all the history.
- `Cliff.release_range` gives the range of one release to the 2 scripts. Do not use `--latest` with a range: git-cliff then ignores the range (test of 2026-11-28).
- GitHub refuses a pull request body of more than 65536 characters, and a release body of more than 125000 characters. The scripts compare the bytes, and give a link to `CHANGELOG.md` in place of the notes.

## The tests

- The unit tests (`test/*_test.rb`) give a `FakeRunner` in place of the commands: no test runs git, gh or docker, except the next ones.
- `test/cliff_render_test.rb` runs the real git-cliff on a temporary git repository. Without git-cliff, it is skipped, except in GitHub Actions.
- `test/check_image_starts_test.rb` starts a local TCP server for the HTTP errors of the start test.
- The job `integration` of [`test.yml`](../.github/workflows/test.yml) calls `release-docker.yml` with the image of [`test/fixtures/docker`](test/fixtures/docker), with PostgreSQL and with SQLite, in the mode `check-only`.
- The jobs `integration-files` and `integration-files-default` of `test.yml` call `release-files.yml` with the build action of [`test/fixtures/files`](test/fixtures/files), in the mode `check-only`. The first job has 2 runners (x64 and arm64). The second job has the default build.

The [README at the root](../README.md#development) gives the commands of the local checks.
