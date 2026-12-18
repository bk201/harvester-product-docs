#!/usr/bin/env bash
#
# Build the docs locally from a git worktree.
#
# `make local` fails in a linked worktree because Antora 3.1 requires the
# local content source to have a .git directory, while a worktree has a
# .git file. This script generates a temporary playbook that points at the
# main repository and enables Antora's worktree support, so the current
# worktree's branch (including uncommitted changes) is built.
#
# Before building, it initializes missing submodules and runs `npm ci`
# when node_modules is missing or out of date.
#
# Usage: ./make-local-worktree.sh [--preview [PORT]]
#
#   --preview [PORT]  After building, serve build/site with http-server
#                     on PORT (default: 8080).

set -euo pipefail

usage() {
  sed -n '/^# Usage:/,/^$/{/^$/d; s/^# \{0,1\}//; p}' "$0"
}

preview=false
port=8080

while [ $# -gt 0 ]; do
  case "$1" in
    --preview)
      preview=true
      if [ $# -gt 1 ] && [[ "$2" =~ ^[0-9]+$ ]]; then
        port=$2
        shift
      fi
      ;;
    --preview=*)
      preview=true
      port=${1#--preview=}
      if ! [[ "$port" =~ ^[0-9]+$ ]]; then
        echo "error: invalid port: $port" >&2
        exit 1
      fi
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

root=$(git rev-parse --show-toplevel)
cd "$root"

# Initialize submodules that have never been checked out. Submodules that
# are checked out at a different commit ('+') are left alone, as that may
# be intentional.
prepare_submodules() {
  if git submodule status | grep -q '^-'; then
    echo "==> Initializing submodules"
    git submodule update --init
  fi
  if git submodule status | grep -q '^+'; then
    echo "warning: some submodules differ from the recorded commit:" >&2
    git submodule status | grep '^+' >&2
    echo "         run 'git submodule update' if that is not intended" >&2
  fi
}

# Install npm dependencies when node_modules is missing or older than
# package-lock.json. npm records the installed tree in
# node_modules/.package-lock.json.
prepare_node_modules() {
  local installed=node_modules/.package-lock.json
  if [ ! -f "$installed" ]; then
    echo "==> Installing npm dependencies (node_modules missing)"
    npm ci
  elif [ package-lock.json -nt "$installed" ]; then
    echo "==> Installing npm dependencies (package-lock.json changed)"
    npm ci
  fi
}

prepare_submodules
prepare_node_modules

build() {
  # Not a linked worktree: the regular target works.
  if [ -d .git ]; then
    make local
    return
  fi

  local branch main playbook
  branch=$(git branch --show-current)
  if [ -z "$branch" ]; then
    echo "error: detached HEAD; check out a branch first" >&2
    return 1
  fi

  main=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")

  # The playbook must live in the repo root so its relative paths resolve.
  playbook="$root/playbook-worktree.tmp.yml"
  trap 'rm -f "$root/playbook-worktree.tmp.yml"' EXIT

  sed -e "s#- url: ./#- url: $main#" \
      -e "s#branches: HEAD#branches: $branch\n    worktrees: true#" \
      playbook-local.yml > "$playbook"

  if ! grep -q 'worktrees: true' "$playbook"; then
    echo "error: failed to rewrite playbook-local.yml; has its format changed?" >&2
    return 1
  fi

  mkdir -p tmp
  npx antora --version
  npx antora --stacktrace --log-format=pretty --log-level=info \
    "$playbook" 2>&1 | awk -f scripts/filter-non-en.awk | tee tmp/local-build.log

  rm -f "$playbook"
}

build

if [ "$preview" = true ]; then
  echo "Serving build/site at http://localhost:$port"
  exec npx http-server build/site -c-1 -p "$port"
fi
