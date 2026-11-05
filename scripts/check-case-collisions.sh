#!/usr/bin/env bash
# Fails when two package names, or two entries in one directory, differ only by case.
# APFS is case-insensitive, so `awake` and `Awake` overwrite each other in .build.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

fail=0

check_set() {
  label=$1
  shift
  lower_names=""
  orig_names=""
  for name in "$@"; do
    folded=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
    IFS='|' read -r -a lows <<< "${lower_names}|"
    IFS='|' read -r -a origs <<< "${orig_names}|"
    i=0
    while [ "$i" -lt "${#lows[@]}" ]; do
      if [ -n "${lows[$i]}" ] && [ "${lows[$i]}" = "$folded" ] && [ "${origs[$i]}" != "$name" ]; then
        echo "case collision ($label): ${origs[$i]} vs $name"
        fail=1
      fi
      i=$((i + 1))
    done
    if [ -z "$lower_names" ]; then
      lower_names=$folded
      orig_names=$name
    else
      lower_names="${lower_names}|${folded}"
      orig_names="${orig_names}|${name}"
    fi
  done
}

package_names=()
while IFS= read -r line; do
  case "$line" in
    *'name:'*)
      quoted=${line#*\"}
      quoted=${quoted%%\"*}
      if [ "$quoted" != "$line" ]; then
        package_names+=("$quoted")
      fi
      ;;
  esac
done < Package.swift

check_set "Package.swift name" "${package_names[@]}"

for tree in Sources Tests App; do
  [ -d "$tree" ] || continue
  while IFS= read -r dir; do
    children=()
    for child in "$dir"/* "$dir"/.[!.]*; do
      [ -e "$child" ] || continue
      children+=("$(basename "$child")")
    done
    if [ "${#children[@]}" -gt 0 ]; then
      check_set "$dir" "${children[@]}"
    fi
  done < <(find "$tree" -type d)
done

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "no case-only name collisions"
