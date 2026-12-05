#!/usr/bin/env bash
# Prints a Markdown report of app versions that differ between two git refs,
# with likely breaking changes up front and each app's new changelog notes.
# Usage: upstream-report.sh <base-ref> <head-ref> <commit-count>
set -euo pipefail

base=${1:?base ref}
head=${2:?head ref}
count=${3:?commit count}

# GitHub rejects PR bodies over 65,536 characters; stay well under.
max_body=${MAX_BODY:-60000}
max_notes_lines=${MAX_NOTES_LINES:-60}
breaking_re='break|remov|deprecat|migrat|drop|renam|no longer|requires'
# Bug fixes and bot housekeeping match the words above but aren't breaking.
noise_re='^\s*[-*] +(fix|bump|update)|renovate'
arch_re='(unsupported|armhf|armv7|i386).*architecture|architecture.*(armhf|armv7|i386)|support for .?armv7'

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

# Lines added to an app's CHANGELOG.md between base and head.
new_notes() {
  git diff "$base" "$head" -- "$1/CHANGELOG.md" \
    | grep -E '^\+' | grep -vE '^\+\+\+' | sed 's/^+//' | tr -d '\r' || true
}

table="" breaking="" notes="" arch_apps=""
for f in $(configs "$head"); do
  app=${f%/config.yaml}
  new=$(version "$head" "$f")
  old=$(version "$base" "$f")
  if [ -z "$old" ]; then
    table+="| ${app} | — | **new** ${new} |"$'\n'
  elif [ "$old" != "$new" ]; then
    marker=""
    [ "${old%%.*}" != "${new%%.*}" ] && marker=" ⚠️ major"
    table+="| ${app} | ${old} | ${new}${marker} |"$'\n'
  else
    continue
  fi

  log=$(new_notes "$app")
  [ -z "$log" ] && continue

  bullets=$(grep -E '^\s*[-*]' <<<"$log" || true)
  if grep -qiE "$arch_re" <<<"$bullets"; then
    arch_apps+="${arch_apps:+, }${app}"
  fi
  hits=$(grep -iE "$breaking_re" <<<"$bullets" | grep -viE "$noise_re" \
    | grep -viE "$arch_re" | awk '!seen[$0]++' | head -5 || true)
  if [ -n "$hits" ]; then
    breaking+="**${app}**"$'\n'"${hits}"$'\n\n'
  fi

  total=$(wc -l <<<"$log")
  # Demote changelog headings so they don't compete with the report's own.
  body=$(head -n "$max_notes_lines" <<<"$log" \
    | sed -E 's/^#{1,6} +(.*)$/**\1**/')
  if [ "$total" -gt "$max_notes_lines" ]; then
    body+=$'\n\n'"_…$((total - max_notes_lines)) more lines in"
    body+=" \`${app}/CHANGELOG.md\`._"
  fi
  notes+="<details><summary><b>${app}</b> ${old:-new} → ${new}</summary>"
  notes+=$'\n\n'"${body}"$'\n\n'"</details>"$'\n\n'
done

for f in $(configs "$base"); do
  if ! git cat-file -e "$head:$f" 2>/dev/null; then
    table+="| ${f%/config.yaml} | $(version "$base" "$f") | **removed** |"$'\n'
  fi
done

report="Merges **${count}** upstream commits from home-assistant/apps."$'\n\n'
report+="| App | Now | After merge |"$'\n'"| --- | --- | --- |"$'\n'"${table}"
report+=$'\n'"⚠️ major = the first version number changed, which can mean"
report+=" breaking changes."$'\n'
if [ -n "$breaking" ] || [ -n "$arch_apps" ]; then
  report+=$'\n'"## Possible breaking changes"$'\n\n'
  report+="Changelog lines mentioning removals, migrations, renames or"
  report+=" deprecations. Read these before merging."$'\n\n'
  if [ -n "$arch_apps" ]; then
    report+="**Dropped 32-bit architectures (armhf, armv7, i386)**: "
    report+="${arch_apps}"$'\n\n'
  fi
  report+="${breaking}"
fi
if [ -n "$notes" ]; then
  report+=$'\n'"## Changelog notes"$'\n\n'"${notes}"
fi

if [ "${#report}" -gt "$max_body" ]; then
  report="${report:0:max_body}"
  # Cut back to the last complete changelog block so no tag is left open.
  case $report in
    *"</details>"*) report="${report%</details>*}</details>" ;;
  esac
  report+=$'\n\n'"_Report truncated to fit GitHub's limit."
  report+=" See each app's CHANGELOG.md for the rest._"
fi
printf '%s\n' "$report"
