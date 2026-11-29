# ci-review: the forge side of Herdr's CI tab, one JSON answer per call.
#
#   ci-review list DIR          recent pipelines (GitLab) or workflow runs (GitHub)
#   ci-review show DIR ID       one of them: its stages and their jobs
#   ci-review log DIR JOB       a job's log: {text, truncated}, the end of it when long
#   ci-review retry DIR JOB     run one job again
#   ci-review retry-all DIR ID  run the failed jobs of a pipeline or run again
#   ci-review cancel DIR ID     cancel a pipeline or run
#   ci-review play DIR JOB      start a manual job (GitLab; GitHub has none)
#
# DIR is any checkout of the repository; its origin names the forge, the host
# and the project. Both forges answer in the same shapes, statuses lowercased
# to created, pending, running, success, failed, canceled, skipped, manual or
# scheduled. Errors go to stderr with a non-zero exit, and stdout then holds
# {"error": "..."} so the tab can show it.

fail() {
  jq -nc --arg e "$1" '{error: $e}'
  echo "ci-review: $1" >&2
  exit 1
}

err=$(mktemp)
trap 'rm -f "$err"' EXIT

cmd=${1:-}
dir=${2:-}
[ -n "$cmd" ] && [ -n "$dir" ] || fail "usage: ci-review list|show|log|retry|retry-all|cancel|play DIR [ID]"
cd "$dir" 2>/dev/null || fail "no folder $dir"
url=$(git remote get-url origin 2>/dev/null) || fail "no origin remote"
# git@host:group/sub/project.git or https://host/group/sub/project(.git)
path=$(printf '%s' "$url" | sed -E 's#^[a-z+]+://[^/]+/##; s#^[^@]+@[^:]+:##; s#\.git$##')
id=${3:-}

# A job log can run to tens of megabytes; the tab shows its end, where the
# failure is, and says the rest was left out.
LOG_BYTES=3000000

log_json() {
  local f=$1 size
  size=$(wc -c <"$f")
  if [ "$size" -gt "$LOG_BYTES" ]; then
    tail -c "$LOG_BYTES" "$f" | jq -Rsc '{text: ., truncated: true}'
  else
    jq -Rsc '{text: ., truncated: false}' <"$f"
  fi
}

# ── GitHub ──────────────────────────────────────────────────────────────────

gh_api() {
  out=$(gh api "$@" 2>"$err") || fail "$(head -c 300 "$err")"
}

# GitHub's status and conclusion as one of the shared statuses.
GH_STATUS='def st: if .status == "completed" then
    (if .conclusion == "success" or .conclusion == "neutral" then "success"
     elif .conclusion == "cancelled" then "canceled"
     elif .conclusion == "skipped" then "skipped"
     elif .conclusion == "action_required" then "manual"
     else "failed" end)
  elif .status == "in_progress" then "running"
  else "pending" end;
  def secs(a; b): if a and b then ((b | fromdateiso8601) - (a | fromdateiso8601)) else null end;'

github() {
  case "$cmd" in
  list)
    gh_api user --jq .login
    me=$out
    gh_api "repos/$path" --jq .default_branch
    def=$out
    gh_api "repos/$path/actions/runs?per_page=40"
    jq -c --arg me "$me" --arg def "$def" --arg project "$path" "$GH_STATUS"'
      {forge: "github", project: $project, url: "https://github.com/\($project)", me: $me, default_branch: $def,
       pipelines: [.workflow_runs[] | {
         id: (.id | tostring), number: .run_number, status: st, workflow: .name,
         ref: .head_branch, branch: .head_branch, sha: .head_sha, title: .display_title,
         source: .event, user: (.triggering_actor.login // .actor.login),
         mine: ((.triggering_actor.login // .actor.login) == $me),
         mr: (.pull_requests[0].number // null), attempt: .run_attempt,
         created: .created_at, started: .run_started_at, updated: .updated_at,
         duration: (if .status == "completed" then secs(.run_started_at; .updated_at) else null end),
         url: .html_url}]}' <<<"$out"
    ;;
  show)
    gh_api "repos/$path/actions/runs/${id:?ID}"
    run=$out
    gh_api "repos/$path/actions/runs/$id/jobs?per_page=100&filter=latest"
    jq -nc --argjson run "$run" --argjson jobs "$out" "$GH_STATUS"'
      ($run | {id: (.id | tostring), number: .run_number, status: st, workflow: .name,
        ref: .head_branch, branch: .head_branch, sha: .head_sha, title: .display_title,
        source: .event, user: (.triggering_actor.login // .actor.login),
        mr: (.pull_requests[0].number // null), attempt: .run_attempt,
        created: .created_at, started: .run_started_at, updated: .updated_at,
        duration: (if .status == "completed" then secs(.run_started_at; .updated_at) else null end),
        url: .html_url}) as $p |
      [$jobs.jobs[] | {
        id: (.id | tostring), name, status: st,
        stage: (if (.name | contains(" / ")) then (.name | split(" / ")[0]) else "jobs" end),
        started: .started_at, finished: .completed_at,
        duration: secs(.started_at; .completed_at),
        allow_failure: false, retries: ((.run_attempt // 1) - 1),
        runner: .runner_name, url: .html_url, failure: null,
        steps: [(.steps // [])[] | {name, status: st, number}]}] as $js |
      {pipeline: $p,
       stages: ($js | group_by(.stage) | sort_by(map(.started // "9999") | min) |
         map({name: .[0].stage, jobs: sort_by(.started // "9999", .name)}))}'
    ;;
  log)
    local f
    f=$(mktemp)
    gh api --allow-escape-sequences "repos/$path/actions/jobs/${id:?JOB}/logs" >"$f" 2>"$err" || { rm -f "$f"; fail "$(head -c 300 "$err")"; }
    log_json "$f"
    rm -f "$f"
    ;;
  retry)
    gh_api -X POST "repos/$path/actions/jobs/${id:?JOB}/rerun"
    echo '{"ok": true}'
    ;;
  retry-all)
    gh_api -X POST "repos/$path/actions/runs/${id:?ID}/rerun-failed-jobs"
    echo '{"ok": true}'
    ;;
  cancel)
    gh_api -X POST "repos/$path/actions/runs/${id:?ID}/cancel"
    echo '{"ok": true}'
    ;;
  play)
    fail "GitHub has no manual jobs to start"
    ;;
  *) fail "unknown command $cmd" ;;
  esac
}

# ── GitLab ──────────────────────────────────────────────────────────────────

gl_api() {
  out=$(glab api "$@" 2>"$err") || fail "$(head -c 300 "$err")"
}

# shellcheck disable=SC2016 # GraphQL variables, not shell ones
GL_LIST='query($p: ID!) {
  currentUser { username }
  project(fullPath: $p) {
    fullPath webUrl
    repository { rootRef }
    pipelines(first: 40) {
      nodes {
        id iid status ref sha source createdAt updatedAt startedAt finishedAt duration path
        user { username }
        commit { title }
        mergeRequest { iid }
      }
    }
  }
}'

GL_STATUS='def st: (. // "unknown") | ascii_downcase |
  if . == "waiting_for_resource" or . == "preparing" or . == "waiting_for_callback" then "pending" else . end;'

gitlab() {
  case "$cmd" in
  list)
    gl_api graphql -f query="$GL_LIST" -f p="$path"
    if [ "$(jq -r '.data.project == null' <<<"$out")" = true ]; then
      # An origin left on the path a project had before a move: REST follows it.
      gl_api projects/:id
      path=$(jq -r '.path_with_namespace' <<<"$out")
      gl_api graphql -f query="$GL_LIST" -f p="$path"
    fi
    jq -c "$GL_STATUS"'if .errors then {error: .errors[0].message} else
      .data.currentUser.username as $me | .data.project as $p |
      {forge: "gitlab", project: $p.fullPath, url: $p.webUrl, me: $me,
       default_branch: $p.repository.rootRef,
       pipelines: [$p.pipelines.nodes[] | {
         id: (.id | split("/") | last), number: (.iid | tonumber), status: (.status | st),
         workflow: null, ref,
         branch: (if (.ref | startswith("refs/merge-requests/")) then null else .ref end),
         sha, title: .commit.title, source, user: .user.username,
         mine: (.user.username == $me),
         mr: ((.mergeRequest.iid // null) | if . then tonumber else null end), attempt: null,
         created: .createdAt, started: .startedAt, updated: .updatedAt,
         duration, url: (($p.webUrl | capture("^(?<h>https?://[^/]+)").h) + .path)}]} end' <<<"$out"
    ;;
  show)
    gl_api "projects/:id/pipelines/${id:?ID}"
    pipe=$out
    sha=$(jq -r .sha <<<"$pipe")
    gl_api "projects/:id/repository/commits/$sha"
    commit=$out
    gl_api --paginate "projects/:id/pipelines/$id/jobs?per_page=100&include_retried=true"
    jq -nc --argjson pipe "$pipe" --argjson commit "$commit" --slurpfile pages <(printf '%s' "$out") "$GL_STATUS"'
      ($pages | add // []) as $all |
      ($pipe | {id: (.id | tostring), number: .iid, status: (.status | st), workflow: null, ref: .ref,
        branch: (if (.ref | startswith("refs/merge-requests/")) then null else .ref end),
        sha, title: $commit.title, source, user: .user.username,
        mr: (.ref | capture("refs/merge-requests/(?<n>[0-9]+)/").n // null | if . then tonumber else null end),
        attempt: null, created: .created_at, started: .started_at, updated: .updated_at,
        duration, url: .web_url}) as $p |
      ($all | group_by(.name) | map(sort_by(.id) | {latest: last, retries: (length - 1)}) |
        map(.latest + {retries})) as $jobs |
      {pipeline: $p,
       stages: ($jobs | group_by(.stage) | sort_by(map(.id) | min) | map({
         name: .[0].stage,
         jobs: (sort_by(.id) | map({
           id: (.id | tostring), name, status: (.status | st), stage,
           started: .started_at, finished: .finished_at, duration,
           allow_failure, retries, runner: (.runner.description // null),
           url: .web_url, failure: .failure_reason, steps: []}))}))}'
    ;;
  log)
    local f
    f=$(mktemp)
    glab api "projects/:id/jobs/${id:?JOB}/trace" >"$f" 2>"$err" || { rm -f "$f"; fail "$(head -c 300 "$err")"; }
    log_json "$f"
    rm -f "$f"
    ;;
  retry)
    gl_api -X POST "projects/:id/jobs/${id:?JOB}/retry"
    echo '{"ok": true}'
    ;;
  retry-all)
    gl_api -X POST "projects/:id/pipelines/${id:?ID}/retry"
    echo '{"ok": true}'
    ;;
  cancel)
    gl_api -X POST "projects/:id/pipelines/${id:?ID}/cancel"
    echo '{"ok": true}'
    ;;
  play)
    gl_api -X POST "projects/:id/jobs/${id:?JOB}/play"
    echo '{"ok": true}'
    ;;
  *) fail "unknown command $cmd" ;;
  esac
}

case "$url" in
*github.com*) github ;;
*) gitlab ;;
esac
