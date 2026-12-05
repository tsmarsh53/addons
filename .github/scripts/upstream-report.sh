#!/usr/bin/env bash
# Prints a Markdown report of app versions that differ between two git refs.
# Usage: upstream-report.sh <base-ref> <head-ref> <commit-count>
set -euo pipefail

base=${1:?base ref}
head=${2:?head ref}
count=${3:?commit count}

configs() {
  git ls-tree -r --name-only "$1" | grep -E '^[^/]+/config.yaml$' || true
}

version() {
  local v
  v=$(git show "$1:$2" 2>/dev/null | yq '.version' 2>/dev/null || true)
  # yq prints "null" for a missing file or key; treat that as absent.
  [ "$v" = "null" ] && v=""
  echo "$v"
}

echo "Merges **${count}** upstream commits from home-assistant/apps."
echo
echo "| App | Now | After merge |"
echo "| --- | --- | --- |"
for f in $(configs "$head"); do
  new=$(version "$head" "$f")
  old=$(version "$base" "$f")
  if [ -z "$old" ]; then
    echo "| ${f%/config.yaml} | — | **new** ${new} |"
  elif [ "$old" != "$new" ]; then
    marker=""
    [ "${old%%.*}" != "${new%%.*}" ] && marker=" ⚠️ major"
    echo "| ${f%/config.yaml} | ${old} | ${new}${marker} |"
  fi
done
for f in $(configs "$base"); do
  if ! git cat-file -e "$head:$f" 2>/dev/null; then
    echo "| ${f%/config.yaml} | $(version "$base" "$f") | **removed** |"
  fi
done
echo
echo "⚠️ major = the first version number changed, which can mean breaking"
echo "changes. Read that app's CHANGELOG.md before merging."
