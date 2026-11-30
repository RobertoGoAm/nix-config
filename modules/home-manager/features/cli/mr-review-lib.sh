# mr-review-lib: what mr-review and mr-review-github share, put before each of
# them when they are built: the colouring of a show answer, and the progress
# kept per request for every screen that reviews it (Herdr's MRs tab, the
# phone's page).

# One side of a diff as a file of its own: the old side is its context and
# removed lines, the new side its context and added lines, hunks run on.
side() {
  awk -v keep="$1" '/^@@/ { next } substr($0, 1, 1) == " " || substr($0, 1, 1) == keep { print substr($0, 2) }'
}

# The line numbers one side of a diff shows, in diff order: the old side's
# context and removed lines, or the new side's context and added lines.
numbers() {
  awk -v keep="$1" '
    /^@@/ { s = $0; sub(/^@@ -/, "", s); o = s + 0; sub(/^[0-9,]* \+/, "", s); n = s + 0; next }
    { c = substr($0, 1, 1) }
    c == " " { print (keep == "-" ? o : n); o++; n++; next }
    c == "-" { if (keep == "-") print o; o++; next }
    c == "+" { if (keep == "+") print n; n++ }'
}

# bat colours with the terminal's own sixteen colours (theme ansi), so the
# tab can paint them in Herdr's theme. A side's hunks run together have no
# <?php for bat to switch PHP on from, so PHP is named outright there; a
# whole file ("whole") has it.
colour() {
  local path=$1
  case "$path:${2:-}" in
  *.php:) bat --color=always --theme=ansi --style=plain --paging=never --tabs=0 -l "PHP Source" ;;
  *) bat --color=always --theme=ansi --style=plain --paging=never --tabs=0 --file-name="$path" ;;
  esac
}

# A commit of the request, in the checkout: fetched from origin when it
# isn't, by its sha or else through the refs given (the request's head and
# its target branch). Objects only: no ref and no FETCH_HEAD changes.
have() { git cat-file -e "$1^{commit}" 2>/dev/null; }

revisions() {
  local out=$1 head base
  shift
  old_rev='' new_rev=''
  head=$(jq -r '.mr.refs.head_sha // .mr.sha // empty' "$out")
  base=$(jq -r '.mr.refs.base_sha // empty' "$out")
  [ -n "$head" ] && [ -n "$base" ] || return 0
  if ! have "$head" || ! have "$base"; then
    GIT_TERMINAL_PROMPT=0 timeout 30 git fetch -q --no-tags --no-write-fetch-head origin "$head" "$base" </dev/null 2>/dev/null ||
      GIT_TERMINAL_PROMPT=0 timeout 30 git fetch -q --no-tags --no-write-fetch-head origin "$@" </dev/null 2>/dev/null
  fi
  have "$head" && have "$base" || return 0
  old_rev=$(git merge-base "$base" "$head" 2>/dev/null) || return 0
  new_rev=$head
}

# One side of a file's diff, coloured, a line per line the diff shows. From
# the whole file at that side's commit, so a hunk that starts inside a
# comment or a string colours as one; from the hunks alone when the file
# isn't there or is too large.
colour_side() {
  local keep=$1 rev=$2 path=$3 diff=$4 size
  size=$( [ -n "$rev" ] && git cat-file -s "$rev:$path" 2>/dev/null || echo 0)
  if [ "$size" -gt 0 ] && [ "$size" -lt 2000000 ]; then
    awk 'NR == FNR { want[++k] = $1; next } { line[FNR] = $0 } END { for (i = 1; i <= k; i++) print line[want[i]] }' \
      <(printf '%s\n' "$diff" | numbers "$keep") <(git show "$rev:$path" | colour "$path" whole)
  else
    printf '%s\n' "$diff" | side "$keep" | colour "$path"
  fi
}

# The diffs the forge left out as too large, made here from the two commits
# with git, in the forge's shape (from the first @@ on), when they come to
# less than LARGE_DIFF bytes with no line longer than LONG_LINE: Herdr's mod
# engine gives each step a small budget, and the tab reads a diff character
# by character, so a bigger one (a JSONL fixture's 50 KB lines) would stop it
# drawing anything. Past that the file stays too large, but with its real
# line counts as add and del, so the tab never reads +0 -0 for it.
LARGE_DIFF=200000
LONG_LINE=2000

fill_large() {
  local out=$1 dir=$2 i old new d counts
  [ -n "$old_rev" ] && [ -n "$new_rev" ] || return 0
  : >"$dir/large"
  while IFS=$'\t' read -r i old new; do
    d=$(git diff --no-color --no-ext-diff -U3 "$old_rev" "$new_rev" -- "$old" "$new" 2>/dev/null | sed -n '/^@@/,$p') || continue
    counts=$(git diff --numstat "$old_rev" "$new_rev" -- "$old" "$new" 2>/dev/null | awk '{a += $1; r += $2} END {printf "%d %d", a, r}')
    if [ -n "$d" ] && [ "${#d}" -lt "$LARGE_DIFF" ] &&
      [ "$(printf '%s\n' "$d" | awk '{ if (length > m) m = length } END { print m + 0 }')" -lt "$LONG_LINE" ]; then
      printf '%s\n' "$d" | jq -Rsc --argjson i "$i" '{i: $i, diff: ., too_large: false}'
    else
      jq -nc --argjson i "$i" --arg c "$counts" '{i: $i, too_large: true, add: ($c | split(" ")[0] | tonumber), del: ($c | split(" ")[1] | tonumber)}'
    fi >>"$dir/large"
  done < <(jq -r '.files | to_entries[] | select(.value.too_large and (.value.generated | not)) | "\(.key)\t\(.value.old_path // .value.new_path)\t\(.value.new_path // .value.old_path)"' "$out")
  [ -s "$dir/large" ] || return 0
  jq -c --slurpfile large "$dir/large" \
    '.files |= [to_entries[] | . as $e | ($large | map(select(.i == $e.key)) | first) as $l | $e.value + (if $l then ($l | del(.i)) else {} end)]' \
    "$out" >"$out.filled" && mv "$out.filled" "$out"
}

# What changed since my approval, from .mr.my_approval (the commit I approved
# and when, which each forge's show finds): the commits since, and the
# request's files that differ between that commit and the head, with their
# counts. Only the request's own files: a merge or rebase of the target
# branch would bring in everyone else's. When the approved commit isn't an
# ancestor of the head (a rebase or a force-push), the commits are the
# request's commits made after the approval. The approved commit is also kept
# in the request's state, for the list to compare with the head.
# shellcheck disable=SC2016 # jq's variables, not the shell's
since_approval() {
  local out=$1 sha at head rebased=false commits files
  sha=$(jq -r '.mr.my_approval.sha // empty' "$out")
  [ -n "$sha" ] || return 0
  # An approval I took back myself (GitHub keeps it, dismissed) isn't one.
  [ "$sha" = "$(state | jq -r '.withdrawn // empty')" ] && return 0
  at=$(jq -r '.mr.my_approval.at // empty' "$out")
  head=${new_rev:-$(jq -r '.mr.sha // empty' "$out")}
  change_state --arg sha "$sha" --arg at "$at" '.approval = {sha: $sha, at: $at} | .withdrawn = null' >/dev/null
  if [ "$sha" = "$head" ]; then
    jq -c --arg sha "$sha" --arg at "$at" '.since_approval = {sha: $sha, at: $at, same: true}' "$out" >"$out.since" && mv "$out.since" "$out"
    return 0
  fi
  have "$sha" || GIT_TERMINAL_PROMPT=0 timeout 30 git fetch -q --no-tags --no-write-fetch-head origin "$sha" </dev/null 2>/dev/null
  if ! have "$sha" || ! have "$head"; then
    jq -c --arg sha "$sha" --arg at "$at" '.since_approval = {sha: $sha, at: $at, unknown: true, reset: (.mr.approved_by_me | not)}' "$out" >"$out.since" && mv "$out.since" "$out"
    return 0
  fi
  if git merge-base --is-ancestor "$sha" "$head"; then
    commits=$(git log --no-merges --format='%h%x09%s' "$sha..$head")
  else
    rebased=true
    commits=$(git log --no-merges --since="$at" --format='%h%x09%s' "${old_rev:-$sha}..$head")
  fi
  files=$(jq -r '.files[] | (.new_path // .old_path)' "$out" | tr '\n' '\0' |
    xargs -0 git diff --no-ext-diff --numstat "$sha" "$head" -- 2>/dev/null)
  jq -c --arg sha "$sha" --arg at "$at" --argjson rebased "$rebased" --arg commits "$commits" --arg files "$files" '
    .since_approval = {
      sha: $sha, at: $at, rebased: $rebased, reset: (.mr.approved_by_me | not),
      commits: [$commits | split("\n")[] | select(length > 0) | split("\t") | {sha: .[0], title: (.[1:] | join("\t"))}],
      files: [$files | split("\n")[] | select(length > 0) | split("\t") |
        {path: .[2], add: (.[0] | tonumber? // 0), del: (.[1] | tonumber? // 0)}]}' "$out" >"$out.since" && mv "$out.since" "$out"
}

# The list's requests with the commit I last approved of each, as show
# recorded it in the request's state, so the tab can tell one that moved since.
# shellcheck disable=SC2016 # jq's variables, not the shell's
with_approvals() {
  local dir=$1 f iid sha map='{}'
  state_file "$dir" 0
  for f in "$state_dir"/*.json; do
    [ -f "$f" ] || continue
    iid=$(basename "$f" .json)
    sha=$(jq -r '.approval.sha // empty' "$f" 2>/dev/null)
    [ -n "$sha" ] && map=$(jq -c --arg i "$iid" --arg s "$sha" '. + {($i): $s}' <<<"$map")
  done
  jq -c --argjson m "$map" 'if .mrs then .mrs |= map(. + {approved_sha: $m[(.iid | tostring)]}) else . end'
}

# Adds hl_old and hl_new to each file of the show answer in $1: its sides'
# lines, coloured with ANSI escapes, in diff order. null when there is
# nothing worth colouring or bat fails; the tab then draws plain text. $2 is
# the request's number, and the rest the refs that hold its commits.
highlight() {
  local out=$1 num=$2 dir i=0 old_path path diff
  shift 2
  dir=$(dirname "$out")
  revisions "$out" "$@"
  fill_large "$out" "$dir"
  state_file . "$num"
  since_approval "$out"
  while IFS= read -r -d '' old_path && IFS= read -r -d '' path && IFS= read -r -d '' diff; do
    (
      if [ -n "$diff" ] && [ "${#diff}" -lt 400000 ] &&
        old=$(colour_side - "$old_rev" "$old_path" "$diff" 2>/dev/null) &&
        new=$(colour_side + "$new_rev" "$path" "$diff" 2>/dev/null); then
        jq -nc --arg old "$old" --arg new "$new" '{old: ($old | split("\n")), new: ($new | split("\n"))}'
      else
        echo '{"old": null, "new": null}'
      fi >"$dir/hl.$i"
    ) &
    i=$((i + 1))
  done < <(jq -j '.files[] | (.old_path // .new_path), "\u0000", (.new_path // .old_path), "\u0000", (if .too_large or .generated then "" else .diff end), "\u0000"' "$out")
  wait
  for ((j = 0; j < i; j++)); do cat "$dir/hl.$j"; done >"$dir/hl"
  state >"$dir/state"
  jq -c --slurpfile hl "$dir/hl" --slurpfile st "$dir/state" \
    '.files |= [to_entries[] | .value + {hl_old: $hl[.key].old, hl_new: $hl[.key].new}] | .state = $st[0]' "$out"
}

# Progress on one request: the files marked read, each with a digest of its
# diff (a push that changes the file makes another), the place, as the last
# screen left it, and the commit I last approved. One file per request, under
# the repository's origin.
state_file() {
  local origin key
  origin=$(git -C "$1" remote get-url origin 2>/dev/null) || fail "no origin remote"
  key=$(printf '%s' "$origin" | sed -E 's#^[a-z+]+://##; s#^[^@]+@##; s#\.git$##; s#[^A-Za-z0-9._-]#_#g')
  state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/mr-review/$key"
  mkdir -p "$state_dir"
  state_path="$state_dir/$2.json"
}

state() {
  if [ -f "$state_path" ]; then jq -c '{reads: (.reads // {}), pos: (.pos // null), approval: (.approval // null), withdrawn: (.withdrawn // null)}' "$state_path"
  else echo '{"reads":{},"pos":null,"approval":null,"withdrawn":null}'; fi
}

# Rewrites the state with a jq filter, atomically, and prints it.
change_state() {
  local next
  next=$(state | jq -c "$@") || fail "bad state change"
  printf '%s\n' "$next" >"$state_path.$$" && mv "$state_path.$$" "$state_path"
  printf '%s\n' "$next"
}
