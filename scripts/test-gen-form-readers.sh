#!/bin/bash
# Regression test for the form reader generator
# (cli/gen-form-readers.sh; bin/snails gen-form-readers).
#
# The cases cover attribute declarations in one form and across nested
# modules, the reader and type-seed output, freshness, and the declarations
# the generator refuses instead of silently leaving out a reader.
#
# Usage: bash scripts/test-gen-form-readers.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
G="$ROOT/cli/gen-form-readers.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1

spinel_rev="$(awk -F'"' '/^SPINEL_REV=/ { print $2 }' "$ROOT/pins.toml")"
if [[ ! $spinel_rev =~ ^[0-9a-f]{4,40}$ ]]; then
  echo "cannot read SPINEL_REV from $ROOT/pins.toml" >&2
  exit 1
fi
printf 'SPINEL_REV="%s"\n' "$spinel_rev" >"$WORK/pins.toml"

pass=0
fail=0
chk() {
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
    echo "ok: $1"
  else
    fail=$((fail + 1))
    echo "FAIL: $1 (exit=$2 want $3)"
  fi
}

mk_app() {
  rm -rf "$1"
  mkdir -p "$1/config" "$1/gen" "$1/app/forms"
  printf 'require_relative "../snails-core/database/sqlite"\n' >"$1/config/database.rb"
}

cat > post_form.rb <<'RB'
class PostForm < Snails::Form
  attribute :title, :string
  attribute :body, :string
  attribute :limit, :integer, default: 50
  attribute :published, :boolean
end
RB

cat > admin_form.rb <<'RB'
module Admin
  class SignupForm < Snails::Form
    attribute :email, :string
    attribute :age, :integer
    attribute :tags, :array
  end
end
RB

cat > trace_form.rb <<'RB'
class TraceSpanForm < Snails::Form
  attribute :started_at, :time
  attribute :attributes, :hash
  attribute :links, :array
  attribute :ratio, :float
  attribute :include_internal, :boolean, default: false
end
RB

cat > no_attributes_form.rb <<'RB'
class NoAttributesForm < Snails::Form
end
RB

# 1. The canonical app: readers, nested module, type seeds, and the include.
mk_app app
cp post_form.rb app/app/forms/post_form.rb
mkdir -p app/app/forms/admin
cp admin_form.rb app/app/forms/admin/signup_form.rb
cp trace_form.rb app/app/forms/trace_span_form.rb
cp no_attributes_form.rb app/app/forms/no_attributes_form.rb
bash "$G" app >/dev/null 2>&1
chk "the canonical app generates" $? 0
grep -q 'def title = read_attribute(:title)' app/gen/form_readers.rb
chk "a string attribute gets a reader" $? 0
grep -q 'def age = read_attribute(:age)' app/gen/form_readers.rb
chk "a nested form gets a reader" $? 0
grep -Fq 'def limit: () -> Integer' app/gen/form_readers.rbs
chk "a defaulted integer is seeded non-nil" $? 0
grep -Fq 'def published: () -> bool?' app/gen/form_readers.rbs
chk "a boolean without a default is seeded nilable" $? 0
grep -Fq 'def include_internal: () -> bool' app/gen/form_readers.rbs
chk "a defaulted boolean is seeded non-nil" $? 0
grep -q 'module Admin' app/gen/form_readers.rb
chk "the nested module is reopened" $? 0
grep -q 'include GeneratedFormReaders::Admin::SignupForm' app/gen/form_readers.rb
chk "the nested form includes its reader module" $? 0
grep -q 'def started_at: () -> Time?' app/gen/form_readers.rbs
chk "a time attribute is seeded as Time?" $? 0
grep -q 'attr_reader' app/gen/form_readers.rbs 2>/dev/null
chk "the rbs uses method signatures, not attr_reader" $? 1
grep -q 'def links: () -> Array?' app/gen/form_readers.rbs
chk "an array attribute is seeded as Array?" $? 0
grep -q 'def ratio = read_attribute(:ratio)' app/gen/form_readers.rb
chk "a float attribute gets a reader" $? 0
grep -q 'def ratio: () -> Float?' app/gen/form_readers.rbs
chk "a float attribute is seeded as Float?" $? 0
grep -q 'NoAttributesForm' app/gen/form_readers.rb
chk "a form with no attributes gets no generated reader" $? 1
grep -q 'def body = read_attribute(:body)' app/gen/form_readers.rb
chk "both top-level attributes get readers" $? 0

# 2. Freshness: a no-op check passes, an edited form makes it stale, and a
#    rerun brings it back in sync.
bash "$G" app --check >/dev/null 2>&1
chk "the generated pair is fresh" $? 0
cat > app/app/forms/post_form.rb <<'RB'
class PostForm < Snails::Form
  attribute :title, :string
  attribute :body, :string
  attribute :summary, :string
end
RB
bash "$G" app --check >/dev/null 2>&1
chk "an edited form is stale" $? 1
bash "$G" app >/dev/null 2>&1
chk "the rerun updates the pair" $? 0
grep -q 'def summary = read_attribute(:summary)' app/gen/form_readers.rb
chk "the new attribute gets a reader" $? 0

# 3. Refusals: each bad declaration exits 2 instead of dropping a field.
mk_app unknown
cat > unknown/app/forms/unknown_form.rb <<'RB'
class UnknownForm < Snails::Form
  attribute :title, :symbol
end
RB
bash "$G" unknown >/dev/null 2>&1
chk "an unknown type is refused" $? 2

mk_app duplicate
cat > duplicate/app/forms/duplicate_form.rb <<'RB'
class DuplicateForm < Snails::Form
  attribute :title, :string
  attribute :title, :integer
end
RB
bash "$G" duplicate >/dev/null 2>&1
chk "a duplicate attribute is refused" $? 2

mk_app unknown_option
cat > unknown_option/app/forms/unknown_option_form.rb <<'RB'
class UnknownOptionForm < Snails::Form
  attribute :title, :string, required: true
end
RB
bash "$G" unknown_option >/dev/null 2>&1
chk "an unknown attribute option is refused" $? 2

mk_app nonliteral
cat > nonliteral/app/forms/nonliteral_form.rb <<'RB'
class NonliteralForm < Snails::Form
  attribute NAME, :string
end
RB
bash "$G" nonliteral >/dev/null 2>&1
chk "a non-literal name is refused" $? 2

mk_app nested_call
cat > nested_call/app/forms/nested_call_form.rb <<'RB'
class NestedCallForm < Snails::Form
  if true
    attribute :title, :string
  end
end
RB
bash "$G" nested_call >/dev/null 2>&1
chk "an attribute inside a conditional is refused" $? 2

mk_app class_in_class
cat > class_in_class/app/forms/class_in_class_form.rb <<'RB'
class Outer
  class InnerForm < Snails::Form
    attribute :title, :string
  end
end
RB
bash "$G" class_in_class >/dev/null 2>&1
chk "a form inside a class is refused" $? 2

# 4. A form file with no form class is ignored; a tree without app/forms
#    exits without writing.
mk_app plain
cat > plain/app/forms/helper.rb <<'RB'
class Helper
  def call
    attribute :title, :string
  end
end
RB
bash "$G" plain >/dev/null 2>&1
chk "a file without a form is accepted" $? 0
mk_app minimal
rm -rf minimal/app/forms
bash "$G" minimal >/dev/null 2>&1
chk "a tree without forms exits cleanly" $? 0
mk_app nogen
cp post_form.rb nogen/app/forms/post_form.rb
rm -rf nogen/gen
bash "$G" nogen >/dev/null 2>&1
chk "a tree with no gen directory generates" $? 0
[[ -f nogen/gen/form_readers.rb ]]
chk "the form readers land in the created directory" $? 0

# 5. Two forms in one file both get readers.
mk_app pair
cat > pair/app/forms/pair_form.rb <<'RB'
class FirstForm < Snails::Form
  attribute :title, :string
end

class SecondForm < Snails::Form
  attribute :body, :string
end
RB
bash "$G" pair >/dev/null 2>&1
chk "two forms in one file generate" $? 0
grep -q 'def title = read_attribute(:title)' pair/gen/form_readers.rb
chk "the first form gets a reader" $? 0
grep -q 'def body = read_attribute(:body)' pair/gen/form_readers.rb
chk "the second form gets a reader" $? 0

# 6. Indirect inheritance: a form whose superclass is a form declared in
#    another file gets readers for its own declarations, and its base
#    gets readers for the base declarations. A conditional declaration
#    in an indirect form is refused, not silently skipped.
mk_app indirect
cat > indirect/app/forms/application_form.rb <<'RB'
class ApplicationForm < Snails::Form
  attribute :account_id, :integer
end
RB
cat > indirect/app/forms/log_query_form.rb <<'RB'
class LogQueryForm < ApplicationForm
  attribute :limit, :integer, default: 50
end
RB
bash "$G" indirect >/dev/null 2>&1
chk "an indirect form inherits generation" $? 0
grep -q 'def account_id = read_attribute(:account_id)' indirect/gen/form_readers.rb
chk "the base form gets a reader for its attribute" $? 0
grep -q 'def limit = read_attribute(:limit)' indirect/gen/form_readers.rb
chk "the indirect form gets a reader for its own attribute" $? 0
grep -q 'include GeneratedFormReaders::LogQueryForm' indirect/gen/form_readers.rb
chk "the indirect form includes its reader module" $? 0

mk_app indirect_nested
cat > indirect_nested/app/forms/application_form.rb <<'RB'
class ApplicationForm < Snails::Form
  attribute :account_id, :integer
end
RB
cat > indirect_nested/app/forms/child_form.rb <<'RB'
class ChildForm < ApplicationForm
  if true
    attribute :title, :string
  end
end
RB
bash "$G" indirect_nested >/dev/null 2>&1
chk "a conditional attribute in an indirect form is refused" $? 2

echo "----"
echo "pass=$pass fail=$fail"
((fail == 0))
