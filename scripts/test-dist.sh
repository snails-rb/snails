#!/bin/bash
# Regression test for the dist lifecycle: the publish script's dry-run
# assets (core paths + LICENSE + REV + sha256 sidecar + pins.toml), the
# target repo name, the version-first release record (title, generated
# notes, stable/prerelease/unversioned channel flags), dist-mode `snails new` (the
# REV file is the pin source), the dist-mode fetch path (`snails sync` on a
# pin that is not the dist's own rev downloads, verifies, caches, and reuses
# the published dist), version-keyed releases (an rc and its stable on one
# commit, the legacy rev-release fallback, a mis-stamped asset, and separate
# per-version caches), `verify-pin` in dist mode (publication check), and
# install.sh (download, verify, unpack, symlink, latest resolution through the
# release page and feed, the API fallback, version and rev installs, and the
# optional API token).
#
# The distribution base is a local HTTP server serving the same layout
# as the GitHub releases, so no network is touched; the release page redirect
# and atom feed are simulated locally, and the real GitHub endpoints are
# exercised by the staging e2e instead.
#
# Usage: bash scripts/test-dist.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../cli/vendor-dir.sh
source "$ROOT/cli/vendor-dir.sh"
PUB="$ROOT/scripts/publish-dist.sh"
INSTALL="$ROOT/install.sh"
MAIN="$ROOT/scaffold/main.rb"
SEED="$ROOT/scaffold/seed/gen"
# dist-mode `new` runs the path-helper generator, whose parser is the pinned
# spinel (`spinel --dump-ast`). The fake toolchain answers that call with this
# canned dump of the minimal scaffold's route table, so the gate never needs a
# real spinel build. It is a snapshot: regenerate it with
# `spinel --dump-ast scaffold/new/config/routes.rb` when that file or the
# pinned parser rev changes. The generator's reading contract is pinned by its
# own gate (test-gen-route-helpers) against the real parser.
ROUTE_AST="$ROOT/scripts/fixtures/scaffold-new-routes.ast"
[[ -f $ROUTE_AST ]] || { echo "missing route AST fixture: $ROUTE_AST" >&2; exit 1; }

WORK="$(mktemp -d)"
SERVER_PID=""
TOKEN_PID=""
cleanup() {
  if [[ -n $SERVER_PID ]]; then
    kill "$SERVER_PID" 2>/dev/null || true
  fi
  if [[ -n $TOKEN_PID ]]; then
    kill "$TOKEN_PID" 2>/dev/null || true
  fi
  # KEEP_WORK=1 preserves the workspace for inspection after a failure.
  if [[ ${KEEP_WORK:-} == 1 ]]; then
    echo "KEPT=$WORK"
  else
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT
cd "$WORK"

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

# The toolchain resolves cache → PATH → source build; seed the cache with
# a fake dist for the revs the fixtures pin so no case compiles spinel.
export XDG_CACHE_HOME="$WORK/cache"
seed_toolchain() {
  local rev="$1" dir b
  dir="$XDG_CACHE_HOME/snails/spinel/$rev/toolchain"
  mkdir -p "$dir"
  for b in spin spinel; do
    cat > "$dir/$b" <<SH
#!/bin/bash
if [[ \${1:-} == "--version" ]]; then echo "$b unreleased (${rev}f)"; exit 0; fi
if [[ \${1:-} == "--dump-ast" ]]; then cat "$ROUTE_AST"; exit 0; fi
echo "test toolchain: unexpected invocation: \$*" >&2
exit 1
SH
    chmod +x "$dir/$b"
  done
}
# shellcheck source=/dev/null
source "$ROOT/pins.toml"
seed_toolchain 1d26ef6
seed_toolchain "$SPINEL_REV"

mk_contract_app() {
  mkdir -p "$1/config" "$1/app" "$1/gen" "$1/$SNAILS_VENDOR_DIR" "$1/$SNAILS_VENDOR_DIR/snails" "$1/$SNAILS_VENDOR_DIR/boot"
  cp "$ROOT/runtime/boot.rb" "$1/$SNAILS_VENDOR_DIR/boot.rb"
  cp "$ROOT/runtime/boot/all.rb" "$1/$SNAILS_VENDOR_DIR/boot/all.rb"
  cp "$ROOT/runtime/boot/base.rb" "$1/$SNAILS_VENDOR_DIR/boot/base.rb"
  cp "$ROOT/runtime/boot/app_config.rb" "$1/$SNAILS_VENDOR_DIR/boot/app_config.rb"
  printf 'require_relative "../%s/database/sqlite"\n' "$SNAILS_VENDOR_DIR" > "$1/config/database.rb"
  cp "$MAIN" "$1/main.rb"
  cp "$ROOT/runtime/snails/health_controller.rb" "$1/$SNAILS_VENDOR_DIR/snails/health_controller.rb"
  cp "$ROOT/scaffold/seed/config/codegen.rb" "$1/config/codegen.rb"
  for name in lib controllers helpers mailers models model_columns forms jobs services route_helpers; do
    cp "$SEED/$name.rb" "$1/gen/$name.rb"
  done
  cat > "$1/config/routes.rb" <<'RB'
# The route table only — controllers load through gen/controllers.rb.
module Snails
  module RouteTable
    def self.table
      [
        ActionDispatch::Router::Route.new("GET", "/up", Snails::HealthController, :show)
      ]
    end
    end
  end
end
RB
}

REV="$(git -C "$ROOT" rev-parse HEAD)"

# 1. dry-run builds the asset pair for the checkout's HEAD.
bash "$PUB" HEAD --dry-run --out out > dry.out 2> dry.err
chk "dry-run builds the assets" $? 0
grep -q "release tag: rev-$REV" dry.out
chk "the release tag prefixes the rev" $? 0
grep -q "target repo: snails-rb/snails" dry.out
chk "the dry run names the target repo" $? 0
grep -q "built out/pins.toml" dry.err
chk "the dry run builds the pins asset" $? 0
if grep -q 'built ' dry.out; then built_stdout=1; else built_stdout=0; fi
chk "the build progress stays off stdout" "$built_stdout" 0
asset="out/snails-dist-$REV.tar.gz"
[[ -f $asset && -f $asset.sha256 && -f out/pins.toml ]]
chk "asset + sha256 sidecar + pins asset exist" $? 0
(cd out && sha256sum -c "snails-dist-$REV.tar.gz.sha256") >/dev/null 2>&1
chk "the sidecar verifies the asset" $? 0

# The target repo is a public interface: a mirror overrides it, and
# a malformed value is refused before anything is built.
bash "$PUB" HEAD --dry-run --out repo-out --dist-repo example/dist > repo-dry.out 2>&1
chk "the dry run takes a target repo override" $? 0
grep -q "target repo: example/dist" repo-dry.out
chk "the override is named in the dry run" $? 0
bash "$PUB" HEAD --dry-run --dist-repo nope > repo-bad.out 2>&1
chk "a malformed target repo is refused" $? 1
grep -q -- '--dist-repo must look like owner/name' repo-bad.out
chk "the malformed target repo is named" $? 0

# 2. the dist layout: core paths + LICENSE + REV, and no repository documents.
mkdir dist
tar -xzf "$asset" -C dist
[[ -x dist/bin/snails && -f dist/pins.toml && -f dist/REV && -f dist/LICENSE ]]
chk "bin/snails + pins.toml + LICENSE + REV extract" $? 0
[[ -d dist/runtime && -d dist/cli && -d dist/scaffold && -f dist/runtime/boot.rb && -f dist/runtime/boot/all.rb && -f dist/scaffold/seed/config/boot.rb ]]
chk "runtime/ cli/ scaffold/ extract (boot entry, all profile, and seed)" $? 0
[[ ! -e dist/README.md && ! -e dist/manual && ! -e dist/.github && ! -e dist/.git ]]
cmp -s dist/LICENSE "$ROOT/LICENSE"
chk "the dist carries the repository LICENSE unchanged" $? 0
chk "no repository documents or .git in the dist" $? 0
[[ "$(cat dist/REV)" == "$REV" ]]
chk "REV names the packaged rev" $? 0
[[ -f dist/runtime/snails/version.rb ]]
chk "the dist carries the version metadata" $? 0
grep -q "^  VERSION = \"$REV\"$" dist/runtime/snails/version.rb
chk "the dist version names the packaged rev" $? 0
grep -q "^  REV = \"$REV\"$" dist/runtime/snails/version.rb
chk "the dist revision names the packaged rev" $? 0

# 3. a revision without the core paths is rejected with a clear error.
mkdir -p fake/scripts fake/cli
cp "$PUB" fake/scripts/
cp "$ROOT/cli/semver.sh" fake/cli/
cp "$ROOT/cli/dist-assemble.sh" fake/cli/
git -C fake init -q
git -C fake add -A
git -C fake -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false commit -q --no-verify -m "no core paths"
bash fake/scripts/publish-dist.sh HEAD --dry-run --out fake-out > fake.out 2>&1
chk "a rev without the core paths is rejected" $? 1
grep -q 'does not carry runtime' fake.out
chk "the missing path is named" $? 0

# 3b. --version: the release tag is the version, so the pin and the asset
#     address are one name. The format gate refuses a non-SemVer value
#     before anything is built.
bash "$PUB" HEAD --version 9.9.9 --dry-run --out ver-out > ver-format.out 2>&1
chk "--version rejects a non-SemVer value" $? 1
grep -q -- '--version must look like v0.1.0' ver-format.out
chk "the bad version is named with the expected form" $? 0
bash "$PUB" HEAD --version v9.9.9 --dry-run --out ver-out > ver-dry.out 2>&1
chk "--version dry-run builds the assets" $? 0
grep -q "release tag: v9.9.9" ver-dry.out
chk "the release tag is the version" $? 0
grep -q "snails-dist-v9.9.9.tar.gz" ver-dry.out
chk "the version names the asset" $? 0
grep -q 'release title: snails v9.9.9' ver-dry.out
chk "the release title is the version" $? 0
grep -q 'channel: stable' ver-dry.out
chk "a stable version is announced as the stable channel" $? 0
grep -q '## Install the CLI' ver-out/release-notes.md
chk "the notes open with the CLI install" $? 0
grep -q '## Upgrade' ver-out/release-notes.md
chk "the notes carry the app upgrade steps" $? 0
# The CLI must be at or above the pin, so the install comes first: a
# reader who follows the notes in order never runs sync under an old CLI.
install_line="$(grep -n '## Install the CLI' ver-out/release-notes.md | head -n1 | cut -d: -f1)"
pin_line="$(grep -n '## Upgrade' ver-out/release-notes.md | head -n1 | cut -d: -f1)"
((install_line < pin_line))
chk "the CLI install precedes the pin step" $? 0
grep -Fiq "set \`SNALS_REV\` in your app's \`pins.toml\`:" ver-out/release-notes.md
chk "the upgrade section names the file and the line to change" $? 0
grep -Fq 'SNALS_REV="v9.9.9"' ver-out/release-notes.md
chk "the upgrade section shows the pin value" $? 0
grep -Fq 'snails sync' ver-out/release-notes.md
chk "the upgrade section names the pick-up command" $? 0
grep -q 'snails pins check' ver-out/release-notes.md
chk "the upgrade section points at the compiler pin check" $? 0
grep -q 'install or update the CLI' ver-out/release-notes.md
chk "a stable release installs or updates the CLI without naming a version" $? 0

bash "$PUB" HEAD --version v9.9.9-rc.1 --dry-run --out ver-rc-out > ver-rc.out 2>&1
chk "--version dry-run builds a prerelease" $? 0
grep -q 'channel: prerelease' ver-rc.out
chk "a prerelease is announced as its own channel" $? 0
grep -q -- "install.sh | bash -s -- --version v9.9.9-rc.1" ver-rc-out/release-notes.md
chk "a prerelease installs by version" $? 0
grep -Fq 'SNALS_REV="v9.9.9-rc.1"' ver-rc-out/release-notes.md
chk "a prerelease shows its pin value" $? 0

bash "$PUB" HEAD --dry-run --out unv-out > unv.out 2>&1
chk "a dry run without --version builds the assets" $? 0
grep -q "release title: snails dist ${REV:0:12}" unv.out
chk "an unversioned release is titled by its rev" $? 0
grep -q 'channel: unversioned' unv.out
chk "an unversioned release is announced as its own channel" $? 0
grep -q 'does not take Latest' unv-out/release-notes.md
chk "the unversioned body says it does not take Latest" $? 0
grep -Fq "SNALS_REV=\"$REV\"" unv-out/release-notes.md
chk "an unversioned release pins the full rev" $? 0
grep -q '## Changes' unv-out/release-notes.md
chk "the generated body carries a change list" $? 0

# 3c. --notes-file: hand-written notes are an input file. A missing or
#     empty one is refused before anything is built, and a valid one
#     replaces the generated body as-is.
bash "$PUB" HEAD --dry-run --out notes-miss-out --notes-file notes-missing.md > notes-miss.out 2>&1
chk "--notes-file rejects a missing file" $? 1
grep -q -- '--notes-file does not exist' notes-miss.out
chk "the missing notes file is named" $? 0
: > notes-empty.md
bash "$PUB" HEAD --dry-run --out notes-empty-out --notes-file notes-empty.md > notes-empty.out 2>&1
chk "--notes-file rejects an empty file" $? 1
grep -q -- '--notes-file is empty' notes-empty.out
chk "the empty notes file is named" $? 0
printf 'Hand-written notes.\n' > notes.md
bash "$PUB" HEAD --dry-run --out notes-out --notes-file notes.md > notes-ok.out 2>&1
chk "--notes-file accepts a hand-written body" $? 0
cmp -s notes.md notes-out/release-notes.md
chk "the hand-written body is used unchanged" $? 0

# 3e. --notes-head: hand-written sections land between the upgrade steps
#     and the change list of the generated body. A missing or empty head
#     is refused, and it cannot combine with --notes-file.
printf '## Highlights\n\n- Head line.\n' > notes-head.md
bash "$PUB" HEAD --version v9.9.9 --dry-run --out head-out --notes-head notes-head.md > head-ok.out 2>&1
chk "--notes-head builds with generated notes" $? 0
grep -q '## Highlights' head-out/release-notes.md
chk "the head section is in the body" $? 0
upgrade_line="$(grep -n '## Upgrade' head-out/release-notes.md | head -n1 | cut -d: -f1)"
head_line="$(grep -n '## Highlights' head-out/release-notes.md | head -n1 | cut -d: -f1)"
changes_line="$(grep -n '## Changes' head-out/release-notes.md | head -n1 | cut -d: -f1)"
((upgrade_line < head_line && head_line < changes_line))
chk "the head sits between upgrade and changes" $? 0
bash "$PUB" HEAD --dry-run --out head-miss-out --notes-head notes-head-missing.md > head-miss.out 2>&1
chk "--notes-head rejects a missing file" $? 1
: > notes-head-empty.md
bash "$PUB" HEAD --dry-run --out head-empty-out --notes-head notes-head-empty.md > head-empty.out 2>&1
chk "--notes-head rejects an empty file" $? 1
bash "$PUB" HEAD --dry-run --out head-both-out --notes-file notes.md --notes-head notes-head.md > head-both.out 2>&1
chk "--notes-file and --notes-head cannot combine" $? 1

# 3d. the change list spans the version, not the candidates. A synthetic
#     repo carries a candidate and a stable release of the previous version
#     (v0.1.0-rc.1, v0.1.0), then v0.2.0-rc.1 and v0.2.0-rc.2: a v0.2.0 body
#     starts at v0.1.0, a v0.2.0-rc.1 body also starts at v0.1.0 (a candidate
#     does not outrank the stable release), and v0.2.0-rc.3 starts at
#     v0.2.0-rc.2. The Since line names the anchor's commit, not the rev being
#     published.
mkdir -p tagsrepo
cp -R dist/. tagsrepo/
mkdir -p tagsrepo/scripts
cp "$PUB" tagsrepo/scripts/
mkdir -p tagsrepo/cli
cp "$ROOT/cli/dist-assemble.sh" tagsrepo/cli/
git -C tagsrepo init -q
git -C tagsrepo add -A
git -C tagsrepo -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false commit -q --no-verify -m "start"
git -C tagsrepo -c user.name=snails -c user.email=snails@test -c commit.gpgsign=false tag v0.1.0-rc.1
git -C tagsrepo -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false commit -q --no-verify --allow-empty -m "second"
git -C tagsrepo -c user.name=snails -c user.email=snails@test -c commit.gpgsign=false tag v0.1.0
v010_rev="$(git -C tagsrepo rev-parse --short=12 'v0.1.0^{commit}')"
git -C tagsrepo -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false commit -q --no-verify --allow-empty -m "third"
git -C tagsrepo -c user.name=snails -c user.email=snails@test -c commit.gpgsign=false tag v0.2.0-rc.1
rc1_rev="$(git -C tagsrepo rev-parse HEAD)"
git -C tagsrepo -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false commit -q --no-verify --allow-empty -m "fourth"
git -C tagsrepo -c user.name=snails -c user.email=snails@test -c commit.gpgsign=false tag v0.2.0-rc.2
bash tagsrepo/scripts/publish-dist.sh HEAD --version v0.2.0 --dry-run --out tags-stable > tags-stable.out 2>&1
chk "a stable body builds in a tagged repo" $? 0
grep -q 'Since `v0.1.0`' tags-stable/release-notes.md
chk "a stable body starts at the previous version" $? 0
grep -q "Since \`v0.1.0\` (\`$v010_rev\`)" tags-stable/release-notes.md
chk "the Since line names the anchor's commit" $? 0
grep -Fq '**Full Changelog**: [v0.1.0...v0.2.0](https://github.com/snails-rb/snails/compare/v0.1.0...v0.2.0)' tags-stable/release-notes.md
chk "a stable body closes with the GitHub compare link" $? 0
! grep -q 'Releases are immutable' tags-stable/release-notes.md
chk "the body carries no internal release policy" $? 0
bash tagsrepo/scripts/publish-dist.sh "$rc1_rev" --version v0.2.0-rc.1 --dry-run --out tags-rc-first > tags-rc-first.out 2>&1
chk "a candidate body builds from its rev" $? 0
grep -q 'Since `v0.1.0`' tags-rc-first/release-notes.md
chk "a candidate starts at the previous stable release" $? 0
bash tagsrepo/scripts/publish-dist.sh HEAD --version v0.2.0-rc.3 --dry-run --out tags-rc > tags-rc.out 2>&1
chk "a prerelease body builds in a tagged repo" $? 0
grep -q 'Since `v0.2.0-rc.2`' tags-rc/release-notes.md
chk "a prerelease body starts at the previous candidate" $? 0
grep -Fq '**Full Changelog**: [v0.2.0-rc.2...v0.2.0-rc.3](https://github.com/snails-rb/snails/compare/v0.2.0-rc.2...v0.2.0-rc.3)' tags-rc/release-notes.md
chk "a prerelease body closes with the compare link between candidates" $? 0

# 3e. a stable release older than a published one is refused: it would take
#     Latest and move the recommended install backwards. Edge releases stay
#     open for older content, so the check is dry-run too. The comparison is
#     against stable tags only — a candidate does not hold Latest.
git -C tagsrepo -c user.name=snails -c user.email=snails@test -c commit.gpgsign=false tag v0.2.0
bash tagsrepo/scripts/publish-dist.sh HEAD --version v0.1.1 --dry-run --out tags-old > tags-old.out 2>&1
chk "a stable release older than a published one is refused" $? 1
grep -q 'is older than the published v0.2.0' tags-old.out
chk "the refusal names the newer version" $? 0
grep -q 'drop --version for an unversioned release' tags-old.out
chk "the refusal names the unversioned alternative" $? 0
bash tagsrepo/scripts/publish-dist.sh HEAD --dry-run --out tags-unv > tags-unv.out 2>&1
chk "an unversioned publish of the same rev is allowed" $? 0
grep -q 'channel: unversioned' tags-unv.out
chk "the allowed publish is announced as unversioned" $? 0
tags_rev="$(git -C tagsrepo rev-parse HEAD)"
grep -Fq "**Full Changelog**: [v0.2.0...rev-$tags_rev](https://github.com/snails-rb/snails/compare/v0.2.0...rev-$tags_rev)" tags-unv/release-notes.md
chk "an unversioned body closes with the compare link to its rev tag" $? 0

# 3c. version tags are immutable: neither a local tag nor one already
#     on origin may be reused. A synthetic checkout with an origin (a
#     bare clone) exercises both refusals before any gh call.
mkdir -p fakev/scripts fakev/cli
cp "$PUB" fakev/scripts/
cp "$ROOT/cli/semver.sh" fakev/cli/
cp "$ROOT/cli/dist-assemble.sh" fakev/cli/
git -C fakev init -q
git -C fakev add -A
git -C fakev -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false commit -q --no-verify -m "dist rev"
git init -q --bare fakev-origin
git -C fakev remote add origin "$PWD/fakev-origin"
git -C fakev -c user.name=snails -c user.email=snails@test \
  -c commit.gpgsign=false push -q origin HEAD:main
git -C fakev tag v1.2.3
bash fakev/scripts/publish-dist.sh HEAD --version v1.2.3 --out fakev-out > fakev-local.out 2>&1
chk "an existing local version tag is refused" $? 1
grep -q 'tag v1.2.3 already exists — version tags are immutable' fakev-local.out
chk "the local tag reuse is named" $? 0
# The remote-only case: push the tag, then drop the local ref, so only
# origin still carries v1.2.3.
git -C fakev push -q origin refs/tags/v1.2.3
git -C fakev tag -d v1.2.3 >/dev/null
bash fakev/scripts/publish-dist.sh HEAD --version v1.2.3 --out fakev-out > fakev-remote.out 2>&1
chk "a version tag already on origin is refused" $? 1
grep -q 'tag v1.2.3 already exists on origin' fakev-remote.out
chk "the remote tag reuse is named" $? 0

# 4. dist-mode `new`: an installed dist has no .git. An unversioned dist
#    falls back to its REV file — the edge channel.
bash dist/bin/snails new demo > new.out 2>&1
chk "dist-mode new scaffolds a project" $? 0
grep -q "^SNALS_REV=\"$REV\"$" demo/pins.toml
chk "an unversioned dist records its rev as the pin" $? 0
grep -q "^SPINEL_REV=\"$SPINEL_REV\"$" demo/pins.toml
chk "new records the dist's declared spinel rev" $? 0
grep -q '^SNALS_SOURCE="pin"$' demo/pins.toml
chk "new records the dist source as pin" $? 0
[[ -f demo/config/database.rb && ! -e demo/$SNAILS_VENDOR_DIR/database.rb && ! -e demo/boot.rb && -f demo/$SNAILS_VENDOR_DIR/boot.rb && -f demo/$SNAILS_VENDOR_DIR/boot/all.rb && -f demo/config/boot.rb && ! -e demo/app/controllers/snails/health_controller.rb && -f demo/$SNAILS_VENDOR_DIR/snails/health_controller.rb ]]
chk "new stamps the database configuration and vendors the dist core + scaffold (boot and health in core)" $? 0
grep -q "^  VERSION = \"$REV\"$" demo/$SNAILS_VENDOR_DIR/snails/version.rb
chk "new keeps the dist version metadata" $? 0
grep -q 'def self.up_path' demo/gen/route_helpers.rb
chk "new reads the route table through the pinned parser" $? 0

# The distribution-mode pin declaration gate: the distribution's own
# revision is always usable, and the SPINEL_REV a fresh project records equals
# the revision the distribution's own pins file declares (read locally, with
# no network).
bash dist/bin/snails verify-pins demo > vp.out 2>&1
chk "dist-mode verify-pins passes on a fresh project" $? 0
grep -q 'pins ok' vp.out
chk "the dist-mode ok line is printed" $? 0

# 4b. a versioned dist pins its release version. The version is the
#     release channel, and `new` resolves it locally from the dist's own
#     stamped metadata — no API call. The prerelease asset keeps this
#     version distinct from the fake release pin resolved in section 7.
mkdir vdist
tar -xzf "ver-rc-out/snails-dist-v9.9.9-rc.1.tar.gz" -C vdist
grep -q '^  VERSION = "v9.9.9-rc.1"$' vdist/runtime/snails/version.rb
chk "the versioned dist carries its release version" $? 0
bash vdist/bin/snails new vdemo > vnew.out 2>&1
chk "a versioned dist scaffolds a project" $? 0
grep -q '^SNALS_REV="v9.9.9-rc.1"$' vdemo/pins.toml
chk "new records the dist release version as the pin" $? 0
grep -q "^SPINEL_REV=\"$SPINEL_REV\"$" vdemo/pins.toml
chk "the version pin keeps the dist's spinel rev" $? 0
grep -q '^SNALS_SOURCE="pin"$' vdemo/pins.toml
chk "the version pin keeps the dist source" $? 0
grep -q '^  VERSION = "v9.9.9-rc.1"$' vdemo/$SNAILS_VENDOR_DIR/snails/version.rb
chk "the vendored metadata names the release version" $? 0
grep -q "^  REV = \"$REV\"$" vdemo/$SNAILS_VENDOR_DIR/snails/version.rb
chk "the vendored metadata keeps the packaged rev" $? 0
vdist/bin/snails verify-pins vdemo > vvp.out 2>&1
chk "the version pin verifies against the dist itself" $? 0
grep -q 'pins ok (spinel='"$SPINEL_REV"' snails=v9.9.9-rc.1)' vvp.out
chk "the ok line shows the declared version" $? 0

# 4c. the CLI/pin gate: a release CLI stops when the app pins a newer
#     version, before the app-target layout check, and names the running
#     CLI, the pin, and the install command. A matching or older pin passes;
#     an unstamped dist (its version is a rev) has no order and skips the
#     comparison. The pin values need no published release because the gate
#     reads the declaration, not the release.
mk_gate_app() {
  local dir="$1" pin="$2"
  mkdir -p "$dir/config"
  printf 'require_relative "../%s/database/sqlite"\n' "$SNAILS_VENDOR_DIR" > "$dir/config/database.rb"
  printf 'SPINEL_REV="abc1234"\nSNALS_REV="%s"\n' "$pin" > "$dir/pins.toml"
}
mk_gate_app gate-old v9.9.9-rc.2
vdist/bin/snails harness dev gate-old > gate.out 2>&1
chk "a CLI older than the pin stops before the build" $? 1
grep -q "pins.toml requires snails v9.9.9-rc.2 or newer, but this CLI is v9.9.9-rc.1" gate.out
chk "the stop names the requirement and the running version" $? 0
if grep -q "$WORK/vdist/bin/snails" gate.out; then stop_path=1; else stop_path=0; fi
chk "the default stop keeps the binary path out" "$stop_path" 0
grep -q -- '--version v9.9.9-rc.2' gate.out
chk "the stop names the install command" $? 0
if grep -q 'no test/ under' gate.out; then layout_hint=1; else layout_hint=0; fi
chk "the layout hint waits behind the version mismatch" "$layout_hint" 0

GIT_DOWN="http://127.0.0.1:9/api"
DIST_DOWN="http://127.0.0.1:9"
SNAILS_GIT_BASE_URL="$GIT_DOWN" SNAILS_DIST_BASE_URL="$DIST_DOWN" \
  vdist/bin/snails doctor gate-old > gate-doctor.out 2>&1
chk "doctor fails an older CLI" $? 1
grep -q 'fail  CLI v9.9.9-rc.1 is older than the pin v9.9.9-rc.2' gate-doctor.out
chk "doctor names the two versions" $? 0
grep -q '        install it with:' gate-doctor.out
chk "doctor names the install line" $? 0
SNAILS_GIT_BASE_URL="$GIT_DOWN" SNAILS_DIST_BASE_URL="$DIST_DOWN" \
  vdist/bin/snails doctor --verbose gate-old > gate-doctor-v.out 2>&1 || true
grep -q "running CLI: $WORK/vdist/bin/snails" gate-doctor-v.out
chk "doctor --verbose names the running path" $? 0

vdist/bin/snails doctor vdemo > gate-same.out 2>&1
chk "doctor passes the CLI that matches the pin" $? 0
grep -q 'ok    CLI matches the pin (v9.9.9-rc.1)' gate-same.out
chk "doctor reports the match" $? 0

mk_gate_app gate-newer v9.9.8
SNAILS_GIT_BASE_URL="$GIT_DOWN" SNAILS_DIST_BASE_URL="$DIST_DOWN" \
  vdist/bin/snails doctor gate-newer > gate-newer.out 2>&1 || true
grep -q 'ok    CLI v9.9.9-rc.1 is newer than the pin v9.9.8' gate-newer.out
chk "doctor reports the newer CLI" $? 0

mk_gate_app gate-skip v9.9.9-rc.1
SNAILS_GIT_BASE_URL="$GIT_DOWN" SNAILS_DIST_BASE_URL="$DIST_DOWN" \
  dist/bin/snails doctor gate-skip > gate-skip.out 2>&1 || true
grep -q 'skip  CLI version vs pin' gate-skip.out
chk "doctor skips an unstamped dist" $? 0

# 5. serve the release layout locally: a dist for a synthetic rev (its
#    REV rewritten), plus a rev whose checksum sidecar is wrong. FAKE2
#    also serves its pins.toml as a release asset — an installed CLI reads
#    the pair record from the release, not from a source tree.
FAKE="$(printf 'a%.0s' {1..40})"
BAD="$(printf 'b%.0s' {1..40})"
NOPUB="$(printf 'c%.0s' {1..40})"
FAKE2="$(printf 'd%.0s' {1..40})"
cp -R dist fakesrc
printf '%s\n' "$FAKE" > fakesrc/REV
awk -v version="$FAKE" -v rev="$FAKE" '
  /^[[:space:]]*VERSION = / { print "  VERSION = \"" version "\""; next }
  /^[[:space:]]*REV = /     { print "  REV = \"" rev "\""; next }
  { print }
' fakesrc/runtime/snails/version.rb > fakesrc/runtime/snails/version.rb.tmp
mv fakesrc/runtime/snails/version.rb.tmp fakesrc/runtime/snails/version.rb
mkdir -p "serve/rev-$FAKE" "serve/rev-$BAD"
tar -czf "serve/rev-$FAKE/snails-dist-$FAKE.tar.gz" -C fakesrc .
(cd "serve/rev-$FAKE" && sha256sum "snails-dist-$FAKE.tar.gz" > "snails-dist-$FAKE.tar.gz.sha256")
cp "serve/rev-$FAKE/snails-dist-$FAKE.tar.gz" "serve/rev-$BAD/snails-dist-$BAD.tar.gz"
printf '%064d  %s\n' 0 "snails-dist-$BAD.tar.gz" > "serve/rev-$BAD/snails-dist-$BAD.tar.gz.sha256"
cp -R dist fakesrc2
printf '%s\n' "$FAKE2" > fakesrc2/REV
awk -v version="$FAKE2" -v rev="$FAKE2" '
  /^[[:space:]]*VERSION = / { print "  VERSION = \"" version "\""; next }
  /^[[:space:]]*REV = /     { print "  REV = \"" rev "\""; next }
  { print }
' fakesrc2/runtime/snails/version.rb > fakesrc2/runtime/snails/version.rb.tmp
mv fakesrc2/runtime/snails/version.rb.tmp fakesrc2/runtime/snails/version.rb
mkdir -p "serve/rev-$FAKE2"
tar -czf "serve/rev-$FAKE2/snails-dist-$FAKE2.tar.gz" -C fakesrc2 .
(cd "serve/rev-$FAKE2" && sha256sum "snails-dist-$FAKE2.tar.gz" > "snails-dist-$FAKE2.tar.gz.sha256")
printf 'SPINEL_REV="abc1234"\n' > "serve/rev-$FAKE2/pins.toml"

DIST_PORT="${DIST_PORT:-8391}"
(cd serve && exec python3 "$ROOT/scripts/fixtures/api-server.py" "$DIST_PORT" >/dev/null 2>&1) &
SERVER_PID=$!
for _ in {1..25}; do
  curl -fsS -o /dev/null "http://127.0.0.1:$DIST_PORT/rev-$FAKE/snails-dist-$FAKE.tar.gz.sha256" 2>/dev/null && break
  sleep 0.2
done
curl -fsS -o /dev/null "http://127.0.0.1:$DIST_PORT/rev-$FAKE/snails-dist-$FAKE.tar.gz.sha256"
chk "the local dist server is ready" $? 0

# 6. dist-mode sync fetches a pin that is not the dist's own rev: verified
#    download, cache, and the vendored bytes come from the fetched dist.
cat > fapp-pins.toml <<CONF
SPINEL_REV="1d26ef6"
SNALS_REV="$FAKE"
CONF
mk_contract_app fapp
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" dist/bin/snails sync fapp --pins fapp-pins.toml > fetch.out 2> fetch.err
chk "dist-mode sync fetches the pinned rev" $? 0
grep -q "fetching dist $FAKE" fetch.err
chk "the fetch is announced" $? 0
grep -q "\[snails\] dist $FAKE cached" fetch.err
chk "the fetched dist is reported" $? 0
if grep -q 'snails/dist' fetch.err; then cache_on_err=1; else cache_on_err=0; fi
chk "the cache path stays out of the default report" "$cache_on_err" 0
grep -q "\[snails\] fapp synced (core ${FAKE:0:7}, spinel 1d26ef6)" fetch.out
chk "the result line names the vendored core" $? 0
[[ -f "$XDG_CACHE_HOME/snails/dist/$FAKE/REV" && "$(cat "$XDG_CACHE_HOME/snails/dist/$FAKE/REV")" == "$FAKE" ]]
chk "the fetched dist lands in the per-rev cache" $? 0
diff -r "$XDG_CACHE_HOME/snails/dist/$FAKE/runtime" fapp/$SNAILS_VENDOR_DIR >/dev/null
chk "the vendored core is the fetched dist's core" $? 0
grep -q "^  VERSION = \"$FAKE\"$" fapp/$SNAILS_VENDOR_DIR/snails/version.rb
chk "sync stamps the fetched version" $? 0
grep -q "^  REV = \"$FAKE\"$" fapp/$SNAILS_VENDOR_DIR/snails/version.rb
chk "sync stamps the fetched revision" $? 0

# --verbose names the cache path the default report omits; clear the
# cache first so the fetch path prints again.
rm -rf "$XDG_CACHE_HOME/snails/dist/$FAKE"
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" dist/bin/snails sync fapp --pins fapp-pins.toml --verbose > fetchv.out 2> fetchv.err
chk "a verbose dist sync refetches" $? 0
grep -q "dist $FAKE -> $XDG_CACHE_HOME/snails/dist/$FAKE (cache)" fetchv.err
chk "--verbose names the cache path" $? 0

# 7. verify-pin in dist mode checks publication.
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" dist/bin/snails verify-pin "$FAKE" > vp.out 2>&1
chk "verify-pin: a published rev is usable" $? 0
grep -q "is published" vp.out
chk "verify-pin names the publication" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" dist/bin/snails verify-pin "$NOPUB" >/dev/null 2>&1
chk "verify-pin: an unpublished rev fails" $? 1
dist/bin/snails verify-pin "$REV" > vp-own.out 2>&1
chk "verify-pin: the dist's own rev is usable offline" $? 0
grep -q "own rev" vp-own.out
chk "verify-pin names the own rev" $? 0

# 7b. verify-pins in dist mode reads the PINNED rev's pair record: a rev
#     that is not this dist's and not cached fetches the release's
#     pins.toml asset, and a mismatch names the declared rev.
cat > papp-pins.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="$FAKE2"
CONF
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pins --pins papp-pins.toml > pair.out 2>&1
chk "dist-mode verify-pins fetches the pinned rev's record" $? 0
grep -q 'pins ok (spinel=abc1234' pair.out
chk "the fetched record is the one checked" $? 0

cat > papp-bad.toml <<CONF
SPINEL_REV="deadbee"
SNALS_REV="$FAKE2"
CONF
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pins --pins papp-bad.toml > pair-bad.out 2>&1
chk "dist-mode verify-pins fails a mismatched pair" $? 1
grep -q '(abc1234)' pair-bad.out
chk "the dist-mode mismatch names the declared rev" $? 0

# The declaration format gate is mode-independent: an abbreviated
# SNALS_REV is refused before dist resolution runs, with the same repair.
cat > papp-abbrev.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="${FAKE2:0:7}"
CONF
dist/bin/snails verify-pins --pins papp-abbrev.toml > pair-abbrev.out 2>&1
chk "dist-mode verify-pins fails an abbreviated SNALS_REV" $? 1
grep -q 'is not a full 40-hex rev' pair-abbrev.out
chk "the dist-mode abbreviated pin is named" $? 0
grep -q "run 'git rev-parse ${FAKE2:0:7}'" pair-abbrev.out
chk "the dist-mode repair names the expand command" $? 0

# The release channel in dist mode: a vX.Y.Z pin resolves through the
# release repository's tag. That repository is the source repository, so
# the tag points at the rev itself — annotated here, resolved through the
# tag object; a lightweight tag is read as its commit directly.
mkdir -p serve/api/git/ref/tags serve/api/git/tags
TAGOBJ="$(printf 'e%.0s' {1..40})"
printf '{"ref":"refs/tags/v9.9.9","object":{"sha":"%s","type":"tag"}}\n' "$TAGOBJ" \
  > serve/api/git/ref/tags/v9.9.9
printf '{"tag":"v9.9.9","message":"snails v9.9.9","object":{"sha":"%s","type":"commit"}}\n' "$FAKE2" \
  > "serve/api/git/tags/$TAGOBJ"
printf '{"ref":"refs/tags/v9.9.10","object":{"sha":"%s","type":"commit"}}\n' "$FAKE2" \
  > serve/api/git/ref/tags/v9.9.10
cat > papp-version.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.9"
CONF
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pins --pins papp-version.toml > pair-version.out 2>&1
chk "dist-mode verify-pins resolves a vX.Y.Z pin" $? 0
grep -q 'pins ok (spinel=abc1234 snails=v9.9.9)' pair-version.out
chk "the dist ok line shows the declared version" $? 0
[[ -f "$XDG_CACHE_HOME/snails/dist/versions/v9.9.9" && "$(cat "$XDG_CACHE_HOME/snails/dist/versions/v9.9.9")" == "$FAKE2" ]]
chk "a resolved version is recorded in the local map" $? 0
# A lightweight tag names its commit directly, with no tag object read.
cat > papp-light.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.10"
CONF
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pins --pins papp-light.toml > pair-light.out 2>&1
chk "dist-mode verify-pins resolves a lightweight tag" $? 0
grep -q 'pins ok (spinel=abc1234 snails=v9.9.10)' pair-light.out
chk "the lightweight tag's version is shown" $? 0
# Version tags are immutable, so the map is the answer: a dead API base
# still resolves the pin.
SNAILS_GIT_BASE_URL="http://127.0.0.1:9/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pins --pins papp-version.toml > pair-version-cache.out 2>&1
chk "the local map resolves a version without the API" $? 0
grep -q 'pins ok (spinel=abc1234 snails=v9.9.9)' pair-version-cache.out
chk "the cached resolution keeps the declared version in the ok line" $? 0

# A version tag the API does not know fails with a clear error and the tag
# repair.
cat > papp-noversion.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v0.0.0"
CONF
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
  dist/bin/snails verify-pins --pins papp-noversion.toml > pair-noversion.out 2>&1
chk "dist-mode verify-pins fails an unknown vX.Y.Z" $? 1
grep -q 'names no release tag v0.0.0' pair-noversion.out
chk "the dist-mode unknown version names the tag" $? 0

# 7c. version-keyed releases: a version release carries its assets under
#     the version tag, so an rc and its stable can name the same commit
#     with separate artifacts. A version published before the transition
#     keeps the rev release as its fallback. A mis-stamped asset is
#     refused instead of cached, and the two versions keep separate caches.
FAKE3="$(printf 'f%.0s' {1..40})"
FAKE4="$(printf '1%.0s' {1..40})"
seed_toolchain abc1234
mk_release_artifact() {
  local dest="$1" rev="$2" version="$3"
  rm -rf "$dest"
  cp -R dist "$dest"
  printf '%s\n' "$rev" > "$dest/REV"
  printf 'SPINEL_REV="abc1234"\n' > "$dest/pins.toml"
  awk -v version="$version" -v rev="$rev" '
    /^[[:space:]]*VERSION = / { print "  VERSION = \"" version "\""; next }
    /^[[:space:]]*REV = /     { print "  REV = \"" rev "\""; next }
    { print }
  ' "$dest/runtime/snails/version.rb" > "$dest/runtime/snails/version.rb.tmp"
  mv "$dest/runtime/snails/version.rb.tmp" "$dest/runtime/snails/version.rb"
}
serve_release() {
  local dir="$1" asset="$2" source="$3"
  mkdir -p "serve/$dir"
  cp "$source/pins.toml" "serve/$dir/pins.toml"
  tar -czf "serve/$dir/$asset" -C "$source" .
  (cd "serve/$dir" && sha256sum "$asset" > "$asset.sha256")
}
tag_commit() {
  local tag="$1" rev="$2"
  mkdir -p serve/api/git/ref/tags
  printf '{"ref":"refs/tags/%s","object":{"sha":"%s","type":"commit"}}\n' "$tag" "$rev" > "serve/api/git/ref/tags/$tag"
}
mk_release_artifact vsrc-rc "$FAKE3" "v9.9.11-rc.2"
mk_release_artifact vsrc-stable "$FAKE3" "v9.9.11"
mk_release_artifact vsrc-mis "$FAKE3" "$FAKE3"
mk_release_artifact vsrc-legacy "$FAKE4" "v9.9.13"
serve_release "v9.9.11-rc.2" "snails-dist-v9.9.11-rc.2.tar.gz" vsrc-rc
serve_release "v9.9.11" "snails-dist-v9.9.11.tar.gz" vsrc-stable
serve_release "v9.9.12" "snails-dist-v9.9.12.tar.gz" vsrc-mis
serve_release "rev-$FAKE4" "snails-dist-$FAKE4.tar.gz" vsrc-legacy
tag_commit v9.9.11-rc.2 "$FAKE3"
tag_commit v9.9.11 "$FAKE3"
tag_commit v9.9.12 "$FAKE3"
tag_commit v9.9.13 "$FAKE4"

cat > vpin-stable.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.11"
CONF
cat > vpin-rc.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.11-rc.2"
CONF
cat > vpin-legacy.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.13"
CONF
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pin vpin-stable.toml > vpin-stable.out 2>&1
chk "a version pin is published under its version tag" $? 0
grep -q 'usable (release v9.9.11)' vpin-stable.out
chk "the version release tag is named" $? 0
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pin vpin-rc.toml > vpin-rc.out 2>&1
chk "an rc pin is published under its own version tag" $? 0
grep -q 'usable (release v9.9.11-rc.2)' vpin-rc.out
chk "the rc release tag is named" $? 0
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pin vpin-legacy.toml > vpin-legacy.out 2>&1
chk "a previous version falls back to its rev release" $? 0
grep -q "usable (release rev-$FAKE4)" vpin-legacy.out
chk "the legacy fallback names the rev release" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pin "$FAKE3" > vpin-edge.out 2>&1
chk "a versioned commit has no rev-release edge pin" $? 1
grep -q 'this is an edge pin' vpin-edge.out
chk "the edge refusal is named" $? 0

cat > sapp-rc.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.11-rc.2"
CONF
mk_contract_app sapp-rc
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails sync sapp-rc --pins sapp-rc.toml > sapp-rc.out 2> sapp-rc.err
chk "an rc pin syncs from its version release" $? 0
grep -q 'VERSION = "v9.9.11-rc.2"' sapp-rc/$SNAILS_VENDOR_DIR/snails/version.rb
chk "the vendored rc keeps its version" $? 0
grep -q "REV = \"$FAKE3\"" sapp-rc/$SNAILS_VENDOR_DIR/snails/version.rb
chk "the vendored rc keeps its revision" $? 0
[[ -f "$XDG_CACHE_HOME/snails/dist/v9.9.11-rc.2/REV" ]]
chk "the rc caches under its version" $? 0

cat > sapp-stable.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.11"
CONF
mk_contract_app sapp-stable
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails sync sapp-stable --pins sapp-stable.toml > sapp-stable.out 2> sapp-stable.err
chk "the stable pin syncs at the same commit" $? 0
grep -q 'VERSION = "v9.9.11"' sapp-stable/$SNAILS_VENDOR_DIR/snails/version.rb
chk "the vendored stable keeps its version" $? 0
[[ -f "$XDG_CACHE_HOME/snails/dist/v9.9.11/REV" ]]
chk "the stable caches under its version" $? 0
if cmp -s "$XDG_CACHE_HOME/snails/dist/v9.9.11-rc.2/runtime/snails/version.rb" \
          "$XDG_CACHE_HOME/snails/dist/v9.9.11/runtime/snails/version.rb"; then
  same_cache=1
else
  same_cache=0
fi
chk "two versions at one revision keep separate cache entries" "$same_cache" 0

cat > sapp-legacy.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.13"
CONF
mk_contract_app sapp-legacy
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails sync sapp-legacy --pins sapp-legacy.toml > sapp-legacy.out 2> sapp-legacy.err
chk "a previous version syncs through the rev-release fallback" $? 0
grep -q 'VERSION = "v9.9.13"' sapp-legacy/$SNAILS_VENDOR_DIR/snails/version.rb
chk "the legacy artifact keeps its version" $? 0
[[ -f "$XDG_CACHE_HOME/snails/dist/v9.9.13/REV" ]]
chk "the legacy version caches under its version" $? 0

cat > sapp-mis.toml <<CONF
SPINEL_REV="abc1234"
SNALS_REV="v9.9.12"
CONF
mk_contract_app sapp-mis
SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails sync sapp-mis --pins sapp-mis.toml > sapp-mis.out 2>&1
chk "a mis-stamped version asset fails the sync" $? 1
grep -q 'mis-stamped' sapp-mis.out
chk "the mis-stamped asset is named" $? 0
[[ ! -e "$XDG_CACHE_HOME/snails/dist/v9.9.12" ]]
chk "no cache entry survives a mis-stamped asset" $? 0

SNAILS_GIT_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
  dist/bin/snails verify-pins --pins sapp-stable.toml > sapp-vp.out 2>&1
chk "dist-mode verify-pins reads a version release's pins.toml" $? 0
grep -q 'pins ok (spinel=abc1234 snails=v9.9.11)' sapp-vp.out
chk "the version release's record is the one checked" $? 0

# 8. clear failures: a checksum mismatch leaves no cache, an abbreviated
#    pin cannot resolve in dist mode.
cat > bapp-pins.toml <<CONF
SPINEL_REV="1d26ef6"
SNALS_REV="$BAD"
CONF
mk_contract_app bapp
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" dist/bin/snails sync bapp --pins bapp-pins.toml > bad.out 2>&1
chk "a checksum mismatch fails the sync" $? 1
grep -q "checksum mismatch" bad.out
chk "the mismatch is named" $? 0
[[ ! -e "$XDG_CACHE_HOME/snails/dist/$BAD" ]]
chk "no cache entry survives a mismatch" $? 0

cat > short-pins.toml <<CONF
SPINEL_REV="1d26ef6"
SNALS_REV="deadbee"
CONF
mk_contract_app sapp
dist/bin/snails sync sapp --pins short-pins.toml > short.out 2>&1
chk "an abbreviated pin fails in dist mode" $? 1
grep -q "full 40-hex" short.out
chk "the abbreviated pin is named" $? 0

# 9. install.sh: download, verify, unpack, symlink — and the same clear
#    failures as the fetch path.
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" SNAILS_HOME="$WORK/ihome" SNAILS_BIN_DIR="$WORK/ibin" \
  bash "$INSTALL" --rev "$FAKE" > inst.out 2> inst.err
chk "install.sh installs the dist" $? 0
grep -q "downloading dist $FAKE" inst.err
chk "the download progress is on stderr" $? 0
# install.sh prints this line on success, with the prefix the CLI message
# contract gives it — that script owns the string, this checks it arrived.
grep -q "\[snails\] dist $FAKE -> " inst.out
chk "the install result is on stdout" $? 0
if grep -q 'not on PATH' inst.out; then note_stdout=1; else note_stdout=0; fi
chk "the PATH note stays off stdout" "$note_stdout" 0
grep -q 'not on PATH' inst.err
chk "the PATH note is on stderr" $? 0
grep -q "tip: 'snails install-shim'" inst.err
chk "the install tip is on stderr" $? 0
[[ -f "$WORK/ihome/dist/$FAKE/REV" && "$(cat "$WORK/ihome/dist/$FAKE/REV")" == "$FAKE" ]]
chk "the dist lands under SNAILS_HOME" $? 0
[[ "$(readlink "$WORK/ibin/snails")" == "$WORK/ihome/dist/$FAKE/bin/snails" ]]
chk "the snails symlink points at the dist" $? 0
"$WORK/ibin/snails" help >/dev/null 2>&1
chk "the installed CLI runs" $? 0
"$WORK/ibin/snails" verify-scaffold "$WORK/fapp" >/dev/null 2>&1
chk "the symlinked CLI resolves its dist root" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" SNAILS_HOME="$WORK/ihome" SNAILS_BIN_DIR="$WORK/ibin" \
  bash "$INSTALL" --rev "$FAKE" > inst2.out 2>&1
chk "install.sh is idempotent" $? 0
grep -q "already installed" inst2.out
chk "the re-run is announced" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" SNAILS_HOME="$WORK/ihome3" SNAILS_BIN_DIR="$WORK/ibin3" \
  bash "$INSTALL" --rev "$FAKE" >/dev/null 2>&1
chk "install.sh --rev installs a named rev" $? 0

# 9a. A transient release-download failure is retried. The fixture answers
#     503 to the first two tarball requests, then serves it, so a single-shot
#     installer would fail here.
FLAKY_PORT="${FLAKY_PORT:-8395}"
(cd serve && FIXTURE_FAILURES=2 FIXTURE_FAIL_SUFFIX="snails-dist-$FAKE.tar.gz" \
  exec python3 "$ROOT/scripts/fixtures/api-server.py" "$FLAKY_PORT" >/dev/null 2>&1) &
FLAKY_PID=$!
for _ in {1..25}; do
  curl -fsS -o /dev/null "http://127.0.0.1:$FLAKY_PORT/__ready" 2>/dev/null && break
  sleep 0.2
done
curl -fsS -o /dev/null "http://127.0.0.1:$FLAKY_PORT/__ready"
chk "the flaky dist server is ready" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$FLAKY_PORT" SNAILS_HOME="$WORK/ihome-flaky" SNAILS_BIN_DIR="$WORK/ibin-flaky" \
  bash "$INSTALL" --rev "$FAKE" > inst-flaky.out 2> inst-flaky.err
chk "install.sh retries a transient download" $? 0
[[ -f "$WORK/ihome-flaky/dist/$FAKE/REV" ]]
chk "the retried dist lands under SNAILS_HOME" $? 0
kill "$FLAKY_PID" 2>/dev/null || true

SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" SNAILS_HOME="$WORK/ihome-bad" SNAILS_BIN_DIR="$WORK/ibin-bad" \
  bash "$INSTALL" --rev "$BAD" > inst-bad.out 2>&1
chk "install.sh refuses a checksum mismatch" $? 1
grep -q "checksum mismatch" inst-bad.out
chk "the install mismatch is named" $? 0
[[ ! -e "$WORK/ihome-bad/dist/$BAD" ]]
chk "no install survives a mismatch" $? 0
SNAILS_HOME="$WORK/ihome-short" SNAILS_BIN_DIR="$WORK/ibin-short" \
  bash "$INSTALL" --rev "deadbee" >/dev/null 2>&1
chk "install.sh refuses an abbreviated rev" $? 1

# The default install resolves Latest through the release page redirect, not
# the REST API. The local server turns a `latest` marker into a tag redirect;
# the API base is dead here, so a pass proves the API was not called. The feed
# carries a different tag, so a pass also proves the redirect wins.
mkdir -p serve/releases serve/releases-empty serve/releases-toolchain-latest
printf 'rev-%s\n' "$FAKE" > serve/releases/latest
cat > serve/releases.atom <<ATOM
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:media="http://search.yahoo.com/mrss/">
  <entry><id>tag:github.com,2008:Repository/123456/v9.9.11</id></entry>
</feed>
ATOM
cat > serve/releases-empty.atom <<ATOM
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry><id>tag:github.com,2008:Repository/123456/spinel-rev-0000000000000000000000000000000000000000</id></entry>
  <entry><id>tag:github.com,2008:Repository/123456/rev-$FAKE</id></entry>
</feed>
ATOM
printf 'spinel-rev-0000000000000000000000000000000000000000\n' > serve/releases-toolchain-latest/latest
cat > serve/releases-toolchain-latest.atom <<ATOM
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry><id>tag:github.com,2008:Repository/123456/rev-$FAKE</id></entry>
</feed>
ATOM
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:$DIST_PORT/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:9/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-latest" SNAILS_BIN_DIR="$WORK/ibin-latest" \
  bash "$INSTALL" > inst-latest.out 2>&1
chk "install.sh resolves Latest through the release page redirect" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-latest.out
chk "the redirect tag is installed" $? 0
! grep -q 'v9.9.11' inst-latest.out
chk "the feed tag does not win over the redirect" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:$DIST_PORT/releases-toolchain-latest" \
SNAILS_API_BASE_URL="http://127.0.0.1:9/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-latest-bad" SNAILS_BIN_DIR="$WORK/ibin-latest-bad" \
  bash "$INSTALL" > inst-latest-bad.out 2>&1
chk "install.sh ignores a non-dist tag in the Latest redirect" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-latest-bad.out
chk "the invalid redirect falls back to the feed" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:$DIST_PORT/releases-empty" \
SNAILS_API_BASE_URL="http://127.0.0.1:9/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-fresh" SNAILS_BIN_DIR="$WORK/ibin-fresh" \
  bash "$INSTALL" > inst-fresh.out 2>&1
chk "install.sh falls back to the feed with no stable release" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-fresh.out
chk "the feed fallback install is reported" $? 0
grep -q 'spinel-rev' inst-fresh.out
chk "the feed skips a toolchain release" $? 1

# A failed release-page lookup asks the API the same Latest question instead
# of reading the feed as "no stable release". The fixtures keep the fallback's
# tag filtering covered, and the feed here carries v9.9.11 so a pass proves
# the installer stayed on the Latest channel.
mkdir -p serve/api-latest/releases serve/api-latest-toolchain/releases serve/api-list-toolchain
printf '{"tag_name":"rev-%s"}\n' "$FAKE" > serve/api-latest/releases/latest
cat > serve/releases-broken.atom <<ATOM
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry><id>tag:github.com,2008:Repository/123456/v9.9.11</id></entry>
</feed>
ATOM
BROKEN_PORT="${BROKEN_PORT:-8393}"
(cd serve && FIXTURE_FAILURES=10 FIXTURE_FAIL_SUFFIX="releases-broken/latest" \
  exec python3 "$ROOT/scripts/fixtures/api-server.py" "$BROKEN_PORT" >/dev/null 2>&1) &
BROKEN_PID=$!
for _ in {1..25}; do
  curl -fsS -o /dev/null "http://127.0.0.1:$BROKEN_PORT/__ready" 2>/dev/null && break
  sleep 0.2
done
curl -fsS -o /dev/null "http://127.0.0.1:$BROKEN_PORT/__ready"
chk "the broken release-page server is ready" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:$BROKEN_PORT/releases-broken" \
SNAILS_API_BASE_URL="http://127.0.0.1:$DIST_PORT/api-latest" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-redirect-failed" SNAILS_BIN_DIR="$WORK/ibin-redirect-failed" \
  bash "$INSTALL" > inst-redirect-failed.out 2>&1
chk "a failed release-page lookup keeps the Latest channel" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-redirect-failed.out
chk "the API Latest is installed when the release page fails" $? 0
! grep -q 'v9.9.11' inst-redirect-failed.out
chk "the feed does not stand in for a failed release page" $? 0
kill "$BROKEN_PID" 2>/dev/null || true
printf '{"tag_name":"spinel-rev-0000000000000000000000000000000000000000"}\n' > serve/api-latest-toolchain/releases/latest
printf '[{"tag_name":"spinel-rev-0000000000000000000000000000000000000000"},{"tag_name":"rev-%s"}]\n' "$FAKE" > serve/api-latest-toolchain/list.json
printf '[{"tag_name":"spinel-rev-0000000000000000000000000000000000000000"}]\n' > serve/api-list-toolchain/releases
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:9/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:$DIST_PORT/api-latest" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-api-fallback" SNAILS_BIN_DIR="$WORK/ibin-api-fallback" \
  bash "$INSTALL" > inst-api-fallback.out 2>&1
chk "install.sh asks the API when the release page fails" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-api-fallback.out
chk "the API fallback install is reported" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:9/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:$DIST_PORT/api-latest-toolchain" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-latest-toolchain" SNAILS_BIN_DIR="$WORK/ibin-latest-toolchain" \
  bash "$INSTALL" > inst-latest-toolchain.out 2>&1
chk "install.sh falls back when Latest is a toolchain release" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-latest-toolchain.out
chk "the latest-toolchain fallback install is reported" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:9/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:$DIST_PORT/api-list-toolchain" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-none" SNAILS_BIN_DIR="$WORK/ibin-none" \
  bash "$INSTALL" > inst-none.out 2>&1
chk "install.sh refuses a channel with only toolchain releases" $? 1
grep -q 'could not find a dist release' inst-none.out
chk "the toolchain-only channel is named" $? 0

# Version installs: --version names the release tag, and Latest can be a
# version tag. The install directory and the asset name follow the version,
# so an rc and its stable at one commit never overwrite each other.
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-v" SNAILS_BIN_DIR="$WORK/ibin-v" \
  bash "$INSTALL" --version v9.9.11 > inst-v.out 2>&1
chk "install.sh --version installs a version release" $? 0
[[ -f "$WORK/ihome-v/dist/v9.9.11/REV" && "$(cat "$WORK/ihome-v/dist/v9.9.11/REV")" == "$FAKE3" ]]
chk "the version install lands under its version" $? 0
grep -q 'VERSION = "v9.9.11"' "$WORK/ihome-v/dist/v9.9.11/runtime/snails/version.rb"
chk "the version install carries its version" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-v" SNAILS_BIN_DIR="$WORK/ibin-v" \
  bash "$INSTALL" --version v9.9.11 > inst-v2.out 2>&1
chk "install.sh --version is idempotent" $? 0
grep -q 'already installed' inst-v2.out
chk "the version re-run is announced" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-v" SNAILS_BIN_DIR="$WORK/ibin-v" \
  bash "$INSTALL" --version v9.9.11-rc.2 > inst-vrc.out 2>&1
chk "install.sh --version installs an rc beside its stable" $? 0
[[ -d "$WORK/ihome-v/dist/v9.9.11" && -d "$WORK/ihome-v/dist/v9.9.11-rc.2" ]]
chk "the rc and stable coexist under one install root" $? 0
SNAILS_API_BASE_URL="http://127.0.0.1:$DIST_PORT/api" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-vlegacy" SNAILS_BIN_DIR="$WORK/ibin-vlegacy" \
  bash "$INSTALL" --version v9.9.13 > inst-vlegacy.out 2>&1
chk "install.sh --version falls back to a legacy rev release" $? 0
grep -q 'using legacy release' inst-vlegacy.out
chk "the legacy install names its release" $? 0
[[ -f "$WORK/ihome-vlegacy/dist/v9.9.13/REV" && "$(cat "$WORK/ihome-vlegacy/dist/v9.9.13/REV")" == "$FAKE4" ]]
chk "the legacy install lands under its version" $? 0
grep -q 'VERSION = "v9.9.13"' "$WORK/ihome-vlegacy/dist/v9.9.13/runtime/snails/version.rb"
chk "the legacy install carries its version" $? 0
mkdir -p serve/api-version-latest/releases
printf '{"tag_name":"v9.9.11"}\n' > serve/api-version-latest/releases/latest
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:9/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:$DIST_PORT/api-version-latest" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-vlatest" SNAILS_BIN_DIR="$WORK/ibin-vlatest" \
  bash "$INSTALL" > inst-vlatest.out 2>&1
chk "install.sh follows a version Latest through the API fallback" $? 0
grep -q '\[snails\] dist v9.9.11 -> ' inst-vlatest.out
chk "the version Latest install is reported" $? 0
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-vbad" SNAILS_BIN_DIR="$WORK/ibin-vbad" \
  bash "$INSTALL" --version v9.9.12 > inst-vbad.out 2>&1
chk "install.sh refuses a mis-stamped version asset" $? 1
grep -q 'mis-stamped' inst-vbad.out
chk "the mis-stamped install is named" $? 0
[[ ! -e "$WORK/ihome-vbad/dist/v9.9.12" ]]
chk "no version install survives a mis-stamped asset" $? 0
SNAILS_HOME="$WORK/ihome-both" SNAILS_BIN_DIR="$WORK/ibin-both" \
  bash "$INSTALL" --version v9.9.11 --rev "$FAKE" > inst-both.out 2>&1
chk "install.sh refuses both --version and --rev" $? 2
grep -q 'not both' inst-both.out
chk "the both-flags refusal is named" $? 0

# 9b. install.sh sends SNAILS_GITHUB_TOKEN to the REST API fallback. The
#     release page and feed are unreachable here, so only the API can answer;
#     the server refuses every request without the token.
TOKEN_PORT="${TOKEN_PORT:-8392}"
(cd serve && exec python3 "$ROOT/scripts/fixtures/api-server.py" "$TOKEN_PORT" expected-token >/dev/null 2>&1) &
TOKEN_PID=$!
for _ in {1..25}; do
  curl -fsS -H "Authorization: Bearer expected-token" -o /dev/null \
    "http://127.0.0.1:$TOKEN_PORT/api-latest/releases/latest" 2>/dev/null && break
  sleep 0.2
done
curl -fsS -H "Authorization: Bearer expected-token" -o /dev/null \
  "http://127.0.0.1:$TOKEN_PORT/api-latest/releases/latest"
chk "the token-gated dist server is ready" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:9/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:$TOKEN_PORT/api-latest" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_GITHUB_TOKEN=expected-token \
SNAILS_HOME="$WORK/ihome-token" SNAILS_BIN_DIR="$WORK/ibin-token" \
  bash "$INSTALL" > inst-token.out 2>&1
chk "install.sh resolves Latest with SNAILS_GITHUB_TOKEN" $? 0
grep -q "\[snails\] dist $FAKE -> " inst-token.out
chk "the token install is reported" $? 0
SNAILS_RELEASES_BASE_URL="http://127.0.0.1:9/releases" \
SNAILS_API_BASE_URL="http://127.0.0.1:$TOKEN_PORT/api-latest" \
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" \
SNAILS_HOME="$WORK/ihome-noheader" SNAILS_BIN_DIR="$WORK/ibin-noheader" \
  bash "$INSTALL" > inst-noheader.out 2>&1
chk "install.sh fails the release lookup without the token" $? 1
grep -q 'could not check the latest release' inst-noheader.out
chk "the missing token is reported as a latest lookup failure" $? 0
kill "$TOKEN_PID" 2>/dev/null || true
TOKEN_PID=""

# 10. the cache serves a repeat sync with the server gone.
kill "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
mk_contract_app fapp2
SNAILS_DIST_BASE_URL="http://127.0.0.1:$DIST_PORT" dist/bin/snails sync fapp2 --pins fapp-pins.toml > cached.out 2>&1
chk "a cached rev syncs without the server" $? 0
grep -q "fetching dist" cached.out
chk "no fetch happens on the cache hit" $? 1

echo "----"
echo "pass=$pass fail=$fail"
if ((fail > 0)); then
  exit 1
fi
exit 0
