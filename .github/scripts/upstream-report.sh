#!/usr/bin/env bash
# Prints a Markdown report of app versions that differ between two git refs,
# ranked riskiest first, with likely breaking changes and each app's new
# changelog notes.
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
noise_re='^\s*[-*] +(fix|bump|update)|renovate|advanced flag|undocumented|renaming from add-on|docs\.md'
# Signals that usually mean you must act; they weigh triple when ranking.
strong_re='breaking|deprecat|migrat|backup|watchdog|manual|option|renam|requires'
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

declare -A row breaking notes
order="" arch_apps=""

# Risk: 2 = high, 1 = check, 0 = low. Sort key puts high risk and apps with
# more breaking-change notes first, then alphabetical.
add_ranked() { # app risk hit_count
  local label
  case $2 in 2) label="🔴 High" ;; 1) label="🟠 Check" ;; *) label="🟢 Low" ;; esac
  row[$1]="${row[$1]/@RISK@/$label}"
  order+="$((9 - $2)) $(printf '%03d' $((999 - $3))) $1"$'\n'
}

for f in $(configs "$head"); do
  app=${f%/config.yaml}
  new=$(version "$head" "$f")
  old=$(version "$base" "$f")
  major=0
  if [ -z "$old" ]; then
    row[$app]="| @RISK@ | ${app} | — | **new** ${new} |"
  elif [ "$old" != "$new" ]; then
    marker=""
    if [ "${old%%.*}" != "${new%%.*}" ]; then
      major=1 marker=" ⚠️ major"
    fi
    row[$app]="| @RISK@ | ${app} | ${old} | ${new}${marker} |"
  else
    continue
  fi

  log=$(new_notes "$app")
  hits="" n=0 strong=0
  if [ -n "$log" ]; then
    # List items and quote blocks (upstream puts big warnings in "> ...").
    bullets=$(grep -E '^\s*([-*]|>)' <<<"$log" || true)
    if grep -qiE "$arch_re" <<<"$bullets"; then
      arch_apps+="${arch_apps:+, }${app}"
    fi
    hits=$(grep -iE "$breaking_re" <<<"$bullets" | grep -viE "$noise_re" \
      | grep -viE "$arch_re" | awk '!seen[$0]++' || true)
    if [ -n "$hits" ]; then
      strong=$(grep -ciE "$strong_re" <<<"$hits" || true)
      weak=$(wc -l <<<"$hits")
      # Capped, so a long changelog full of small fixes can't outrank a
      # short one with a real migration in it.
      n=$((3 * (strong < 4 ? strong : 4) + (weak < 4 ? weak : 4)))
    fi
    [ -n "$hits" ] && breaking[$app]="$(head -5 <<<"$hits")"

    total=$(wc -l <<<"$log")
    # Demote changelog headings so they don't compete with the report's own.
    body=$(head -n "$max_notes_lines" <<<"$log" \
      | sed -E 's/^#{1,6} +(.*)$/**\1**/')
    if [ "$total" -gt "$max_notes_lines" ]; then
      body+=$'\n\n'"_…$((total - max_notes_lines)) more lines in"
      body+=" \`${app}/CHANGELOG.md\`._"
    fi
    notes[$app]="<details><summary><b>${app}</b> ${old:-new} → ${new}"
    notes[$app]+="</summary>"$'\n\n'"${body}"$'\n\n'"</details>"
  fi

  risk=0
  if [ -z "$old" ]; then
    risk=1
  elif { [ "$major" -eq 1 ] && [ "$n" -gt 0 ]; } || [ "$strong" -ge 2 ]; then
    risk=2
  elif [ "$major" -eq 1 ] || [ "$n" -gt 0 ]; then
    risk=1
  fi
  add_ranked "$app" "$risk" "$n"
done

for f in $(configs "$base"); do
  app=${f%/config.yaml}
  if ! git cat-file -e "$head:$f" 2>/dev/null; then
    row[$app]="| @RISK@ | ${app} | $(version "$base" "$f") | **removed** |"
    add_ranked "$app" 2 0
  fi
done

ranked=$(sort <<<"${order%$'\n'}" | awk '{print $3}')
table="" breaking_md="" notes_md=""
for app in $ranked; do
  table+="${row[$app]}"$'\n'
  [ -n "${breaking[$app]:-}" ] \
    && breaking_md+="**${app}**"$'\n'"${breaking[$app]}"$'\n\n'
  [ -n "${notes[$app]:-}" ] && notes_md+="${notes[$app]}"$'\n\n'
done

report="Merges **${count}** upstream commits from home-assistant/apps."$'\n\n'
report+="Riskiest first. 🔴 High = major version bump with breaking-change"
report+=" notes, several must-act notes (migration, deprecation, renamed"
report+=" options), or app removed. 🟠 Check = one of those signals, or a new"
report+=" app. 🟢 Low = neither."$'\n\n'
report+="| Risk | App | Now | After merge |"$'\n'
report+="| --- | --- | --- | --- |"$'\n'"${table}"
report+=$'\n'"⚠️ major = the first version number changed, which can mean"
report+=" breaking changes."$'\n'
if [ -n "$breaking_md" ] || [ -n "$arch_apps" ]; then
  report+=$'\n'"## Possible breaking changes"$'\n\n'
  report+="Changelog lines mentioning removals, migrations, renames or"
  report+=" deprecations. Read these before merging."$'\n\n'
  if [ -n "$arch_apps" ]; then
    report+="**Dropped 32-bit architectures (armhf, armv7, i386)**: "
    report+="${arch_apps}"$'\n\n'
  fi
  report+="${breaking_md}"
fi
if [ -n "$notes_md" ]; then
  report+=$'\n'"## Changelog notes"$'\n\n'"${notes_md}"
fi

if [ "${#report}" -gt "$max_body" ]; then
  report="${report:0:max_body}"
  # Never leave a changelog block open: drop a trailing partial block, or
  # trim back to the end of the last complete one.
  tail=${report##*</details>}
  case $tail in
    *"<details>"*) report="${report%<details>*}" ;;
    *) case $report in
         *"</details>"*) report="${report%</details>*}</details>" ;;
       esac ;;
  esac
  report+=$'\n\n'"_Report truncated to fit GitHub's limit."
  report+=" See each app's CHANGELOG.md for the rest._"
fi
printf '%s\n' "$report"
