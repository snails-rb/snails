#!/bin/bash
# Generate model column readers and constants from db/schema.sql.
#
# Why generate: spinel AOT unrolls `define_method` only for a literal array
# in a class body, so Sqlx::Base cannot create per-model readers from a
# constant. The schema is the single source for column names; a hand-written
# list would drift. Every Sqlx::Base model under app/models is generated
# automatically; the model keeps only its table name and domain methods.
#
# What it reads: db/schema.sql (CREATE TABLE only) and the model files under
# app/models (subfolders included). Ruby is read by the pinned spinel's
# parser (`spinel --dump-ast`), not by this script, so a heredoc or block
# comment can never be mistaken for a declaration. The generated file reopens
# the class where it was declared, so the model's folder is only a layout
# choice; a model anywhere else under app/ is reported, not generated.
#
# The schema generates a reader for every column. The model file supplies
# only the facts the schema cannot: the declared class and table, the
# explicit type overrides (datetime_columns, date_columns, json_columns,
# boolean_columns), and the enum declarations (the column a constant labels
# and its label mapping). An enum column's reader converts to the label, and
# each label gets a generated predicate and — when the table carries
# `updated_at` — a bang writer, in the same reader module. The generator
# does not read method names. A model's own
# instance method wins over the included reader at runtime, and the model's
# .rbs declaration wins over the generated attr_reader, so both generated
# forms are defaults that the model overrides by normal Ruby/RBS precedence.
#
# The parser is part of the toolchain the app already builds with: the pins
# file's SPINEL_REV decides which spinel reads the models. A tree without a
# pins file cannot generate — the pin is what makes the parse reproducible.
#
# Outputs:
#   gen/model_columns.rb   — COLUMNS, only_columns/datetime_columns/
#                            date_columns/boolean_columns/json_columns/
#                            integer_columns, reader modules, class attach
#   gen/model_columns.rbs  — type seeds for the same modules
#
# Content-gated write: an identical result leaves the files untouched.
#
# Usage:
#   bash cli/gen-model-columns.sh [<app_root>]          regenerate (writes only on change)
#   bash cli/gen-model-columns.sh [<app_root>] --check  freshness check only
#   <app_root> omitted resolves through cli/app-root.sh.
#
# Exit: 0 = in sync · 1 = stale (--check) · 2 = structural error (usage,
#       unreadable schema or model, model whose declared namespace disagrees
#       with its path, unparseable model file)
set -euo pipefail

GEN_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=app-root.sh
source "$GEN_SCRIPTS/app-root.sh"
# shellcheck source=vendor-dir.sh
source "$GEN_SCRIPTS/vendor-dir.sh"

# The generator protocol this CLI emits, read from the packaged core's
# version metadata (generation 0 for a tree that predates the constant).
# The stamp lands in the generated headers; verify-pins refuses a pin that
# requires a newer generation before any generator runs.
cli_protocol="$(sed -n 's/^  GENERATOR_PROTOCOL = \([0-9][0-9]*\)$/\1/p' "$GEN_SCRIPTS/../runtime/snails/version.rb" 2>/dev/null | head -n1)"
[[ -n $cli_protocol ]] || cli_protocol=0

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
      echo "usage: snails gen-model-columns [<app_root>] [--check]"
      exit 0
      ;;
    -*)
      die 2 "usage: snails gen-model-columns [<app_root>] [--check]"
      ;;
    *)
      if [[ -n $app_root ]]; then
        die 2 "usage: snails gen-model-columns [<app_root>] [--check]"
      fi
      app_root="$arg"
      ;;
  esac
done
if [[ -z $app_root ]]; then
  app_root="$(resolve_app_root '[snails]' '<app_root>')" || exit 2
else
  # An explicit argument may be the repository root of a src/ layout; when
  # the argument is omitted, resolve_app_root applies the same rule.
  app_root="$(app_root_for "$app_root")"
fi
[[ -d $app_root ]] || die 2 "no such app root: $app_root — pass the app root (the directory with pins.toml)"
while [[ $app_root == */ && $app_root != / ]]; do
  app_root="${app_root%/}"
done

schema_file="$app_root/db/schema.sql"
app_dir="$app_root/app"
models_dir="$app_root/app/models"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
model_files="$tmp/model_files"
facts_file="$tmp/model_facts"
stray_file="$tmp/stray_facts"
: >"$model_files"
: >"$facts_file"
: >"$stray_file"

if [[ ! -d $app_dir ]]; then
  exit 0
fi

# A direct Sqlx::Base model must name its superclass, so a file that never
# mentions Sqlx cannot be one. Indirect models name an app superclass
# instead, so every file under app/models is also a candidate for the
# graph passes in parse_models.
while IFS= read -r file; do
  if grep -q 'Sqlx' "$file"; then
    printf '%s\n' "$file" >>"$model_files"
  fi
done < <(find "$app_dir" -type f -name '*.rb' | sort)
if [[ -d $models_dir ]]; then
  find "$models_dir" -type f -name '*.rb' >>"$model_files"
fi
sort -u "$model_files" >"$tmp/model_files.sorted" && mv "$tmp/model_files.sorted" "$model_files"
candidate_count="$(wc -l <"$model_files" | tr -d ' ')"

# A project without a schema or a model has nothing to generate. Minimal
# scaffolds are in this state; the boot chain still requires the seed
# placeholder, so seed it when missing and otherwise leave it intact.
# Existence of the placeholder is this generator's contract, not sync's.
if [[ ! -f $schema_file ]]; then
  if [[ -d $models_dir ]] && grep -R -q 'Sqlx' "$models_dir"; then
    repair_arg="$(app_root_argument "$app_root")"
    dump_command="snails migrate dump"
    [[ -n $repair_arg ]] && dump_command+=" $(shell_quote "$repair_arg")"
    die 2 "Sqlx::Base model found but no schema file: $schema_file — run: $dump_command"
  fi
  if ((check)); then
    [[ -f "$app_root/gen/model_columns.rb" ]] && exit 0
    repair_arg="$(app_root_argument "$app_root")"
    gen_command="snails gen-model-columns"
    [[ -n $repair_arg ]] && gen_command+=" $(shell_quote "$repair_arg")"
    die 1 "gen/model_columns.rb is missing — run: $gen_command"
  fi
  mkdir -p "$app_root/gen"
  if [[ ! -f "$app_root/gen/model_columns.rb" ]]; then
    cp "$GEN_SCRIPTS/../scaffold/seed/gen/model_columns.rb" "$app_root/gen/model_columns.rb"
  fi
  exit 0
fi

gen_dir="$app_root/gen"
# The generator owns gen/ creation; a missing directory is not an error.
mkdir -p "$gen_dir"

out_rb="$gen_dir/model_columns.rb"
out_rbs="$gen_dir/model_columns.rbs"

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
    die 2 "no pins file above $app_root — the model parser runs the pinned spinel; add a pins.toml (snails new stamps one)"
  fi
  spinel_toolchain_ensure "$pins" ||
    die 2 "the pinned spinel toolchain is unavailable — fix the toolchain error above, then rerun"
  spinel_bin="$(spinel_toolchain_dir "$pins")/spinel"
}

# One model file per invocation: the declared class, table, and type overrides
# come from the AST, and the emitter re-checks the declared namespace against
# the path. A file that does not parse is a structural error — the build would
# fail later with a less useful message.
parse_models() {
  # A model's superclass may live in another file, so detection is two
  # passes over one set of dumps: edges from every model file resolve the
  # model and abstract sets, then the facts pass reads declarations for
  # classes in the model set.
  local file dump index=0
  : >"$tmp/edges"
  : >"$tmp/dumps"
  while IFS= read -r file; do
    [[ $file == "$models_dir"/* ]] || continue
    index=$((index + 1))
    dump="$tmp/dump.$index"
    "$spinel_bin" --dump-ast "$file" >"$dump" 2>"$tmp/dump.err" || {
      die 2 "$file: spinel could not parse it — $(head -n 1 "$tmp/dump.err")"
    }
    printf '%s\n' "$dump" >>"$tmp/dumps"
    awk -v edges_only=1 -f "$GEN_SCRIPTS/gen-model-columns-ast.awk" "$dump" >>"$tmp/edges" || exit 2
  done <"$model_files"
  awk -v resolve_only=1 -f "$GEN_SCRIPTS/gen-model-columns-ast.awk" "$tmp/edges" >"$tmp/resolved" || exit 2
  grep '^MODEL' "$tmp/resolved" | cut -f2 >"$tmp/model_set" || true
  grep '^ABSTRACT' "$tmp/resolved" | cut -f2 >"$tmp/abstract_set" || true
  while IFS= read -r dump; do
    awk -v modelset="$tmp/model_set" -v abstractset="$tmp/abstract_set" \
      -f "$GEN_SCRIPTS/gen-model-columns-ast.awk" "$dump" >>"$facts_file" || exit 2
  done <"$tmp/dumps"
}

# The attach target comes from the path under app/models, so a model filed
# anywhere else would never get its columns. Report it instead of letting it
# disappear from the output. The probe stays silent on a file it cannot read:
# a stray is a layout mistake, not a parse contract.
probe_strays() {
  local file dump="$tmp/dump"
  while IFS= read -r file; do
    [[ $file == "$models_dir"/* ]] && continue
    "$spinel_bin" --dump-ast "$file" >"$dump" 2>/dev/null || continue
    awk -v probe=1 -f "$GEN_SCRIPTS/gen-model-columns-ast.awk" "$dump" >>"$stray_file" || continue
  done <"$model_files"
}

if ((candidate_count > 0)); then
  ensure_toolchain
  parse_models
  probe_strays
  stray_count="$(wc -l <"$stray_file" | tr -d ' ')"
  if ((stray_count > 0)); then
    stray_paths="$(cut -f1 "$stray_file" | sed 's/^/ /' | tr -d '\n')"
    echo "[snails] ignored $stray_count Sqlx::Base model(s) outside app/models: $stray_paths — move them under app/models/" >&2
  fi
fi

# No app/models directory means nothing is attached; the stray report above
# still ran, and no generated file appears where the boot chain expects one.
if [[ ! -d $models_dir ]]; then
  exit 0
fi

awk -v vendor_dir="$SNAILS_VENDOR_DIR" \
  -v gen_protocol="$cli_protocol" \
  -f "$GEN_SCRIPTS/gen-model-columns.awk" \
  -v schema="$schema_file" \
  -v facts="$facts_file" \
  -v out_rb="$tmp/model_columns.rb" \
  -v out_rbs="$tmp/model_columns.rbs" || exit $?

if ((check)); then
  if cmp -s "$tmp/model_columns.rb" "$out_rb" &&
     cmp -s "$tmp/model_columns.rbs" "$out_rbs"; then
    exit 0
  fi
  repair_arg="$(app_root_argument "$app_root")"
  gen_command="snails gen-model-columns"
  [[ -n $repair_arg ]] && gen_command+=" $(shell_quote "$repair_arg")"
  die 1 "gen/model_columns.rb or .rbs is stale — run: $gen_command"
fi

# Downgrade guard: output generated by a newer generator protocol is never
# overwritten here — regenerating it with this CLI would silently drop the
# members the newer generator emitted. verify-pins refuses the pin pair
# before the harness reaches this script; this guard covers direct
# gen-model-columns runs.
if [[ -f $out_rb ]]; then
  existing_protocol="$(sed -n 's/^# Generator protocol: \([0-9][0-9]*\)\.$/\1/p' "$out_rb" | head -n1)"
  if [[ -n $existing_protocol ]] && ((existing_protocol > cli_protocol)); then
    die 2 "gen/model_columns.rb was generated with generator protocol $existing_protocol, but this CLI supports $cli_protocol — refusing to overwrite newer generated output; update the CLI (mise edge-local, SNAILS_DIR checkout, or a newer dist release)"
  fi
fi

changed=0
if ! cmp -s "$tmp/model_columns.rb" "$out_rb"; then
  cat "$tmp/model_columns.rb" >"$out_rb"
  changed=1
fi
if ! cmp -s "$tmp/model_columns.rbs" "$out_rbs"; then
  cat "$tmp/model_columns.rbs" >"$out_rbs"
  changed=1
fi

if ((changed)); then
  models="$(grep -c 'COLUMNS = GeneratedModelColumns::' "$tmp/model_columns.rb" || true)"
  echo "[snails] regenerated: gen/model_columns.rb, gen/model_columns.rbs (${models} models)"
fi
