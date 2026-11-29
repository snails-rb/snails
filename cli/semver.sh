# Version precedence for the release channel: the CLI pin gate (bin/snails)
# and the publish script (scripts/publish-dist.sh) share this comparator, so
# the tag a release picks and the pin a CLI accepts follow one rule.
#
# Sourced only — defines functions, executes nothing.
# shellcheck shell=bash

# semver_newer <a> <b> — true when the v-prefixed version <a> outranks <b>
# under SemVer precedence. Git's v:refname sort puts a release's candidates
# after it, so tag order cannot decide which version is newer. The numeric core
# is compared first; a release outranks its candidates; prerelease identifiers
# follow SemVer rules, where a numeric identifier compares as a number and
# outranks a non-numeric one.
semver_newer() {
  local a="${1#v}" b="${2#v}" a_core b_core a_pre="" b_pre=""
  if [[ $a == *-* ]]; then
    a_core="${a%%-*}"
    a_pre="${a#*-}"
  else
    a_core="$a"
  fi
  if [[ $b == *-* ]]; then
    b_core="${b%%-*}"
    b_pre="${b#*-}"
  else
    b_core="$b"
  fi

  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 <<< "$a_core"
  IFS=. read -r b1 b2 b3 <<< "$b_core"
  if ((10#$a1 > 10#$b1)); then return 0; fi
  if ((10#$a1 < 10#$b1)); then return 1; fi
  if ((10#$a2 > 10#$b2)); then return 0; fi
  if ((10#$a2 < 10#$b2)); then return 1; fi
  if ((10#$a3 > 10#$b3)); then return 0; fi
  if ((10#$a3 < 10#$b3)); then return 1; fi

  if [[ -z $a_pre && -z $b_pre ]]; then return 1; fi
  if [[ -z $a_pre ]]; then return 0; fi
  if [[ -z $b_pre ]]; then return 1; fi

  local -a a_ids b_ids
  IFS=. read -r -a a_ids <<< "$a_pre"
  IFS=. read -r -a b_ids <<< "$b_pre"
  local i x y
  local LC_ALL=C
  for ((i = 0; i < ${#a_ids[@]} && i < ${#b_ids[@]}; i++)); do
    x="${a_ids[i]}"
    y="${b_ids[i]}"
    if [[ $x =~ ^[0-9]+$ && $y =~ ^[0-9]+$ ]]; then
      if ((10#$x > 10#$y)); then return 0; fi
      if ((10#$x < 10#$y)); then return 1; fi
    elif [[ $x =~ ^[0-9]+$ ]]; then
      return 1
    elif [[ $y =~ ^[0-9]+$ ]]; then
      return 0
    elif [[ $x != "$y" ]]; then
      if [[ $x > $y ]]; then return 0; else return 1; fi
    fi
  done
  if ((${#a_ids[@]} > ${#b_ids[@]})); then return 0; fi
  return 1
}
