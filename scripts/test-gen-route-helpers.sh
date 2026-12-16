#!/bin/bash
# Regression test for the path-helper generator (cli/gen-route-helpers.sh;
# `snails new` stamps its call into a project's bin/test). The generator
# reads config/routes.rb through the pinned spinel's AST and emits literal
# helpers; a row it reads wrongly would emit a helper that looks fine and
# returns the wrong path, so the row grammar, the name derivation (the
# runtime's rule), and the refusal paths are pinned here.
#
# Usage: bash scripts/test-gen-route-helpers.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
G="$ROOT/cli/gen-route-helpers.sh"
SCAFFOLD_NEW="$ROOT/scaffold/new/config/routes.rb"
SCAFFOLD_FULL="$ROOT/scaffold/full/config/routes.rb"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1

# The parser is the pinned spinel (`spinel --dump-ast`): one pins file at the
# work root serves every case app, and the toolchain resolver materializes
# that rev from the cache or PATH once.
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
  # mk_app <dir> <routes file> — an app tree with a route table, gen/, and
  # the pins.toml the shared resolver marks an app root by.
  rm -rf "$1"
  mkdir -p "$1/config" "$1/gen"
  cp "$2" "$1/config/routes.rb"
  printf 'SPINEL_REV="%s"\nAPP_NAME="%s"\n' "$spinel_rev" "$(basename "$1")" > "$1/pins.toml"
  printf 'require_relative "../snails-core/database/sqlite"\n' > "$1/config/database.rb"
}

# The table shape the scaffold ships and the app-side helpers follow.
cat > routes-canonical.rb <<'RB'
# comment line the generator must skip
module Snails
  module RouteTable
    def self.get(path, controller, action = :index)
      ActionDispatch::Router::Route.new("GET", path, controller, action)
    end

    def self.post(path, controller, action = :create)
      ActionDispatch::Router::Route.new("POST", path, controller, action)
    end

    def self.table
      [
        ActionDispatch::Router::Route.new("GET", "/", Api::VersionController, :show),
        ActionDispatch::Router::Route.new("GET", "/up", Snails::HealthController, :show),
        post("/login", Api::LoginController),
        get("/servers", Api::ServersController),
        ActionDispatch::Router::Route.new("GET", "/devices/:id", Api::DevicesController, :show)
      ]
    end
  end
end
RB

# 1. A scaffolded project is fresh out of the generator.
mk_app app "$SCAFFOLD_NEW"
bash "$G" app >/dev/null 2>&1
chk "scaffold routes generate" $? 0
bash "$G" app --check >/dev/null 2>&1
chk "scaffold routes are fresh" $? 0
(cd app && bash "$G" --check) >/dev/null 2>&1
chk "app_root is optional from the app root" $? 0
grep -q 'def self.up_path' app/gen/route_helpers.rb
chk "the scaffold route derives its name from the path" $? 0
grep -q '    "/up"' app/gen/route_helpers.rb
chk "static path is a literal" $? 0

# 1b. A tree with no gen/ directory gets one; gen/ creation is the
#     generator's, not sync's.
mk_app nogen "$SCAFFOLD_NEW"
rm -rf nogen/gen
bash "$G" nogen >/dev/null 2>&1
chk "a tree with no gen directory generates" $? 0
grep -q 'def self.up_path' nogen/gen/route_helpers.rb
chk "the route helpers land in the created directory" $? 0

# 2. Content-gated write: a second run does not touch the file.
before="$(stat -c %Y app/gen/route_helpers.rb 2>/dev/null || stat -f %m app/gen/route_helpers.rb)"
sleep 1
bash "$G" app >/dev/null 2>&1
after="$(stat -c %Y app/gen/route_helpers.rb 2>/dev/null || stat -f %m app/gen/route_helpers.rb)"
chk "identical run leaves the file untouched" "$before" "$after"

# 3. The canonical forms: Route.new, verb helpers (default action from
#    the app's own definition), and the derived name for a pattern with
#    no static segment.
mk_app forms routes-canonical.rb
bash "$G" forms >/dev/null 2>&1
chk "canonical forms generate" $? 0
grep -q 'def self.version_show_path' forms/gen/route_helpers.rb
chk "dynamic-free pattern falls back to controller_action" $? 0
grep -q 'def self.up_path' forms/gen/route_helpers.rb
chk "a static path names itself" $? 0
grep -q 'def self.login_path' forms/gen/route_helpers.rb
chk "verb helper takes its default action" $? 0
grep -q 'def self.devices_path(id)' forms/gen/route_helpers.rb
chk "a dynamic path derives from its static segments" $? 0
grep -q '"/devices/" + id.to_s' forms/gen/route_helpers.rb
chk "dynamic pattern becomes a param expression" $? 0

# 3b. The core seed: an app file with NO helper definitions still parses
#     bare helper rows — the verb and default action come from core's
#     route_dsl, so `get("/", ...)` names itself after the seed default.
cat > seed-only.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        post("/login", Api::LoginController),
        get("/", Api::VersionController)
      ]
    end
  end
end
RB
mk_app seed seed-only.rb
bash "$G" seed >/dev/null 2>&1
chk "a helper-less table parses from the core seed" $? 0
grep -q 'def self.login_path' seed/gen/route_helpers.rb
chk "the seed reads a post row" $? 0
grep -q 'def self.version_index_path' seed/gen/route_helpers.rb
chk "the seed default action names the fallback row" $? 0

# 3c. A local definition overrides the seed — its own default action
#     wins over core's, so the derived name follows the local def.
cat > seed-override.rb <<'RB'
module Snails
  module RouteTable
    def self.get(path, controller, action = :show)
      ActionDispatch::Router::Route.new("GET", path, controller, action)
    end

    def self.table
      [
        get("/", Api::VersionController)
      ]
    end
  end
end
RB
mk_app override seed-override.rb
bash "$G" override >/dev/null 2>&1
chk "a local helper definition overrides the seed" $? 0
grep -q 'def self.version_show_path' override/gen/route_helpers.rb
chk "the local default action wins over the seed's" $? 0
grep -q 'def self.version_index_path' override/gen/route_helpers.rb 2>/dev/null
chk "the seed default no longer applies" $? 1

# 3d. A path constraint is runtime data: it never changes a helper's name or
#     path. The same rows with and without constraints must produce one file.
cat > constraints.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/conversations/:id", Api::ConversationsController, :show, constraints: { id: /c_[0-9a-f]{8,32}/ }),
        *resources("/posts/:post_id/comments", Api::CommentsController, :json, [:show], constraints: { post_id: /\d+/, id: /\d+/ }),
        ActionDispatch::Router::Route.new("GET", "/legacy/:id", Api::LegacyController, :show, constraints: { id: /\d+/ })
      ]
    end
  end
end
RB
cat > constraints-plain.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/conversations/:id", Api::ConversationsController, :show),
        *resources("/posts/:post_id/comments", Api::CommentsController, :json, [:show]),
        ActionDispatch::Router::Route.new("GET", "/legacy/:id", Api::LegacyController, :show)
      ]
    end
  end
end
RB
mk_app constrained constraints.rb
mk_app constrained-plain constraints-plain.rb
bash "$G" constrained >/dev/null 2>&1
chk "a constrained row generates" $? 0
bash "$G" constrained-plain >/dev/null 2>&1
chk "the plain counterpart generates" $? 0
cmp -s constrained/gen/route_helpers.rb constrained-plain/gen/route_helpers.rb
chk "constraints do not change the helpers" $? 0
grep -q 'def self.conversations_path(id)' constrained/gen/route_helpers.rb
chk "a constrained verb row keeps its path name" $? 0
grep -q 'def self.comment_path(post_id, id)' constrained/gen/route_helpers.rb
chk "a constrained resource row keeps both params" $? 0
grep -q 'def self.legacy_path(id)' constrained/gen/route_helpers.rb
chk "a constrained Route.new row keeps its name" $? 0

cat > constraints-unknown.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/x/:id", Api::XController, :show, constraint: { id: /\d+/ })
      ]
    end
  end
end
RB
mk_app constrained-unknown constraints-unknown.rb
out="$(bash "$G" constrained-unknown 2>&1)"
chk "an unknown row keyword is refused" $? 2
if [[ $out == *"only \`as:\`, \`constraints:\`, \`format:\`, and \`only:\` are accepted"* ]]; then match=0; else match=1; fi
chk "the refusal names the accepted keywords" "$match" 0

# 4. resources — five rows, collection/member names, only:, as:.
mk_app res "$SCAFFOLD_FULL"
bash "$G" res >/dev/null 2>&1
chk "resources expand" $? 0
grep -q 'def self.posts_path$' res/gen/route_helpers.rb
chk "collection name is the last static segment" $? 0
grep -q 'def self.post_path(id)' res/gen/route_helpers.rb
chk "member name is the naive singular" $? 0
grep -q 'def self.comment_path(post_id, id)' res/gen/route_helpers.rb
chk "nested member keeps both params" $? 0

# 4b. The flat-array form: rows in one array literal — each row line ends
#     with a comma, and a `resources` expansion is splatted in with `*`.
cat > res-flat.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/up", Snails::HealthController, :show),
        *resources("/posts", Api::PostsController, :json),
        *resources("/posts/:post_id/comments", Api::CommentsController, :json)
      ]
    end
  end
end
RB
mk_app resflat res-flat.rb
bash "$G" resflat >/dev/null 2>&1
chk "the flat-array form generates" $? 0
grep -q 'def self.up_path$' resflat/gen/route_helpers.rb
chk "the flat-array form reads the plain row" $? 0
grep -q 'def self.post_path(id)' resflat/gen/route_helpers.rb
chk "the flat-array form splats the resource rows" $? 0
grep -q 'def self.comment_path(post_id, id)' resflat/gen/route_helpers.rb
chk "the flat-array form reads the nested resource" $? 0
cat > res-only.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resources("/replies", Api::RepliesController, :json, [:index, :show])
      ]
    end
  end
end
RB
mk_app res2 res-only.rb
bash "$G" res2 >/dev/null 2>&1
chk "only: subset generates" $? 0
grep -q 'def self.replies_path$' res2/gen/route_helpers.rb
chk "only: keeps the listed collection action" $? 0
grep -q 'def self.reply_path(id)' res2/gen/route_helpers.rb
chk "ies singularizes to y" $? 0
grep -q 'def self.create_path' res2/gen/route_helpers.rb 2>/dev/null
chk "only: drops the unlisted actions" $? 1
cat > res-extra.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resources("/stories", Api::StoriesController, :json, nil, :articles)
      ]
    end
  end
end
RB
mk_app res3 res-extra.rb
bash "$G" res3 >/dev/null 2>&1
chk "a resources argument the runtime cannot take is refused" $? 2

# 4d. Keyword format:/only: generate the same helpers as the positional
#     forms; the positional forms still generate but print one
#     deprecation notice; giving an option both ways is refused.
cat > res-keyword.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resources("/replies", Api::RepliesController, format: :json, only: [:index, :show])
      ]
    end
  end
end
RB
mk_app reskw res-keyword.rb
bash "$G" reskw >/dev/null 2>&1
chk "keyword format/only generate" $? 0
grep -q 'def self.replies_path$' reskw/gen/route_helpers.rb
chk "keyword only keeps the collection action" $? 0
grep -q 'def self.reply_path(id)' reskw/gen/route_helpers.rb
chk "keyword only keeps the member action" $? 0
cmp -s reskw/gen/route_helpers.rb res2/gen/route_helpers.rb
chk "keyword and positional forms emit the same helpers" $? 0
bash "$G" res2 >/dev/null 2>/dev/null
out="$(bash "$G" res2 2>&1 >/dev/null)"
chk "a positional row still generates" $? 0
grep -q 'will be removed in 1.8.0' <<<"$out"
chk "a positional row prints the deprecation notice" $? 0
[[ "$(grep -c 'positional `format`/`only`' <<<"$out")" == 1 ]]
chk "the deprecation notice prints once per run" $? 0
cat > res-both.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resources("/replies", Api::RepliesController, :json, [:index], only: [:show])
      ]
    end
  end
end
RB
mk_app resboth res-both.rb
out="$(bash "$G" resboth 2>&1 >/dev/null)"
chk "positional and keyword only together are refused" $? 2
if [[ $out == *"not both"* ]]; then match=0; else match=1; fi
chk "the refusal names the conflict" "$match" 0
cat > res-fmtstr.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resources("/replies", Api::RepliesController, format: "json")
      ]
    end
  end
end
RB
mk_app resfmt res-fmtstr.rb
bash "$G" resfmt >/dev/null 2>&1
chk "a string format keyword is refused" $? 2

# 4e. The collect block form generates the same helpers as the array
#     form; the array form prints its deprecation notice; Route.new, a
#     local helper, and a splat are refused inside the block.
cat > res-collect.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      collect do
        get "/up", Snails::HealthController, :show
        resources "/posts", Api::PostsController, format: :json
        resources "/posts/:post_id/comments", Api::CommentsController, format: :json
      end
    end
  end
end
RB
mk_app rescollect res-collect.rb
bash "$G" rescollect >/dev/null 2>&1
chk "the collect form generates" $? 0
cmp -s rescollect/gen/route_helpers.rb resflat/gen/route_helpers.rb
chk "the collect form emits the same helpers as the array form" $? 0
out="$(bash "$G" resflat 2>&1 >/dev/null)"
chk "the array form still generates" $? 0
grep -q 'array form is deprecated' <<<"$out"
chk "the array form prints its deprecation notice" $? 0
cat > res-collect-route.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      collect do
        ActionDispatch::Router::Route.new("GET", "/legacy", Api::LegacyController, :show)
      end
    end
  end
end
RB
mk_app rescollectroute res-collect-route.rb
bash "$G" rescollectroute >/dev/null 2>&1
chk "Route.new inside collect is refused" $? 2
cat > res-collect-helper.rb <<'RB'
module Snails
  module RouteTable
    def self.fetch(path, controller, action = :show)
      ActionDispatch::Router::Route.new("GET", path, controller, action)
    end

    def self.table
      collect do
        fetch "/wrapped", Api::WrappedController
      end
    end
  end
end
RB
mk_app rescollecthelper res-collect-helper.rb
bash "$G" rescollecthelper >/dev/null 2>&1
chk "a local helper inside collect is refused" $? 2
cat > res-collect-splat.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      collect do
        *resources("/posts", Api::PostsController, format: :json)
      end
    end
  end
end
RB
mk_app rescollectsplat res-collect-splat.rb
bash "$G" rescollectsplat >/dev/null 2>&1
chk "a splat inside collect is refused" $? 2

# 4c. resource — four rows on one path, no :id; a nested path keeps its
#     parent param; the expansion refuses a marker, a non-symbol only list,
#     and a local replacement.
cat > singular.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resource("/v1/session", Api::SessionsController, :json, [:show, :create, :destroy]),
        resource("/users/:user_id/profile", Api::ProfilesController)
      ]
    end
  end
end
RB
mk_app singular singular.rb
bash "$G" singular >/dev/null 2>&1
chk "resource expands" $? 0
grep -q 'def self.session_path$' singular/gen/route_helpers.rb
chk "a singular resource names its path after the last static segment" $? 0
grep -q 'def self.session_path(id)' singular/gen/route_helpers.rb 2>/dev/null
chk "a singular resource has no id parameter" $? 1
grep -q 'def self.profile_path(user_id)' singular/gen/route_helpers.rb
chk "a nested singular resource keeps the parent param" $? 0
grep -q '"/users/" + user_id.to_s + "/profile"' singular/gen/route_helpers.rb
chk "the nested singular path keeps its parent segment" $? 0

cat > singular-flat.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        *resource("/v1/session", Api::SessionsController, :json, [:show, :create])
      ]
    end
  end
end
RB
mk_app singflat singular-flat.rb
bash "$G" singflat >/dev/null 2>&1
chk "the flat-array form splats a singular resource" $? 0
grep -q 'def self.session_path$' singflat/gen/route_helpers.rb
chk "the splatted singular resource emits its helper" $? 0

cat > singular-marker.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resource("/v1/session", Api::SessionsController, as: :current_session)
      ]
    end
  end
end
RB
mk_app singmark singular-marker.rb
bash "$G" singmark >/dev/null 2>&1
chk "a resource as: name generates" $? 0
grep -q 'def self.current_session_path$' singmark/gen/route_helpers.rb
chk "the resource name is the declared as: name" $? 0

cat > singular-only.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resource("/v1/session", Api::SessionsController, nil, ["show"])
      ]
    end
  end
end
RB
mk_app singonly singular-only.rb
bash "$G" singonly >/dev/null 2>&1
chk "a resource only list must be literal symbols" $? 2

cat > singular-reserved.rb <<'RB'
module Snails
  module RouteTable
    def self.resource(path, controller, action = :show)
      ActionDispatch::Router::Route.new("GET", path, controller, action)
    end

    def self.table
      [
        resource("/v1/session", Api::SessionsController)
      ]
    end
  end
end
RB
mk_app singreserved singular-reserved.rb
out="$(bash "$G" singreserved 2>&1)"
chk "a local resource definition is refused" $? 2
if [[ $out == *"cannot replace"* ]]; then match=0; else match=1; fi
chk "the refusal says the name is reserved" "$match" 0

# 5. Collisions — one name, two patterns — are refused; a repeated
#    (name, pattern) pair is one helper, not a collision.
cat > collide.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        ActionDispatch::Router::Route.new("POST", "/devices", Api::DevicesController, :create),
        ActionDispatch::Router::Route.new("GET", "/devices/:id", Api::DevicesController, :show)
      ]
    end
  end
end
RB
mk_app collide collide.rb
out="$(bash "$G" collide 2>&1)"
chk "colliding names are refused" $? 2
[[ $out == *"config/routes.rb: devices is derived from more than one pattern"* ]]
chk "the collision names the routes" $? 0
[[ $out == *'two routes derive the same helper name — give one of them an `as:` name'* ]]
chk "the collision message names as:" $? 0
cat > same.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        ActionDispatch::Router::Route.new("POST", "/account/password", Api::PasswordsController, :create),
        ActionDispatch::Router::Route.new("PUT", "/account/password", Api::PasswordsController, :update)
      ]
    end
  end
end
RB
mk_app same same.rb
bash "$G" same >/dev/null 2>&1
chk "the same pattern under one name is one helper" $? 0
chk "one helper is emitted for it" "$(grep -c 'def self.account_password_path' same/gen/route_helpers.rb)" 1

# 5b. `as:` names a row or a resource: a single row's full helper name, or a
#     resource base whose member is the naive singular.
cat > marker.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        ActionDispatch::Router::Route.new("POST", "/devices", Api::DevicesController, :create),
        ActionDispatch::Router::Route.new("GET", "/devices/:id", Api::DevicesController, :show, as: :device)
      ]
    end
  end
end
RB
mk_app marker marker.rb
bash "$G" marker >/dev/null 2>&1
chk "an as: name generates" $? 0
grep -q 'def self.device_path(id)' marker/gen/route_helpers.rb
chk "the as: name replaces the derived name" $? 0
grep -q 'def self.devices_path$' marker/gen/route_helpers.rb
chk "the unnamed row keeps its derived name" $? 0
cat > marker-res.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        resources("/posts", Api::PostsController, :json, as: :articles)
      ]
    end
  end
end
RB
mk_app marker-res marker-res.rb
bash "$G" marker-res >/dev/null 2>&1
chk "a resources as: base generates" $? 0
grep -q 'def self.articles_path$' marker-res/gen/route_helpers.rb
chk "the collection takes the as: base" $? 0
grep -q 'def self.article_path(id)' marker-res/gen/route_helpers.rb
chk "the member singularizes the as: base" $? 0

cat > as-constraints.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/devices/:id", Api::DevicesController, :show, as: :device, constraints: { id: /\d+/ })
      ]
    end
  end
end
RB
mk_app asconstraints as-constraints.rb
bash "$G" asconstraints >/dev/null 2>&1
chk "as: and constraints: share one row" $? 0
grep -q 'def self.device_path(id)' asconstraints/gen/route_helpers.rb
chk "the as: name with constraints reaches the helper" $? 0

cat > legacy-marker.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/legacy", Api::LegacyController, :show)  # as: legacy
      ]
    end
  end
end
RB
mk_app legacymarker legacy-marker.rb
out="$(bash "$G" legacymarker 2>&1)"
chk "the retired # as: marker is refused" $? 2
if [[ $out == *"use the as: keyword"* ]]; then match=0; else match=1; fi
chk "the refusal points at the as: keyword" "$match" 0

cat > as-string.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/typed", Api::TypedController, :show, as: "name")
      ]
    end
  end
end
RB
mk_app asstring as-string.rb
bash "$G" asstring >/dev/null 2>&1
chk "as: must be a literal symbol" $? 2

# 5c. Ruby is read by the pinned spinel's parser: a row may span lines, a
#     local helper may branch, and a row whose arguments are not literals is
#     refused instead of guessed.
cat > multiline.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get(
          "/multi/line",
          Api::LinesController
        )
      ]
    end
  end
end
RB
mk_app multiline multiline.rb
bash "$G" multiline >/dev/null 2>&1
chk "a multi-line row generates" $? 0
grep -q 'def self.multi_line_path' multiline/gen/route_helpers.rb
chk "the multi-line row derives its name" $? 0

cat > branched.rb <<'RB'
module Snails
  module RouteTable
    def self.fetch(path, controller, action = :show)
      if path.nil?
        raise "no path"
      end
      ActionDispatch::Router::Route.new("GET", path, controller, action)
    end

    def self.table
      [
        fetch("/", Api::BranchedController)
      ]
    end
  end
end
RB
mk_app branched branched.rb
bash "$G" branched >/dev/null 2>&1
chk "a helper with a nested block is learned" $? 0
grep -q 'def self.branched_show_path' branched/gen/route_helpers.rb
chk "the learned verb and default action reach the helper" $? 0

cat > dynamic.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/variable/#{ENV["X"]}", Api::VarController)
      ]
    end
  end
end
RB
mk_app dynamicrow dynamic.rb
out="$(bash "$G" dynamicrow 2>&1)"
chk "an interpolated path is refused" $? 2
if [[ $out == *"must be a literal string"* ]]; then match=0; else match=1; fi
chk "the refusal names the literal contract" "$match" 0

cat > hashpath.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        get("/collections/items#section", Api::ItemsController)
      ]
    end
  end
end
RB
mk_app hashpath hashpath.rb
out="$(bash "$G" hashpath 2>&1)"
chk "a path that cannot name a helper is refused" $? 2
if [[ $out == *"cannot derive a helper name"* ]]; then match=0; else match=1; fi
chk "the refusal points at as:" "$match" 0

# 6. Refusals: an unreadable row, a missing table.
cat > unknown.rb <<'RB'
module Snails
  module RouteTable
    def self.table
      [
        mystery("/x", Api::XController)
      ]
    end
  end
end
RB
mk_app unknown unknown.rb
out="$(bash "$G" unknown 2>&1)"
chk "an unreadable row stops the generator" $? 2
if [[ $out == *"unknown helper"* ]]; then match=0; else match=1; fi
chk "the refusal says why" "$match" 0
mkdir -p notable/config notables/gen
printf 'module Snails\n  module RouteTable\n  end\nend\n' > notable/config/routes.rb
bash "$G" notable >/dev/null 2>&1
chk "an empty table is a structural error" $? 2

# 7. --check: stale and missing outputs exit 1.
mk_app check routes-canonical.rb
bash "$G" check --check >/dev/null 2>&1
chk "--check without an output is stale" $? 1
bash "$G" check >/dev/null 2>&1
bash "$G" check --check >/dev/null 2>&1
chk "--check after a run is fresh" $? 0
printf '\n# drift\n' >> check/gen/route_helpers.rb
bash "$G" check --check > stale-msg.out 2>&1
chk "an edited output is stale" $? 1
grep -q "run: snails gen-route-helpers check" stale-msg.out
chk "the stale report names the CLI repair" $? 0

# 8. Interpreter contract: the generator never calls ruby.
NORUBY="$WORK/noruby"
mkdir -p "$NORUBY"
cat > "$NORUBY/ruby" <<'SH'
#!/bin/bash
echo "ruby must not be called by the CLI engines" >&2
exit 127
SH
chmod +x "$NORUBY/ruby"
mk_app noruby routes-canonical.rb
PATH="$NORUBY:$PATH" bash "$G" noruby >/dev/null 2>&1
chk "generates without ruby" $? 0

echo
if ((fail)); then
  echo "FAILED: $fail (passed: $pass)"
  exit 1
fi
echo "all $pass cases pass"
