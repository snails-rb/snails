#!/bin/bash
# Generate form reader modules from the `attribute` declarations under
# app/forms.
#
# Why generate: spinel AOT cannot create a per-field reader from a runtime
# name, so the literal `def title = read_attribute(:title)` lines are expanded
# before the build. The form class is loaded first and the generated module is
# included after it; a reader the form defines itself wins.
#
# What it reads: app/forms/**/*.rb, parsed by the pinned spinel
# (`spinel --dump-ast`) through cli/gen-form-readers-ast.awk. A form class
# with no `attribute` declarations is ignored; a form must declare its
# attributes to load. A file with no form is ignored.
#
# Outputs:
#   gen/form_readers.rb   — reader modules and the include into each form
#   gen/form_readers.rbs  — the reader types from the attribute types
#
# Content-gated write: an identical result leaves the files untouched.
#
# Usage:
#   bash cli/gen-form-readers.sh [<app_root>]          regenerate (writes only on change)
#   bash cli/gen-form-readers.sh [<app_root>] --check  freshness check only
#   <app_root> omitted resolves through cli/app-root.sh.
#
# Exit: 0 = in sync · 1 = stale (--check) · 2 = structural error (usage,
#       unreadable form, non-literal attribute declaration, unknown type)
set -euo pipefail

GEN_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=app-root.sh
source "$GEN_SCRIPTS/app-root.sh"

die() {
  local code="$1"
  shift
  echo "[snails] $*" >&2
  exit "$code"
}

check=0
app_root=""
for arg in "$@"; do
  case "$arg" in
    --check)
      check=1
      ;;
    -h|--help)
      echo "usage: snails gen-form-readers [<app_root>] [--check]"
      exit 0
      ;;
    -*)
      die 2 "usage: snails gen-form-readers [<app_root>] [--check]"
      ;;
    *)
      if [[ -n $app_root ]]; then
        die 2 "usage: snails gen-form-readers [<app_root>] [--check]"
      fi
      app_root="$arg"
      ;;
  esac
done
if [[ -z $app_root ]]; then
  app_root="$(resolve_app_root '[snails]' '<app_root>')" || exit 2
else
  app_root="$(app_root_for "$app_root")"
fi
[[ -d $app_root ]] || die 2 "no such app root: $app_root — pass the app root (the directory with pins.toml)"
while [[ $app_root == */ && $app_root != / ]]; do
  app_root="${app_root%/}"
done

app_dir="$app_root/app"
forms_dir="$app_root/app/forms"
gen_dir="$app_root/gen"

# A minimal app has no forms directory and no generated file to keep fresh.
[[ -d $app_dir ]] || exit 0
[[ -d $forms_dir ]] || exit 0
if [[ ! -d $gen_dir ]]; then
  repair_arg="$(app_root_argument "$app_root")"
  sync_command="snails sync"
  [[ -n $repair_arg ]] && sync_command+=" $(shell_quote "$repair_arg")"
  die 2 "no gen/ directory: $gen_dir — run: $sync_command"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
facts_file="$tmp/form_facts"
: >"$facts_file"

form_files="$tmp/form_files"
find "$forms_dir" -type f -name '*.rb' | sort >"$form_files"
form_count="$(wc -l <"$form_files" | tr -d ' ')"

spinel_bin=""
ensure_toolchain() {
  if [[ -n $spinel_bin ]]; then
    return 0
  fi
  # shellcheck source=toolchain.sh
  source "$GEN_SCRIPTS/toolchain.sh"
  local pins
  pins="$(pins_discover "$app_root")"
  if [[ -z $pins ]]; then
    die 2 "no pins file above $app_root — the form parser runs the pinned spinel; add a pins.toml (snails new stamps one)"
  fi
  spinel_toolchain_ensure "$pins" ||
    die 2 "the pinned spinel toolchain is unavailable — fix the toolchain error above, then rerun"
  spinel_bin="$(spinel_toolchain_dir "$pins")/spinel"
}

parse_forms() {
  # A form's superclass may live in another file, so detection is two passes
  # over one set of dumps: edges from every file resolve the form set
  # (classes whose inheritance chain reaches Snails::Form), then the facts
  # pass reads attributes for classes in that set.
  local file dump index=0
  : >"$tmp/edges"
  : >"$tmp/dumps"
  while IFS= read -r file; do
    index=$((index + 1))
    dump="$tmp/dump.$index"
    "$spinel_bin" --dump-ast "$file" >"$dump" 2>"$tmp/dump.err" || {
      die 2 "$file: spinel could not parse it — $(head -n 1 "$tmp/dump.err")"
    }
    printf '%s\n' "$dump" >>"$tmp/dumps"
    awk -v edges_only=1 -f "$GEN_SCRIPTS/gen-form-readers-ast.awk" "$dump" >>"$tmp/edges" || exit 2
  done <"$form_files"
  awk -v resolve_only=1 -f "$GEN_SCRIPTS/gen-form-readers-ast.awk" "$tmp/edges" >"$tmp/form_set" || exit 2
  while IFS= read -r dump; do
    awk -v setfile="$tmp/form_set" -f "$GEN_SCRIPTS/gen-form-readers-ast.awk" "$dump" >>"$facts_file" || exit 2
  done <"$tmp/dumps"
}

if ((form_count > 0)); then
  ensure_toolchain
  parse_forms
fi

# Keep the output order stable across awk implementations and form files.
sort -t "$(printf '\t')" -k2,2 "$facts_file" >"$tmp/form_facts_sorted"

out_rb="$gen_dir/form_readers.rb"
out_rbs="$gen_dir/form_readers.rbs"

awk -v facts="$tmp/form_facts_sorted" \
  -v out_rb="$tmp/form_readers.rb" \
  -v out_rbs="$tmp/form_readers.rbs" \
  -f "$GEN_SCRIPTS/gen-form-readers.awk" || exit 2

if ((check)); then
  if cmp -s "$tmp/form_readers.rb" "$out_rb" &&
     cmp -s "$tmp/form_readers.rbs" "$out_rbs"; then
    exit 0
  fi
  repair_arg="$(app_root_argument "$app_root")"
  gen_command="snails gen-form-readers"
  [[ -n $repair_arg ]] && gen_command+=" $(shell_quote "$repair_arg")"
  die 1 "gen/form_readers.rb or .rbs is stale — run: $gen_command"
fi

changed=0
if ! cmp -s "$tmp/form_readers.rb" "$out_rb"; then
  cat "$tmp/form_readers.rb" >"$out_rb"
  changed=1
fi
if ! cmp -s "$tmp/form_readers.rbs" "$out_rbs"; then
  cat "$tmp/form_readers.rbs" >"$out_rbs"
  changed=1
fi

if ((changed)); then
  forms="$(grep -c 'include GeneratedFormReaders::' "$tmp/form_readers.rb" || true)"
  echo "[snails] regenerated: gen/form_readers.rb, gen/form_readers.rbs (${forms} forms)"
fi
