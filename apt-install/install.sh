#!/usr/bin/env bash
# Installs the apt packages of the action apt-install. action.yml gives the method.
#
#   install.sh prepare: updates the lists of apt, then gives the key of the cache of the packages.
#   install.sh install: downloads the files that are not in the cache, then installs the packages.
#
# The steps give the inputs in the variables PACKAGES, ATTEMPTS and ATTEMPT_TIMEOUT_SECONDS. The
# 2 modes give their results in GITHUB_OUTPUT.
set -euo pipefail

# The folder of the downloaded files, and of the cache. apt keeps its partial downloads in
# partial/, and actions/cache keeps only the *.deb files.
archives=/var/cache/apt-install
# The files that the packages need, one line for each file: its name, its size and its hash (for
# example SHA256:<hex>).
required_files="${RUNNER_TEMP:-/tmp}/apt-install-required-files.txt"
output_file="${GITHUB_OUTPUT:-/dev/null}"
# Another apt process can hold the lock of dpkg, for example at the start of a runner: the commands
# that install wait for it, 60 s at most. apt-get update does not wait for the lock of the lists: a
# new attempt starts after a pause.
lock_option=(-o DPkg::Lock::Timeout=60)

# The packages: read splits the text at the spaces and at the new lines. read gives the exit code 1
# at the end of the text.
read -r -d '' -a package_names <<< "$PACKAGES" || true

check_inputs() {
  if [ "${#package_names[@]}" -eq 0 ]; then
    echo "::error::The input packages is empty: give one or more apt packages."
    exit 1
  fi
  for package in "${package_names[@]}"; do
    if [[ "$package" == -* ]]; then
      echo "::error::The input packages contains \"$package\": give only names of packages, not options."
      exit 1
    fi
  done
  if ! [[ "$ATTEMPTS" =~ ^[1-9][0-9]*$ ]]; then
    echo "::error::The input attempts must be a number more than 0, not \"$ATTEMPTS\"."
    exit 1
  fi
  if ! [[ "$ATTEMPT_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]]; then
    echo "::error::The input attempt-timeout-seconds must be a number more than 0, not \"$ATTEMPT_TIMEOUT_SECONDS\"."
    exit 1
  fi
}

# Runs a command as root. A job in a container can run as root, with no sudo.
as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Runs a download of apt under timeout, with new attempts and a pause of 5 s, then 10 s, between
# them. Gives the exit code 1 if all the attempts fail. timeout gives the exit code 124 when the time
# limit stops the command. It gives 137 when it must also send KILL, 10 s later, or when another
# process stops the command.
with_attempts() {
  local attempt status reason
  for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
    status=0
    as_root timeout --kill-after=10 "$ATTEMPT_TIMEOUT_SECONDS" "$@" || status=$?
    if [ "$status" -eq 0 ]; then
      return 0
    fi
    case "$status" in
      124) reason="did not complete in $ATTEMPT_TIMEOUT_SECONDS s" ;;
      137) reason="did not complete in $ATTEMPT_TIMEOUT_SECONDS s, or another process stopped it (exit code 137)" ;;
      *) reason="failed with the exit code $status" ;;
    esac
    echo "::warning::$1 $2 $reason (attempt $attempt of $ATTEMPTS)."
    if [ "$attempt" -lt "$ATTEMPTS" ]; then
      sleep $((attempt * 5))
    fi
  done
  return 1
}

# True if the file has the size and the hash of its line in the list of the required files.
file_matches() {
  local file="$1" size="$2" hash="$3" tool
  [ -f "$file" ] && [ "$(stat --format=%s "$file")" = "$size" ] || return 1
  case "${hash%%:*}" in
    SHA512) tool=sha512sum ;;
    SHA256) tool=sha256sum ;;
    SHA1) tool=sha1sum ;;
    MD5Sum) tool=md5sum ;;
    *) return 1 ;;
  esac
  [ "$("$tool" "$file" | cut -d ' ' -f 1)" = "${hash#*:}" ]
}

prepare_step() {
  check_inputs
  # actions/cache runs as the user of the runner: this user must be able to write the folder.
  as_root mkdir -p "$archives"
  as_root chown "$(id -u):$(id -g)" "$archives"

  # With Error-Mode=any, a list that does not download gives an error, and a new attempt starts.
  # After the last attempt, the action continues with the lists of the image or of the last
  # update, like apt with no option: the source with the error can be a source that the packages do
  # not need.
  if ! with_attempts apt-get update -o APT::Update::Error-Mode=any; then
    echo "::warning::apt-get update did not complete: the action continues with the lists that the runner has."
  fi

  # --print-uris gives the files that the packages need, except the files that are already in the
  # folder of the archives: an empty folder gives all the files. A package that does not exist
  # gives an error here, with no new attempt.
  local empty_archives
  empty_archives="$(mktemp -d)"
  as_root apt-get install --print-uris --quiet --quiet --no-install-recommends --yes \
    -o "Dir::Cache::Archives=$empty_archives/" "${package_names[@]}" |
    awk '{ print $2, $3, $4 }' | sort > "$required_files"
  rm -rf "$empty_archives"

  if [ ! -s "$required_files" ]; then
    echo "The packages are already installed: no download and no cache."
    echo "cache-key=" >> "$output_file"
    return 0
  fi
  # The key changes when a file changes, for example after a new version of a package.
  local system hash
  # shellcheck source=/dev/null
  system="$(. /etc/os-release && echo "$ID$VERSION_ID")-$(dpkg --print-architecture)"
  hash="$(sha256sum "$required_files" | cut -d ' ' -f 1)"
  echo "The packages need $(wc -l < "$required_files") files."
  {
    echo "cache-key=apt-install-$system-$hash"
    echo "cache-restore-key=apt-install-$system-"
  } >> "$output_file"
}

install_step() {
  check_inputs
  local -A required=()
  local name size hash file missing=0
  if [ -s "$required_files" ]; then
    # A file of the cache with another size or another hash is deleted: apt downloads it again.
    while read -r name size hash; do
      required["$name"]=1
      if ! file_matches "$archives/$name" "$size" "$hash"; then
        rm -f "$archives/$name"
        missing=$((missing + 1))
      fi
    done < "$required_files"
    echo "${#required[@]} files: $(( ${#required[@]} - missing )) in the cache, $missing to download."
  fi

  if [ "$missing" -gt 0 ]; then
    if ! with_attempts apt-get install "${lock_option[@]}" -o "Dir::Cache::Archives=$archives/" \
      --download-only --no-install-recommends --yes "${package_names[@]}"; then
      echo "::error::apt-get install --download-only did not complete after $ATTEMPTS attempts."
      exit 1
    fi
  fi
  # --no-download: apt installs only the files of the folder. It does not download a missing file
  # with no time limit.
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install "${lock_option[@]}" \
    -o "Dir::Cache::Archives=$archives/" --no-download --no-install-recommends --yes "${package_names[@]}"

  # The cache keeps only the files of these packages.
  for file in "$archives"/*.deb; do
    [ -e "$file" ] || continue
    name="$(basename "$file")"
    [ -n "${required[$name]:-}" ] || rm -f "$file"
  done
  echo "downloaded-files=$missing" >> "$output_file"
}

case "${1:-}" in
  prepare) prepare_step ;;
  install) install_step ;;
  *)
    echo "::error::Give the mode prepare or install, not \"${1:-}\"."
    exit 1
    ;;
esac
