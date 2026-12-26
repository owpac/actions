# owpac/actions

Reusable GitHub Actions workflows for the releases of a project, for the runners of its jobs and for the security fixes of its dependencies, and an action that installs apt packages with a cache and a time limit. One update of this repository serves all the projects that call it.

The workflows give these releases:

- The version is CalVer `YYYY.M.N`: the month in UTC, and the number of the release in this month. The month has no leading zero.
- Before the first release, `VERSION` contains `0.0.0`.
- git-cliff writes `CHANGELOG.md` and the notes of each GitHub release from the commit messages (Conventional Commits).
- A Rails project gets a Docker image for `linux/amd64` and `linux/arm64` in GHCR, `ghcr.io/<owner>/<repository>:<version>` and `:latest`.
- A project with files, for example a firmware or binaries, gets a GitHub release with these files.

| Workflow or action | Use |
|--------------------|-----|
| [`release-pr.yml`](.github/workflows/release-pr.yml) | Opens and updates the pull request `chore: release YYYY.M.N`. |
| [`release-merge.yml`](.github/workflows/release-merge.yml) | Merges the release pull request, if all its checks pass. |
| [`release-docker.yml`](.github/workflows/release-docker.yml) | Builds, starts and releases the Docker image of a Rails project, with PostgreSQL or SQLite. |
| [`release-files.yml`](.github/workflows/release-files.yml) | Builds the files of a project with its own build action, then releases the same files. See [Release files](#release-files). |
| [`runner-switch.yml`](.github/workflows/runner-switch.yml) | Moves the Linux jobs of a private project to Ubicloud when GitHub refuses them for the billing, then back to GitHub. See [Switch the runners when GitHub refuses the jobs](#switch-the-runners-when-github-refuses-the-jobs). |
| [`apt-install`](apt-install/action.yml) | Installs apt packages in a job of a project, with a cache, a time limit and new attempts for each download. See [Install apt packages](#install-apt-packages). |
| [`bundler-audit-fix.yml`](.github/workflows/bundler-audit-fix.yml) | Each day, updates the gems with a security advisory of ruby-advisory-db, and opens a pull request with auto-merge. See [Fix the security advisories of the gems](#fix-the-security-advisories-of-the-gems). |
| [`dependabot-merge.yml`](.github/workflows/dependabot-merge.yml) | Enables the auto-merge of the security updates of Dependabot. See [Merge the security updates of Dependabot](#merge-the-security-updates-of-dependabot). |

The Ruby scripts of [`release/scripts`](release/scripts), [`runner/scripts`](runner/scripts), [`apt-install/scripts`](apt-install/scripts) and [`dependency/scripts`](dependency/scripts) do the work of each job. They use only the standard library of Ruby, and the Ruby of the runners (3.2). The job `audit` of `bundler-audit-fix.yml` is the exception: it uses the Ruby of the project (3.2 or later), and Bundler. Each job loads the scripts of the commit of its workflow: the scripts always have the version of the workflow. [`release/README.md`](release/README.md) tells how the jobs and the scripts work.

## How a release works

1. After each push to `main`, and each day, `release-pr.yml` writes the next version in `VERSION`, and all of `CHANGELOG.md` again from the release tags. It pushes the branch `release` and opens or updates its pull request.
2. In this pull request, `release-docker.yml` builds the image, starts it, and pushes it as a candidate: `ghcr.io/<owner>/<repository>-candidate:key-<key>`. The key is a hash of the files of the image: a commit that changes no file of the image keeps the candidate, with no new build. See [The key of the candidate](#the-key-of-the-candidate).
3. Each day, `release-merge.yml` merges the release pull request if all its checks pass and if it is on the head of `main`. You can also merge the pull request yourself.
4. The merge starts `release-docker.yml` on `main`. The workflow copies the candidate to `<version>`, with the same digest and no new build. Then it tags the commit and publishes the GitHub release. After the release, it gives `latest` to the same image, and deletes the candidates that it does not need.

For a project with files, the steps 2 and 4 change: see [Release files](#release-files).

If a release does not complete, see [Recover a failed release](#recover-a-failed-release).

The header of [`release-docker.yml`](.github/workflows/release-docker.yml) gives the details: the first build of a package, the lock of the candidates and the cleanup.

To stop the releases, convert the release pull request to a draft. `release-merge.yml` does not merge a draft.

## Use the workflows in a project

### Prepare the project

1. Install a GitHub App on the repository, with the permissions Contents (read and write), Pull requests (read and write) and Workflows (read and write). A pull request or a merge of `GITHUB_TOKEN` starts no workflow: the App is necessary. The release workflow pushes the tag with the permission Workflows: see [GitHub refuses the tag](#github-refuses-the-tag).
2. Add the repository variable `RELEASE_APP_CLIENT_ID`: the client ID of the App.
3. Add the repository secret `RELEASE_APP_PRIVATE_KEY`: a private key of the App.
4. Write `0.0.0` in `VERSION`.
5. Allow the squash merge in the settings of the repository. `release-merge.yml` merges with a squash.
6. Remove `cliff.toml`, if the project has one. The template [`release/cliff.toml`](release/cliff.toml) gives the configuration of git-cliff.

The job cleanup deletes the old candidates. If it gets HTTP 404 on a delete, give the repository the role Admin on the package of the candidates (package settings, Manage Actions access). A package that a workflow of the repository made already gives this role to the repository (test of 2026-11-28).

The owner and the name of the repository must be lowercase: GHCR accepts only lowercase names, and the name of the image is `ghcr.io/<owner>/<repository>`.

### Pin a release of owpac/actions

Give the commit of a release tag of owpac/actions, with the version in a comment:

```yaml
uses: owpac/actions/.github/workflows/release-docker.yml@<commit of the tag> # 2026.11.1
```

`git ls-remote https://github.com/owpac/actions refs/tags/<version>` gives the commit of a tag. Use the same commit for the 3 workflows.

### Call the workflows

`.github/workflows/release-pr.yml` of the project:

```yaml
name: release-pr

on:
  push:
    branches: [main]
  schedule:
    - cron: "17 0 * * *"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  release-pr:
    uses: owpac/actions/.github/workflows/release-pr.yml@<commit of the tag> # 2026.11.1
    with:
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
    secrets:
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

`.github/workflows/release-merge.yml` of the project:

```yaml
name: release-merge

on:
  schedule:
    - cron: "0 19 * * *"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  release-merge:
    uses: owpac/actions/.github/workflows/release-merge.yml@<commit of the tag> # 2026.11.1
    with:
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
    secrets:
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

`.github/workflows/release.yml` of a Rails project with PostgreSQL:

```yaml
name: release

on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  release:
    uses: owpac/actions/.github/workflows/release-docker.yml@<commit of the tag> # 2026.11.1
    permissions:
      contents: write
      packages: write
      pull-requests: write
    with:
      database: postgres
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
      runner-arm64: ${{ vars.RUNNER_ARM64 || 'ubuntu-24.04-arm' }}
      container-environment: |
        SOLID_QUEUE_IN_PUMA=true
        RAILS_LOG_TO_STDOUT=true
        BASE_URL=http://localhost:3000
        SECRET_KEY_BASE=<random>
    secrets:
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

Before you give `release-app-client-id` to the release workflow, give the permission Workflows (read and write) to the App, and accept it in each installation. Without this permission, each release stops at the token of the App. With no `release-app-client-id`, the release uses `GITHUB_TOKEN`: see [GitHub refuses the tag](#github-refuses-the-tag).

For a Rails project with SQLite, change the block `with`:

```yaml
    with:
      database: sqlite
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
      runner-arm64: ${{ vars.RUNNER_ARM64 || 'ubuntu-24.04-arm' }}
      container-environment: |
        BASE_URL=http://localhost:3000
        SECRET_KEY_BASE=<random>
```

Do not add a filter `paths` to `release.yml`: the workflow starts for each pull request, and its job `version` filters the files (see [The filter of the pull requests](#the-filter-of-the-pull-requests)).

Add the check `release / result` to the ruleset of `main`. The job `result` of `release-docker.yml` always runs, and fails if a build or another job fails. Thus GitHub refuses the merge of a pull request during the build of its image, also an auto-merge. The name of the check is `<job of the project> / result`: `release / result` for the job `release` of the examples. Do not require the checks `build amd64` and `build arm64`. If a pull request changes no file of the image, these checks have the name `build ${{ matrix.arch }}`, and the pull request waits for them.

Do not add a block `concurrency` to the workflows of the project. The reusable workflows have their own groups. If the workflow of the project has the same group, GitHub cancels the run (deadlock).

## Release files

`release-files.yml` releases the files of a project, for example a firmware or binaries. The logic is the same as for an image: the release pull request builds a candidate, and the release publishes this candidate with no new build.

1. In the release pull request, `release-files.yml` runs the build action of the project on each runner of the input `builds`. It keeps the files as a candidate: the artifact `release-files-<version>-<key>`. A commit that keeps the key keeps the candidate: see [The key of the candidate](#the-key-of-the-candidate).
2. With `manual-test: true`, the release pull request is a draft. A person downloads the files of the candidate and tests them, then marks the pull request as ready for review. See [Test the candidate before the merge](#test-the-candidate-before-the-merge).
3. `release-merge.yml` merges the pull request if it is not a draft and if all its checks pass.
4. The merge starts `release-files.yml` on `main`. The workflow downloads the candidate and tags the commit. Then it publishes a GitHub release with the files, and deletes the candidates of this version and of the older versions.

The release never builds the files: it publishes only the files of the release pull request. If no candidate has the key of the release commit, the release stops. See [A release of files with no candidate](#a-release-of-files-with-no-candidate).

### The build action

The project writes its build in a composite action: `.github/actions/release-build/action.yml`. The input `build-action` gives another folder. The action gets 3 inputs:

| Input | Value |
|-------|-------|
| `build` | The name of the build: the first word of a line of `builds`, or `default`. |
| `version` | The version of the release, from `VERSION`. |
| `output-directory` | An empty folder. The action writes the files of the release in this folder, with no subfolder. |

- The action runs in the checkout of the project, at the commit of the build: the head of the release pull request, or the merge of another pull request.
- `uses:` takes no expression. Thus the workflow copies the folder of the action to `.owpac-release-build/` in the checkout, then runs this copy. `github.action_path` gives the copy.
- The token of the build job can only read the repository.
- Together, the builds write exactly the files of the input `files`. Each file comes from one build. An empty file, a folder, or a file that is not in `files` stops the workflow.
- The action can use other actions, for example `actions/cache` or an action that installs a toolchain.

An example for a firmware:

```yaml
name: release-build
description: Build the release files of the project.
inputs:
  build:
    description: The name of the build.
  version:
    description: The version of the release.
  output-directory:
    description: The folder of the release files.
runs:
  using: composite
  steps:
    - uses: actions/cache@<commit> # <version>
      with:
        path: .tools
        key: tools-${{ runner.os }}-${{ hashFiles('tools.lock') }}
    - shell: bash
      env:
        OUTPUT: ${{ inputs.output-directory }}
      run: |
        ./build.sh
        cp target/firmware.bin target/firmware.elf "$OUTPUT/"
        (cd "$OUTPUT" && sha256sum firmware.bin > firmware.bin.sha256)
```

### Call release-files.yml

`.github/workflows/release.yml` of the project:

```yaml
name: release

on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  release:
    uses: owpac/actions/.github/workflows/release-files.yml@<commit of the tag> # 2026.11.1
    permissions:
      contents: write
      actions: write
      pull-requests: write
    with:
      files: |
        firmware.bin
        firmware.bin.sha256
        firmware.elf
      paths: |
        firmware/**
      ignore-paths: |
        *.md
        docs/
      manual-test: true
      check-pull-requests: false
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
    secrets:
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

The block `with` of `.github/workflows/release-pr.yml` of the project gets 2 more inputs:

```yaml
    with:
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
      manual-test: true
      version-files: |
        firmware/Cargo.toml ^version = "(.+)"$
        firmware/Cargo.lock ^name = "firmware"\nversion = "(.+)"$
```

`.github/workflows/release-merge.yml` does not change: see [Call the workflows](#call-the-workflows).

### Build on more than one runner

The input `builds` gives one build on each line: a name, then a runner. Each build runs on its runner, at the same time as the other builds. The action reads `inputs.build` to choose its target:

```yaml
      files: |
        app-linux-x86_64
        app-linux-aarch64
        app-macos-x86_64
        app-macos-aarch64
      builds: |
        linux-x86_64 ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
        linux-aarch64 ${{ vars.RUNNER_ARM64 || 'ubuntu-24.04-arm' }}
        macos-x86_64 macos-15-intel
        macos-aarch64 macos-15
      checksums-file: SHA256SUMS
```

- A build can run on macOS: the build jobs run no script of owpac/actions.
- No build sees the files of the other builds. Thus `checksums-file` gives a file that the workflow writes after the builds, with the SHA-256 of all the files (the format of `sha256sum`). The release publishes it with the files.

If a build fails, the other builds continue: the run shows the result of each build. The job `candidate` runs only if all the builds pass. "Re-run failed jobs" runs only the failed builds again. The job `candidate` then reads the files of the other builds from the earlier attempt. These files stay 1 day.

If the earlier attempt is more than 1 day old, run all the jobs again ("Re-run all jobs").

### The cache of the build

A run of a pull request reads only the caches of its pull request and of `main`. Each release opens a new release pull request, and `release-files.yml` never builds on `main`. Thus the first build of each release pull request has no cache. To keep a cache, write the same cache in a job on `main`, for example in the CI of the project.

### Dependabot and the build action

Dependabot updates the actions of the build action only if `directories` gives its folder:

```yaml
  - package-ecosystem: github-actions
    directories:
      - /
      - /.github/actions/release-build
```

### The version in other files

The input `version-files` of `release-pr.yml` writes the version in other files, in the same commit as `VERSION`. Give one file on each line: the path, a space, then a Ruby regular expression with one group. The group is the version. `^` and `$` match at the start and at the end of each line, and `\n` matches a new line.

[Call release-files.yml](#call-release-filesyml) gives an example. Each file must have exactly one match. If not, `release-pr.yml` stops, and the branch `release` does not change. The version `YYYY.M.N` is also a correct version for Cargo.

## Inputs and secrets

### release-pr.yml

| Input or secret | Default | Use |
|-----------------|---------|-----|
| `release-app-client-id` | required | The client ID of the GitHub App. |
| `name` | the name of the repository | The name of the project in `CHANGELOG.md`. |
| `runner-x64` | `ubuntu-24.04` | The runner of the job. |
| `first-release-after-sha` | empty | A full commit SHA: the first release lists only the commits after it. See [The first release](#the-first-release). |
| `version-files` | empty | Other files of the version, one on each line: the path, then a Ruby regular expression with one group. See [The version in other files](#the-version-in-other-files). |
| `manual-test` | `false` | Opens the release pull request as a draft. Give the same value to `release-files.yml` or `release-docker.yml`. |
| secret `RELEASE_APP_PRIVATE_KEY` | required | A private key of the GitHub App. |

### release-merge.yml

| Input or secret | Default | Use |
|-----------------|---------|-----|
| `release-app-client-id` | required | The client ID of the GitHub App. |
| `runner-x64` | `ubuntu-24.04` | The runner of the job. |
| secret `RELEASE_APP_PRIVATE_KEY` | required | A private key of the GitHub App. |

### release-docker.yml

| Input or secret | Default | Use |
|-------|---------|-----|
| `database` | required | `postgres` or `sqlite`. `postgres` starts a PostgreSQL service for the start test. |
| `container-environment` | empty | The other variables of the container for the start test, one `KEY=value` on each line. |
| `name` | the name of the repository | The name of the project in the notes of the releases. |
| `paths` | empty | More files of the image for the filter of the pull requests, one glob on each line. See [The filter of the pull requests](#the-filter-of-the-pull-requests). |
| `ignore-paths` | empty | Files of the context that do not change the image, with the syntax of `.dockerignore`. See [The key of the candidate](#the-key-of-the-candidate). |
| `context` | `.` | The path of the Docker context. |
| `runner-x64` | `ubuntu-24.04` | The runner of the jobs that run the scripts, and of the build of `linux/amd64`. |
| `runner-arm64` | `ubuntu-24.04-arm` | The runner of the build of `linux/arm64`. |
| `manual-test` | `false` | Converts the release pull request to a draft before each new build. Give the same value to `release-pr.yml`. See [Test the candidate before the merge](#test-the-candidate-before-the-merge). |
| `check-only` | `false` | Builds and starts the image with no push and no release. For the tests of owpac/actions. |
| `first-release-after-sha` | empty | A full commit SHA: the notes of the first release list only the commits after it. See [The first release](#the-first-release). |
| `release-app-client-id` | empty | The client ID of the GitHub App, with the permission Workflows. The job `publish` pushes the tag with a token of the App. See [GitHub refuses the tag](#github-refuses-the-tag). |
| secret `RELEASE_APP_PRIVATE_KEY` | empty | A private key of the GitHub App. Necessary with `release-app-client-id`. |

With no `release-app-client-id`, `release-docker.yml` uses only `GITHUB_TOKEN`.

### release-files.yml

| Input or secret | Default | Use |
|-------|---------|-----|
| `files` | required | The names of the files of the release, one on each line. Together, the builds give exactly these files. |
| `build-action` | `.github/actions/release-build` | The folder of the build action of the project. See [The build action](#the-build-action). |
| `paths` | empty | More files of the build for the filter of the pull requests, one glob on each line. See [The filter of the pull requests](#the-filter-of-the-pull-requests). |
| `ignore-paths` | empty | Files that do not change the files of the release, with the syntax of `.dockerignore`. See [The key of the candidate](#the-key-of-the-candidate). |
| `builds` | empty | One build on each line: `<name> <runner>`. With no line, one build `default` runs on `runner-x64`. |
| `checksums-file` | empty | The name of a file with the SHA-256 of all the files. The release publishes it with the files. |
| `manual-test` | `false` | Converts the release pull request to a draft before each new build. Give the same value to `release-pr.yml`. |
| `check-pull-requests` | `true` | Builds the files, with no upload, in each other pull request that changes a file of the build. |
| `build-timeout-minutes` | `60` | The limit of each build, in minutes. |
| `retention-days` | `90` | The number of days that the candidate stays. A public repository accepts 90 days at most. |
| `name` | the name of the repository | The name of the project in the notes of the releases. |
| `runner-x64` | `ubuntu-24.04` | The runner of the jobs that run the scripts. |
| `check-only` | `false` | Builds the files with no upload and no release. For the tests of owpac/actions. |
| `first-release-after-sha` | empty | A full commit SHA: the notes of the first release list only the commits after it. See [The first release](#the-first-release). |
| `release-app-client-id` | empty | The client ID of the GitHub App, with the permission Workflows. The job `release` pushes the tag with a token of the App. See [GitHub refuses the tag](#github-refuses-the-tag). |
| secret `RELEASE_APP_PRIVATE_KEY` | empty | A private key of the GitHub App. Necessary with `release-app-client-id`. |

With no `release-app-client-id`, `release-files.yml` uses only `GITHUB_TOKEN`.

### Runners

The jobs that run the scripts need Ubuntu 24.04 with its Ruby 3.2. Do not give `ubuntu-latest`: it can be a newer Ubuntu. A runner of another provider must have the same software as the GitHub image of Ubuntu 24.04.

The runners `ubicloud-standard-2` (x64) and `ubicloud-standard-2-arm` (arm64) of Ubicloud have this software: Ubuntu 24.04, Ruby 3.2, gh, git, and Docker with buildx (test of 2026-11-29). [`runner-switch.yml`](#switch-the-runners-when-github-refuses-the-jobs) gives these runners to the jobs when GitHub refuses its own runners.

### Permissions

| Workflow | Permissions of the calling job |
|----------|--------------------------------|
| `release-pr.yml` | `contents: read`. The token of the App does the work. |
| `release-merge.yml` | `contents: read`. The token of the App does the work. |
| `release-docker.yml` | `contents: write` (the tags and the releases), `packages: write` (the images) and `pull-requests: write` (the draft). |
| `release-files.yml` | `contents: write` (the tags and the releases), `actions: write` (the candidates) and `pull-requests: write` (the draft). |
| `bundler-audit-fix.yml` | `contents: read`. The token of the App does the work. |
| `dependabot-merge.yml` | `contents: write` and `pull-requests: write`: `GITHUB_TOKEN` enables the auto-merge. |

GitHub checks the permissions of each job of the called workflow, also of the jobs that do not run. Thus the calling job of `release-docker.yml` needs the 3 permissions, also for a pull request and with no `manual-test`.

With `release-app-client-id`, the token of the App pushes the tag of `release-docker.yml` and `release-files.yml`. `GITHUB_TOKEN` still creates the GitHub release. A tag of the App starts the workflows of the project that run on a push of this tag: a workflow with `on: push` and no filter, or with a filter `tags`. A tag of `GITHUB_TOKEN` starts no workflow.

## The filter of the pull requests

A pull request builds the image only if it changes one of these files, relative to the root of the repository:

- `Dockerfile`, `.dockerignore`, `Gemfile`, `Gemfile.lock`, `vendor/**` and `bin/docker-entrypoint`: the files that the Dockerfile reads before `COPY . .`.
- `config/environments/production.rb`, `config/database.yml`, `config/puma.rb`, `config/cable.yml`, `config/cache.yml`, `config/queue.yml`, `config/recurring.yml` and `db/*_schema.rb`: the files that only the start of the image reads.
- `VERSION` and `.github/workflows/release*.yml`.

The input `paths` adds more globs. A glob uses a part of the syntax of the filter `paths` of GitHub: `*` gives each character except `/`, `**` gives each character, and `?` gives one character except `/`. The filter reads `!` and `[` as text, and gives a warning.

The list `IMAGE_FILES` of [`find_version.rb`](release/scripts/find_version.rb) gives the default files.

`release-files.yml` builds the files of another pull request only if the pull request changes one of these files: `VERSION`, `.github/workflows/release*.yml`, the folder of the build action, and the globs of its input `paths`. With `check-pull-requests: false`, the files build only in the release pull request.

In the 2 workflows, a new push to another pull request cancels the check of the older commit, except with `check-only`. The filter does not apply to the release pull request: its key decides the build (see [The key of the candidate](#the-key-of-the-candidate)).

The workflows build or release only for a push to `main` and for a pull request. Another event gives no build.

## The key of the candidate

The release pull request builds a new candidate only if the key of its files changes. The key is a SHA-256 of 2 parts: the files that the build can read, and the inputs that change the result of the build.

| Workflow | The files that the build can read | The inputs in the key |
|----------|-----------------------------------|-----------------------|
| `release-docker.yml` | The files of the Docker context, except the files of `.dockerignore`: Docker does not send these files to the build. | `context` |
| `release-files.yml` | All the files of the repository: a build action can read each file. | `files`, `checksums-file`, `build-action` and the names of `builds` |

- The input `ignore-paths` removes more files from the key, in the 2 workflows.
- These files always stay in the key: `VERSION`, `.github/workflows/release*.yml`, and the files of the build. The files of the build are `Dockerfile`, `.dockerignore` and `Dockerfile.dockerignore` of the context, or the folder of the build action.
- If the context has `Dockerfile.dockerignore`, this file replaces `.dockerignore`, as in Docker.

A commit that changes no file of the key keeps the key: the release pull request keeps its candidate and its state, with no new build. A commit that changes a file of the key gives a new key, and thus a new build. The runners are not in the key: a switch of the runners keeps the candidate.

To keep the candidate after a change of the documentation, remove the documentation from the key:

- `release-docker.yml`: exclude the documentation and the tests from the image in `.dockerignore`. The image also gets smaller. For example:

  ```
  *.md
  /docs/
  /test/
  ```

- `release-files.yml`: give the same patterns to `ignore-paths`.

`*.md` also removes `CHANGELOG.md` from the key. `release-pr.yml` writes this file again after each push to `main`: with `CHANGELOG.md` in the key, each commit gives a new build.

> [!CAUTION]
> Give to `ignore-paths` only files that do not change the result of the build. If a file of `ignore-paths` changes, the release publishes the old candidate, with the old file and no error.

A candidate keeps the base image and the tools of its build. A new base image goes into a release only after a change of a file of the key, for example the `Dockerfile`.

### The syntax of the patterns

`.dockerignore` and `ignore-paths` have the syntax of [`.dockerignore`](https://docs.docker.com/build/concepts/context/#dockerignore-files). The workflows read the patterns with the rules of BuildKit, the builder of Docker:

- A line that starts with `#` is a comment. An empty line has no effect.
- `*` gives each character except `/`, `?` gives one character except `/`, and `**` gives each number of folders.
- A pattern of a folder also matches each file in this folder.
- A pattern that starts with `!` includes the files again. The last pattern that matches a file decides.
- A `/` at the start has no effect. The patterns of `.dockerignore` are relative to the context. The patterns of `ignore-paths` are relative to the root of the repository.

The workflows do not read `[`, `]`, `\` and `^`. A list with one of these characters gives a warning, and excludes no file from the key: each commit then gives a new build.

## Test the candidate before the merge

Give `manual-test: true` to `release-pr.yml` and to the release workflow (`release-docker.yml` or `release-files.yml`):

1. `release-pr.yml` opens the release pull request as a draft.
2. Before each new build of the candidate, the job `draft` converts the pull request to a draft again. GitHub accepts this conversion from `GITHUB_TOKEN` only with `contents: write`.
3. The summary of the run gives the candidate:
   - `release-docker.yml`: the summary of the job `merge` gives the command `docker pull <candidate>`. For a private repository, run `docker login ghcr.io` first, with a token that can read the packages.
   - `release-files.yml`: the summary of the job `candidate` gives the files, their SHA-256, and the command to download them: `gh run download <run> -R <repository> -n <candidate>`.
4. Test the candidate, then mark the pull request as ready for review. `release-merge.yml` merges it at its next run.

A commit that keeps the key gives no build, and the pull request keeps its state. The summary of the job `version` then gives the candidate.

Add a check of the workflow `release` to the ruleset of `main`, for example `release / result` of `release-docker.yml` (see [Call the workflows](#call-the-workflows)). Then GitHub refuses a merge of the release pull request during a build.

## The start test

Each build starts the image before any push, and sends `GET /up` to the port 3000. After the first answer, the test waits 15 s. Then the container must still run and answer again. An image that does not start never gets a tag.

The test sends `GET /up` over HTTP, and accepts only the status 200. If the project has `config.force_ssl = true`, exclude `/up` from the redirect to HTTPS, as the template of Rails shows: `config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }`.

- With `database: postgres`, a PostgreSQL 16 service runs on the runner. The container gets `DATABASE_URL`, `CACHE_DATABASE_URL`, `QUEUE_DATABASE_URL` and `CABLE_DATABASE_URL`. The database has only `release_production`: the entrypoint of the image must run `db:prepare`, which makes the other databases.
- With `database: sqlite`, no service runs.
- The value `<random>` in `container-environment` gives a new random value, for example for `SECRET_KEY_BASE`.
- A line of `container-environment` replaces a database variable with the same name.

## The first release

The first release lists all its commits in `CHANGELOG.md` and in its notes, as each other release.

A project can have a long history before its first release. In this case, give the input `first-release-after-sha` to `release-pr.yml` and to `release-docker.yml`. The value is a full commit SHA before the first release. The first release then lists only the commits after this commit, and one line with a link to this commit for the older history.

- Give the same value to the 2 workflows.
- Keep the input after the first release: `release-pr.yml` writes all of `CHANGELOG.md` again at each run.
- The input changes only the section of the first release.

GitHub refuses the body of a pull request with more than 65536 characters, and the body of a release with more than 125000 characters. If the notes are too long, the body of the pull request or of the release gives a link to `CHANGELOG.md`.

## Recover a failed release

A release can stop before its end, for example if the start test of a build fails. Then `VERSION` on `main` has a version with no complete release. `release-pr.yml` opens no new pull request, and its log tells that the release has no tag yet. Find the state of the release, then do the procedure of this state.

The jobs of a release can run again with no risk:

- `promote` keeps an image `<version>` that has the key of the release: its digest does not change.
- `publish` keeps a tag, a draft release or a release that exists. It publishes a draft again.
- `latest` moves `latest` only after a correct `publish`. If a newer release tag exists, `latest` does not change.
- `release` of `release-files.yml` keeps a tag, a draft release or a release that exists. It uploads the files to a draft again, then publishes it.

### The version has no tag

The job `promote`, `build`, `merge` or `publish` failed before the tag.

1. Read the log of the failed job.
2. If the cause is temporary (the network, the registry or GitHub), run the failed jobs again ("Re-run failed jobs").
3. If GitHub refused the tag (the error has ``without `workflows` permission``), see [GitHub refuses the tag](#github-refuses-the-tag).
4. If the cause is in the workflow of the project or in owpac/actions, see [Correct a release that fails the start test](#correct-a-release-that-fails-the-start-test).
5. If the cause is in the files of the release commit, abandon the version (see below).

To abandon the version:

1. Open a pull request that writes the version of the last release tag in `VERSION`. Before the first release, write `0.0.0`.
2. Merge this pull request. Its push releases nothing: the version of `VERSION` already has its tag.
3. Merge the correction to `main`. `release-pr.yml` opens a new release pull request, with the same version number.
4. Merge the new release pull request. The job `promote` replaces the image `<version>` of the abandoned release, and gives a warning.

### GitHub refuses the tag

The job `publish` of `release-docker.yml` (or the job `release` of `release-files.yml`) stops at the push of the tag, with this error:

```text
! [remote rejected] <version> -> <version> (refusing to allow a GitHub App to create or update workflow `.github/workflows/release.yml` without `workflows` permission)
```

GitHub compares the workflow files of a new tag with the workflow files of `main`. If they are different, GitHub refuses the tag of a GitHub App with no permission Workflows. `GITHUB_TOKEN` cannot have this permission. The API of the tags and of the releases gives the same refusal (test of 2026-12-04). Thus GitHub refuses the tag of `GITHUB_TOKEN` if a commit on `main` after the release commit changes a workflow file. For example:

- a pull request of Dependabot for the actions, merged during the release
- a correction of the release workflow of the project, or a new pin of owpac/actions (see [Correct a release that fails the start test](#correct-a-release-that-fails-the-start-test))

To prevent this error, give the input `release-app-client-id` and the secret `RELEASE_APP_PRIVATE_KEY` to the release workflow (see [Call the workflows](#call-the-workflows)). The App must have the permission Workflows (read and write). Then the job pushes the tag with a token of the App. If the App does not have this permission, the step `actions/create-github-app-token` stops the job. In this case, add the permission to the App. Then accept the permission in each installation of the App.

To complete a release after this error:

1. Push the tag on the release commit. The error in the log gives the command: `git push origin <release commit>:refs/tags/<version>`. Use SSH, or a token with the scope `workflow`.
2. Run the failed jobs again ("Re-run failed jobs"). The job keeps the tag, then publishes the release.

### The tag exists, with no GitHub release

The job `publish` pushed the tag, then the creation of the GitHub release failed. Do not delete the tag: complete the release.

1. Read the log of the job `publish`.
2. Run the failed jobs again, or push a correction to `main`. The run keeps the tag and the image, then publishes the release.

### The tag exists, with a draft GitHub release

The job `publish` of `release-docker.yml` or the job `release` of `release-files.yml` created the draft release, then the publication failed. With `release-files.yml`, the upload of the files can also fail. The users do not see a draft release. Do not delete the tag or the draft.

1. Read the log of the failed job.
2. Run the failed jobs again, or push a correction to `main`. The run keeps the tag and the draft, uploads the files again (only for a release with files), then publishes the release.

The draft keeps the notes of the run that created it: the new run does not write them again.

With `release-files.yml`, the candidate stays until the release is published. Do not change an input of the key in the correction: the run then finds no candidate.

### A release of files with no candidate

The job `release` of `release-files.yml` found no candidate for the key of the release commit. Its log gives the name of the candidate. Possible causes:

- A person merged the release pull request during a build, or after a build that failed.
- A person merged the release pull request after a push to `main`, before `release-pr.yml` updated it. `release-merge.yml` merges only a pull request on the head of `main`.
- A person deleted the candidate.
- A commit changed `files`, `checksums-file`, `build-action`, the names of `builds` or a file of the key after the build of the candidate.

The release never builds the files. Abandon the version (see [The version has no tag](#the-version-has-no-tag)): the new release pull request builds a new candidate.

### The GitHub release exists, and the job latest failed

`latest` still points to the previous release. A new push to `main` releases nothing, because the GitHub release exists.

1. Run the job `latest` again ("Re-run failed jobs").

## Correct a release that fails the start test

A release runs the start test only if the jobs `build` and `merge` make the image. These jobs make the image for the first release of the package, if no candidate has the key of the release, or after an error of the copy.

A run of a push to `main` uses the workflow and the inputs of the pushed commit. But it builds the files of the release commit: the commit that wrote `VERSION`. A new run of the failed jobs keeps the workflow of its run: it does not get a correction.

1. Read the log of the job `build`.
2. If the cause is in the workflow of the project (for example, a variable of `container-environment`), merge the correction to `main`. Its push starts the release of the release commit again, with the corrected workflow.
3. If the cause is in owpac/actions, update the pin of the project to a release with the correction. Merge this change to `main`. Its push uses the scripts of the new pin.
4. If the cause is in the files of the image (the code or the `Dockerfile`), the release commit cannot pass the test. Abandon the version: see [The version has no tag](#the-version-has-no-tag).

In steps 2 and 3, the change of a workflow file comes after the release commit. With no `release-app-client-id`, GitHub thus refuses the tag: see [GitHub refuses the tag](#github-refuses-the-tag).

## Switch the runners when GitHub refuses the jobs

GitHub refuses the jobs of the private repositories when the billing of the account blocks them, for example when the account reaches its spending limit. GitHub does not start these jobs: they fail with the annotation "The job was not started because recent account payments have failed or your spending limit needs to be increased". GitHub does not block the public repositories. During a block, GitHub started the jobs on the runners of Ubicloud (test of 2026-11-29).

GitHub gives other texts for a billing block of other accounts: "your account is locked due to a billing issue" and "an Actions budget is preventing further use" (GitHub discussions and issues, 2026). `runner-switch.yml` reads the 3 texts. Only the first text was tested with Ubicloud.

`runner-switch.yml` counts a job as refused only if GitHub did not start it: the job has no runner and no step. Also, an annotation of the job must contain one of the 3 texts. A step can write the same text in an annotation (`::error::`), also in a pull request of a fork. This annotation does not start the switch. If GitHub did not start a job for another reason ("The job was not started because ..."), `runner-switch.yml` gives a warning with the text, and no switch.

[`runner-switch.yml`](.github/workflows/runner-switch.yml) moves the Linux jobs of a project to the runners of Ubicloud during the block, then back to the runners of GitHub:

1. GitHub refuses the Linux jobs of a run, and the run fails. `runner-switch.yml` writes the repository variables `RUNNER_X64` and `RUNNER_ARM64`, then runs the refused jobs again. The new attempt runs on Ubicloud. See [The limits of the switch](#the-limits-of-the-switch) for the jobs that failed for another reason.
2. While the variables exist, each other run of the project starts a probe: a job on a runner of GitHub. During the block, GitHub refuses the probe. The probe costs nothing, and the run stays in success.
3. When GitHub starts the probe, `runner-switch.yml` deletes the 2 variables. The next runs go back to the runners of GitHub. Each probe that GitHub starts costs 1 minute of GitHub. Runs that end at the same time can start more than one probe.

The run of the probe is attached to the last commit of `main`, but its checks are not in the state of the commit: a refused probe gives no red X. The checks of the events `workflow_run`, `workflow_dispatch` and `repository_dispatch` are not in this state (test of 2026-11-29).

A project with no workflow `runner-switch.yml` does not change: its jobs use the runners of GitHub.

### Prepare the switch

1. Make an account and a project on Ubicloud. In the project, disable the premium runners: they are enabled by default, and they cost more.
2. Install the GitHub App of Ubicloud on the repository.
3. In the settings of the GitHub App of the releases, add the repository permission Variables (read and write). Then accept the new permission in the installation of the App.
4. Change `runs-on` of each Linux job of the project, also in a matrix:
   - x64: `${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}`
   - arm64: `${{ vars.RUNNER_ARM64 || 'ubuntu-24.04-arm' }}`
5. Give the same values to the inputs `runner-x64` and `runner-arm64` of the release workflows (see [Call the workflows](#call-the-workflows)).
6. Add the workflow `.github/workflows/runner-switch.yml` to the project:

```yaml
name: runner-switch

on:
  workflow_run:
    workflows: [CI, release, release-pr, release-merge]
    types: [completed]
  workflow_dispatch:
    inputs:
      runners:
        description: switch moves the Linux jobs to the runners of the switch, github moves them back to GitHub.
        type: choice
        options: [switch, github]

permissions:
  contents: read

jobs:
  runner-switch:
    uses: owpac/actions/.github/workflows/runner-switch.yml@<commit of the tag> # <version>
    permissions:
      actions: write
      checks: read
      contents: read
    with:
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runners: ${{ inputs.runners }}
    secrets:
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

- `workflows` gives the names of the workflows of the project that have Linux jobs. Do not add `runner-switch`.
- GitHub reads the event `workflow_run` only in the workflow file of the default branch.
- The workflow has no `schedule`: the probe runs only after a run of the project. With no run of the project, the variables stay, and they cost nothing.

### Inputs, secret and permissions of runner-switch.yml

| Input or secret | Default | Use |
|-----------------|---------|-----|
| `release-app-client-id` | required | The client ID of the GitHub App, with the permission Variables (read and write). |
| `runners` | empty | For a manual run: `switch` writes the variables, `github` deletes them. Give `${{ inputs.runners }}`: the input is empty for the other events. |
| `runner-x64` | `ubicloud-standard-2` | The value of `RUNNER_X64` during the switch, and the runner of the jobs of `runner-switch.yml`. |
| `runner-arm64` | `ubicloud-standard-2-arm` | The value of `RUNNER_ARM64` during the switch. |
| secret `RELEASE_APP_PRIVATE_KEY` | required | A private key of the GitHub App. |

The calling job needs these permissions:

- `actions: write`: read the jobs of a run, and run the jobs again.
- `checks: read`: read the annotations of the jobs.
- `contents: read`: load the scripts.

The token of the GitHub App writes the variables, because `GITHUB_TOKEN` cannot write them.

After a run of Dependabot, the run of `runner-switch.yml` (event `workflow_run`) gets the secrets of Actions, not the secrets of Dependabot (test of 2026-12-02). Its `GITHUB_TOKEN` has the permissions of the calling job. Thus the jobs `switch` and `return` can make the token of the App, with no secret of Dependabot.

### Switch the runners by hand

- `gh workflow run runner-switch -f runners=switch` moves the Linux jobs to the runners of the switch. The probe moves them back when GitHub starts its runners.
- `gh workflow run runner-switch -f runners=github` moves the Linux jobs back to GitHub. If GitHub still refuses them, the next failed run moves them again.

To stop the switch, remove the workflow `runner-switch.yml` of the project, then delete the variables `RUNNER_X64` and `RUNNER_ARM64`.

### The limits of the switch

- The first run that GitHub refuses fails, and GitHub sends an e-mail. The new attempt of its refused jobs runs on Ubicloud.
- The API of GitHub runs only one job (and its dependent jobs) again for each attempt. A second call gives HTTP 403 "The workflow run containing this job is already running" (test of 2026-12-03). Thus:
  - If the run has no job that failed for another reason, `runner-switch.yml` runs the failed and the cancelled jobs again.
  - If the run has jobs that failed for another reason, 1 refused Linux job and no cancelled job, only the refused job and its dependent jobs run again.
  - If the run has jobs that failed for another reason, and 2 refused Linux jobs or more or cancelled jobs, all the failed and cancelled jobs run again, with a warning. The rerun of one job does not run the cancelled jobs again, for example the jobs of a matrix that `fail-fast` cancelled after a refusal.
- Only the first attempt of a run runs again. If GitHub refuses a job again, for example a job that does not read the variables, the job stays failed.
- The jobs on other runners of GitHub, for example macOS, stay on GitHub: the switch does not move them.
- If GitHub also refuses the runners of the switch, the job `switch` fails with an error.
- Each run of the project gives a run of `runner-switch.yml` in the Actions tab. With no variables and no refused job, all its jobs are skipped.

## Install apt packages

The action [`apt-install`](apt-install/action.yml) installs apt packages with a cache, a time limit and new attempts for each download. It corrects 2 incidents in the jobs of a project:

- 2026-11-30: `apt-get update` stayed blocked for more than 7 minutes, two times. The time limit of apt for each connection (30 s) operated, but apt stayed blocked after it.
- 2026-12-04: `apt-get update` took 1 s, but the download of the packages (73 MB) ran at approximately 50 kB/s, two times, until the limit of the job. At the same time, another job of the same run downloaded the same files from the same mirror in 1 s.

A time limit and new attempts stop a blocked download. They do not correct a slow network path: only the cache does. The method:

1. `apt-get update` runs under `timeout`. After an error or the time limit, a new attempt starts. The option `APT::Update::Error-Mode=any` gives an error for a list that does not download: without it, apt gives a warning and the exit code 0. After the last attempt, the action continues with the lists that the runner has, like apt with no option: the source with the error can be a source that the packages do not need.
2. `apt-get install --print-uris` gives the files that the packages need. Their names, sizes and hashes give the key of the cache: a new version of a package gives a new key.
3. `actions/cache` restores the files of the key, or else the files of the last key of the same system. The action gives `SEGMENT_DOWNLOAD_TIMEOUT_MINS=2` to `actions/cache`: its documentation says that a blocked part of the restore then stops after 2 minutes. If the restore fails, the action downloads all the files.
4. `apt-get install --download-only` downloads only the files that are not in the cache, or that have another size or hash, with the same time limit and attempts. A new attempt continues the partial downloads. If all the attempts fail, the action fails.
5. `apt-get install --no-download --no-install-recommends` installs the packages from the files. If a file is missing, the command fails: it does not download it.
6. If the cache did not have the key, `actions/cache` saves the files of the packages.

There is a pause of 5 s, then 10 s, between the attempts. If another apt process holds the lock of dpkg, the action waits for it, 60 s at most, before the downloads and before the installation. `apt-get update` does not wait for the lock of the lists: the pauses give approximately 15 s to the other process. After this time, the action continues with the lists that the runner has.

The cache of GitHub is a different service from the mirrors of Ubuntu. A pull request reads the caches of its branch and of the default branch. Thus the first run on `main` after a new version of a package saves the cache for the pull requests.

The cache does not correct these cases:

- The first run of a new key downloads all the files from the mirror. On a slow network path, this run fails at the limit of the step.
- Each system has its own key: Ubuntu 24.04 and Ubuntu 26.04, x64 and arm64. A job that moves to another runner, for example with [`runner-switch.yml`](#switch-the-runners-when-github-refuses-the-jobs), can start with an empty cache.
- Other steps that download apt packages do not use the cache. For example, `playwright install --with-deps` runs `apt-get update` and `apt-get install` itself. To put these packages in the cache, give them to `packages`, then remove `--with-deps`.

The step of a project:

```yaml
jobs:
  test:
    runs-on: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
    timeout-minutes: 10
    steps:
      - name: Install packages
        uses: owpac/actions/apt-install@<commit of the tag> # <version>
        timeout-minutes: 6
        with:
          packages: libvips42 ffmpeg
```

- Pin the commit of a release tag, as for the workflows (see [Pin a release of owpac/actions](#pin-a-release-of-owpacactions)).
- Give `timeout-minutes` to the step. The action has no time limit for all its attempts, and a step of a composite action cannot have `timeout-minutes`. With the default inputs, the 3 attempts of a command take 4 minutes at most: 3 times 70 s (60 s, then KILL 10 s later), and 15 s of pause. The worst case is approximately 11 minutes: 4 minutes for the lists, 2 minutes for the restore of the cache, 1 minute for the lock of dpkg, and 4 minutes for the files. The step limit is the stop loss: a shorter limit stops the action sooner, also during its attempts.
- Give `timeout-minutes` to the other slow steps, for example `ruby/setup-ruby` and the installation of a browser. `playwright install --with-deps` also runs `apt-get update` and downloads packages, with no cache and no new attempt.
- Give `timeout-minutes` to each job, approximately 2 to 3 times its longest normal duration. The default value of GitHub is 360 minutes.
- The job needs no permission for the cache.

| Input | Default | Use |
|-------|---------|-----|
| `packages` | required | The apt packages, separated by spaces or new lines. |
| `attempts` | `3` | The maximum number of attempts of each download: the lists, then the files of the packages. |
| `attempt-timeout-seconds` | `60` | The time limit of each attempt, in seconds. |

| Output | Use |
|--------|-----|
| `cache-hit` | `true` if the cache had the key of the files of the packages. |
| `downloaded-files` | The number of files that apt downloaded from the mirror: `0` with a full cache. |

The runner must have apt, root or `sudo` with no password, and Ruby 3.2 or later: the Ubuntu runners of GitHub and of Ubicloud have them. The action uses the Ruby of the image of the runner: put the step before or after `ruby/setup-ruby`. A job in a container (`container:`) must have Ruby in its image. The action keeps the files in `/var/cache/apt-install`.

## Fix the security advisories of the gems

bundler-audit compares the gems of `Gemfile.lock` with [ruby-advisory-db](https://github.com/rubysec/ruby-advisory-db). GitHub imports this database into its advisory database with a delay. During this delay, Dependabot opens no pull request. But the check bundler-audit of the project fails in each pull request, also in a pull request that changes no gem.

[`bundler-audit-fix.yml`](.github/workflows/bundler-audit-fix.yml) opens the pull request of the fix each day:

1. The job `audit` runs bundler-audit on `Gemfile.lock` of the default branch, with the last ruby-advisory-db and the ignore file of the project.
2. For the gems with an advisory, the job runs `bundle lock --update <gems> --conservative`: first with `--patch --strict`, then with `--minor --strict`, then with no level. After each level, it runs bundler-audit again. The next level updates only the gems that still have an advisory. Thus each gem gets the update of the lowest level that removes its advisories: the last version of this level.
3. The job `pull-request` writes the branch `bundler-audit-fix` again from the audited commit, with the new `Gemfile.lock`. It opens or updates the pull request, for example `fix(deps): update puma from 8.1.2 to 8.2.1 for 5 security advisories`. Then it enables the auto-merge (squash).
4. GitHub merges the pull request after the required checks of the ruleset.

- If the branch is already the audited commit with the same `Gemfile.lock`, the job does not push: the checks do not start again. After a new commit on the default branch, the job writes the branch again.
- If the default branch has no advisory, the job closes the pull request and deletes its branch. If a person changed the branch, the job keeps it.
- If an update removes no advisory, the job opens no pull request. It closes the pull request of an older commit.
- If a person adds a commit to the branch `bundler-audit-fix`, the job does not push, to keep this commit. The run fails: merge or close the pull request yourself, then delete the branch. Do not update the branch with the button of GitHub: the button adds a commit of a person. The next run writes the branch again from the default branch.
- If the pull request is open for more than 3 days, the run fails. For example, a check fails with the new version. Read the checks of the pull request, then merge or close it yourself.
- The job `audit` runs bundler-audit, Bundler and the `Gemfile` with no token of the App. The job `pull-request` reads the changed versions from the 2 `Gemfile.lock` files: the file of the audited commit and the file of the job `audit`. It refuses other sources, other dependencies, other git revisions, an older version (also on one platform) or a new gem. It uses `result.json` of the job `audit` only for the state and the text of the pull request.

### Prepare the project for the fixes

1. Use the GitHub App of the releases (see [Prepare the project](#prepare-the-project)). The workflow needs the permissions Contents (read and write) and Pull requests (read and write). A pull request of `GITHUB_TOKEN` starts no check.
2. Add the gem `bundler-audit` to the `Gemfile`. The workflow installs the version of `Gemfile.lock`.
3. Give the Ruby of the project, 3.2 or later, in `.ruby-version`, `.tool-versions` or `mise.toml`. `bundle lock` resolves the gems for this Ruby.
4. In the settings of the repository, enable Allow auto-merge and the squash merge.
5. In the ruleset of the default branch, require the checks that test a fix: the check that runs bundler-audit (for example `scan_ruby`) and the tests. With `release-docker.yml`, also require `release / result` (see [Call the workflows](#call-the-workflows)). `release-files.yml` has no job `result`. Without a required check, the workflow does not merge the pull request: GitHub can merge it before the checks start. The workflow reads the rulesets, not the rules of the classic branch protection.

Keep bundler-audit in a required check: then no gem with a known advisory goes into the default branch. A new advisory blocks the other pull requests until the next run of the workflow and the merge of its pull request. To fix it sooner, start the workflow by hand: `gh workflow run bundler-audit-fix`.

### Call bundler-audit-fix.yml

`.github/workflows/bundler-audit-fix.yml` of the project:

```yaml
name: bundler-audit-fix

on:
  schedule:
    - cron: "37 5 * * *"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  bundler-audit-fix:
    uses: owpac/actions/.github/workflows/bundler-audit-fix.yml@<commit of the tag> # <version>
    with:
      release-app-client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
      runner-x64: ${{ vars.RUNNER_X64 || 'ubuntu-24.04' }}
    secrets:
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

| Input or secret | Default | Use |
|-----------------|---------|-----|
| `release-app-client-id` | required | The client ID of the GitHub App. |
| `audit-config` | `config/bundler-audit.yml` | The ignore file of bundler-audit: the file of the check bundler-audit of the project. A missing file ignores no advisory. |
| `runner-x64` | `ubuntu-24.04` | The runner of the jobs. |
| secret `RELEASE_APP_PRIVATE_KEY` | required | A private key of the GitHub App. |

The calling job needs `contents: read`: the token of the App does the work. Do not add a block `concurrency` with the group `bundler-audit-fix` to the workflow of the project.

### When an advisory stays

The run fails in these cases. The summary of the run and the pull request give the advisories that stay.

- No version of the gem removes the advisory.
- The `Gemfile` blocks the version that removes the advisory, for example `gem "rack", "~> 2.2"`.
- The fix needs a newer version of a shared dependency: `--conservative` keeps the shared dependencies.
- A source of `Gemfile.lock` uses `http://` or `git://`.

Then do one of these changes in a pull request:

- Change the `Gemfile`, then run `bundle update <gem>`.
- Add the advisory to the ignore file, with the reason in a comment. bundler-audit then ignores it, also in the check of the project.

Each daily run fails until this change. GitHub sends the notification of a failed scheduled run to the person who last changed the cron of the workflow.

### The limits of the fixes

- The workflow updates only `Gemfile.lock` at the root of the repository.
- The workflow gives no credentials to `bundle lock`: a gem from a private source stops the job `audit`.
- If the fix adds a new gem, for example a new dependency of the updated gem, the job `pull-request` refuses it. Update the gem by hand: `bundle update <gem> --conservative`.
- If the project uses a Ruby that the ruby/setup-ruby of owpac/actions does not know, the job `audit` fails. A newer release of owpac/actions gives a newer ruby/setup-ruby.

## Merge the security updates of Dependabot

[`dependabot-merge.yml`](.github/workflows/dependabot-merge.yml) enables the auto-merge of the pull requests of Dependabot that fix security advisories:

1. `dependabot/fetch-metadata` reads the updated dependencies of the pull request. It refuses a first commit of another author. The workflow also refuses a pull request with more than one commit: `dependabot/fetch-metadata` examines only the first commit. In these cases, the workflow removes the auto-merge of an earlier run, and fails.
2. For each dependency, the workflow reads the global advisory database of GitHub (`GET /advisories`): the advisories of the old version, and the advisories of the new version. The dependency fixes an advisory if an advisory affects the old version and not the new version.
3. If each dependency fixes an advisory with an update type of the input `security-update-types`, the workflow enables the auto-merge (squash). If not, it removes an auto-merge that an earlier run enabled. It keeps an auto-merge that a person enabled.

- By default, a security update to a new major version waits for a person. A new major version can change behaviors that the tests do not examine, and the next release then deploys it with no person. To merge these updates, add `version-update:semver-major` to `security-update-types`.
- A group of Dependabot gets the auto-merge only if each dependency of the group fixes an advisory. The input `update-types` adds other updates, for example `version-update:semver-patch`.
- In doubt, the dependency fixes no advisory: no version in the metadata, or an ecosystem that the workflow does not know. The workflow knows the ecosystems `bundler`, `cargo`, `github_actions`, `npm_and_yarn`, `pip` and `uv`. If the API gives an error, the run fails: start it again.
- Only the last run of a pull request continues: a new commit cancels the older run.
- Do not update the branch of a pull request of Dependabot with the button of GitHub: the pull request then has 2 commits, and the workflow refuses it. Comment `@dependabot rebase` on the pull request.
- The repository needs the settings of [Prepare the project for the fixes](#prepare-the-project-for-the-fixes): Allow auto-merge, and the required checks in a ruleset.

`.github/workflows/dependabot-merge.yml` of the project:

```yaml
name: dependabot-merge

on:
  pull_request:

permissions:
  contents: read

jobs:
  dependabot-merge:
    uses: owpac/actions/.github/workflows/dependabot-merge.yml@<commit of the tag> # <version>
    permissions:
      contents: write
      pull-requests: write
```

| Input | Default | Use |
|-------|---------|-----|
| `security-update-types` | `version-update:semver-patch` and `version-update:semver-minor` | The security updates to merge, one update type on each line: `version-update:semver-patch`, `version-update:semver-minor` or `version-update:semver-major`. |
| `update-types` | empty | The other updates to merge, one update type on each line, with the same values. Empty: only the security updates. |
| `runner-x64` | `ubuntu-24.04` | The runner of the job. |

- A run of Dependabot gets only the secrets of Dependabot, not the secrets of Actions. Thus the workflow uses `GITHUB_TOKEN`, with the permissions of the calling job.
- A merge of `GITHUB_TOKEN` starts no workflow on the push to the default branch. The next daily run of `release-pr.yml` updates the release pull request.
- The workflow does no checkout of the pull request: no code of the pull request runs.

## The compatibility of the inputs

The projects pin a commit of owpac/actions. Thus a project gets a change only when it updates its pin. Obey these rules for each change of an input:

1. Give a default value to each new input. The default value must keep the old behavior.
2. Do not remove or rename an input, and do not change the effect of its default value, with no breaking change.
3. For a breaking change, write a commit with `!`, for example `feat!: rename the input name`. Its body tells the change for the projects.

The changelog shows the breaking changes with **Breaking:**. Before a project updates its pin over a breaking change, change its workflows.

## Development

Run the checks of the CI locally:

```sh
# The tests, with the Ruby of the runners (3.2). The image has no git-cliff: the test of the
# template release/cliff.toml is skipped.
docker run --rm -v "$PWD:/w:ro" -w /w/release ruby:3.2 ruby -Iscripts -Itest -e 'Dir.glob("test/*_test.rb").sort.each { |file| require File.expand_path(file) }'
docker run --rm -v "$PWD:/w:ro" -w /w/runner ruby:3.2 ruby -e 'Dir.glob("test/*_test.rb").sort.each { |file| require File.expand_path(file) }'
docker run --rm -v "$PWD:/w:ro" -w /w/apt-install ruby:3.2 ruby -e 'Dir.glob("test/*_test.rb").sort.each { |file| require File.expand_path(file) }'
docker run --rm -v "$PWD:/w:ro" -w /w/dependency ruby:3.2 ruby -e 'Dir.glob("test/*_test.rb").sort.each { |file| require File.expand_path(file) }'
# The test of the template, with the git-cliff of mise.toml.
(cd release && mise exec -- ruby -Iscripts -Itest test/cliff_render_test.rb)
# The lint of the scripts, with the Ruby of mise.toml.
bundle exec rubocop
# The lint of the workflows, with the image of test.yml.
docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.12
```

The workflow [`test.yml`](.github/workflows/test.yml) runs these checks for each pull request. It also calls `release-docker.yml` with a minimal image ([`release/test/fixtures/docker`](release/test/fixtures/docker)): one time with PostgreSQL, one time with SQLite, with `check-only`. It calls `release-files.yml` with a minimal build action ([`release/test/fixtures/files`](release/test/fixtures/files)), with `check-only`: one time on an x64 runner and an arm64 runner, one time with the default build. It runs `apt-install` on Ubuntu 24.04 and on `ubuntu-latest`, two times on each: one time with 2 small packages, one time with a source that never answers. The second time, `apt-get update` must stop after its attempts, and the action must continue with the lists of the first time. Then a new runner of each image installs the 2 packages from the cache, with no download. It runs the job `audit` of `bundler-audit-fix.yml` with Ruby 3.2 and Ruby 4.0 on a project with rack 3.0.0, which the job makes: a `Gemfile.lock` with advisories in this public repository gives alerts of Dependabot.

owpac/actions releases itself with its own workflows: `self-release-pr.yml` and `self-release-merge.yml` call `release-pr.yml` and `release-merge.yml`. `self-release.yml` tags the release commit and publishes a GitHub release, with no image.

To update git-cliff, change `VERSION` and `ARCHIVES` in [`install_git_cliff.rb`](release/scripts/install_git_cliff.rb). The file `.sha512` of each archive of the GitHub release of git-cliff gives its SHA-512. Dependabot updates the actions, the gems and the test image: [`.github/dependabot.yml`](.github/dependabot.yml) gives the versions that it does not update.

## License

[MIT](LICENSE)
