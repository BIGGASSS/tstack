#!/usr/bin/env bash
# Find PR feedback posted by the authenticated GitHub account (the "viewer") that
# T3 Code's PR watcher ignores because it shares the agent's identity, and report
# whether dot has reviewed the current head commit.
#
# Agent-posted comments carry the marker <!-- babysit-pr --> and are skipped, so
# anything reported here was written by the user's account: normally dot, whose
# review opens with "dot responding on behalf of <user>" and names the commit it
# covers by short SHA.
#
# Usage:
#   self-comments.sh check <PR URL> [--since ISO8601] [--pushed-at ISO8601]
#   self-comments.sh wait  <PR URL> [--since ISO8601] [--pushed-at ISO8601]
#                                   [--interval SECONDS] [--max-minutes N]
#
# --pushed-at is when the current head was pushed (dot's 10-minute clock starts
# then). Pass it after your own push. Without it the script estimates it from the
# head commit's first check suite, else its commit date, never before PR creation.
#
# Output: one TSV line per item: kind, timestamp, url, first line of body (truncated);
# then "head=<SHA>", then dot's status for that head, one of:
#   dot_review=clean<TAB><url>       dot reviewed the head: no actionable findings
#   dot_review=findings<TAB><url>    dot reviewed the head with findings
#   dot_review=pending<TAB>deadline=<ISO8601>
#   dot_review=overdue<TAB>deadline=<ISO8601>   no review 10 minutes after the push
# and finally "next_since=<ISO8601>" to pass as --since on the next run.
#
# Exit codes:
#   0  check: finished; wait: new feedback found, or dot already reviewed the head
#   2  usage error
#   3  PR is no longer open (state printed as pr_state=...)
#   4  GitHub API failed repeatedly
#   5  wait: --max-minutes elapsed with nothing new (re-arm the poller)
#   6  wait: dot's review of the head is overdue
set -euo pipefail

MARKER='<!-- babysit-pr -->'
DOT_TAG='dot responding on behalf of'
DOT_CLEAN='No actionable findings'
DOT_WAIT_SECONDS=600

usage() { sed -n '2,36p' "$0" >&2; exit 2; }

[[ $# -ge 2 ]] || usage
mode=$1; url=$2; shift 2
[[ $mode == check || $mode == wait ]] || usage

iso_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
since='1970-01-01T00:00:00Z'
pushed_at=''
interval=60
max_minutes=110
while [[ $# -gt 0 ]]; do
  case $1 in
    --since) since=$2; shift 2 ;;
    --pushed-at) pushed_at=$2; shift 2 ;;
    --interval) interval=$2; shift 2 ;;
    --max-minutes) max_minutes=$2; shift 2 ;;
    *) usage ;;
  esac
done

[[ $since =~ $iso_re ]] || { echo "--since must look like 2026-01-31T12:00:00Z" >&2; exit 2; }
[[ -z $pushed_at || $pushed_at =~ $iso_re ]] \
  || { echo "--pushed-at must look like 2026-01-31T12:00:00Z" >&2; exit 2; }
[[ $interval =~ ^[0-9]+$ && $max_minutes =~ ^[0-9]+$ ]] || usage

if [[ $url =~ ^https://([^/]+)/([^/]+)/([^/]+)/pull/([0-9]+) ]]; then
  host=${BASH_REMATCH[1]}; owner=${BASH_REMATCH[2]}; repo=${BASH_REMATCH[3]}; number=${BASH_REMATCH[4]}
else
  echo "expected a PR URL like https://github.com/OWNER/REPO/pull/123" >&2; exit 2
fi

read -r -d '' QUERY <<'GQL' || true
query($owner: String!, $repo: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $number) {
      state
      createdAt
      headRefOid
      commits(last: 1) {
        nodes { commit { oid committedDate checkSuites(first: 20) { nodes { createdAt } } } }
      }
      comments(last: 100) {
        nodes { url body author { login } createdAt updatedAt }
      }
      reviews(last: 100) {
        nodes {
          url body state author { login } submittedAt updatedAt
          comments(first: 100) {
            nodes { url body author { login } createdAt updatedAt path }
          }
        }
      }
    }
  }
}
GQL

# jq program: since, pushed_at and the constants are validated/fixed, so embedding them is safe.
read -r -d '' JQ <<JQEOF || true
.data.viewer.login as \$me
| .data.repository.pullRequest as \$pr
| \$pr.headRefOid as \$head
| (\$head[0:7]) as \$short
| ( if "$pushed_at" != "" then "$pushed_at"
    else ( \$pr.commits.nodes[0].commit as \$c
           | [ \$pr.createdAt,
               ( [ \$c.checkSuites.nodes[]?.createdAt ] | min // \$c.committedDate // \$pr.createdAt ) ]
           | max )
    end ) as \$pushed
| ((\$pushed | fromdateiso8601) + $DOT_WAIT_SECONDS | todateiso8601) as \$deadline
| ( [ ( \$pr.comments.nodes[]
        | select(.author.login == \$me)
        | {ts: .updatedAt, url, body} ),
      ( \$pr.reviews.nodes[]
        | select(.author.login == \$me and .state != "PENDING")
        | {ts: (.submittedAt // .updatedAt), url, body} ) ]
    | map(select((.body // "") | contains("$DOT_TAG") and contains(\$short)))
    | sort_by(.ts) | last ) as \$dot
| "pr_state=\(\$pr.state)",
  ( [ ( \$pr.comments.nodes[]
        | select(.author.login == \$me)
        | {kind: "comment", ts: .updatedAt, url, body} ),
      ( \$pr.reviews.nodes[]
        | select(.author.login == \$me and .state != "PENDING")
        | ( select((.body | length) > 0 or .state == "CHANGES_REQUESTED")
            | {kind: "review:\(.state)", ts: (.updatedAt // .submittedAt), url, body} ),
          ( .comments.nodes[]
            | select(.author.login == \$me)
            | {kind: "review_comment:\(.path)", ts: .updatedAt, url, body} ) )
    ]
    | map(select(.ts > "$since" and ((.body // "") | contains("$MARKER") | not)))
    | sort_by(.ts)
    | ( .[] | [.kind, .ts, .url, ((.body // "") | split("\n") | map(select(test("^ *(>|\$)") | not)) | (first // "") | .[0:160])] | @tsv ),
      "head=\(\$head)",
      ( if \$dot != null then
          (if (\$dot.body | contains("$DOT_CLEAN")) then "clean" else "findings" end) as \$s
          | "dot_review=\(\$s)\t\(\$dot.url)"
        elif now > (\$deadline | fromdateiso8601) then "dot_review=overdue\tdeadline=\(\$deadline)"
        else "dot_review=pending\tdeadline=\(\$deadline)" end ),
      "next_since=\(if length > 0 then (map(.ts) | max) else "$since" end)" )
JQEOF

fetch() {
  gh api graphql --hostname "$host" \
    -f query="$QUERY" -F owner="$owner" -F repo="$repo" -F number="$number" \
    --jq "$JQ"
}

failures=0
deadline=$(( $(date +%s) + max_minutes * 60 ))
while :; do
  if out=$(fetch 2>&1); then
    failures=0
    state=$(printf '%s\n' "$out" | sed -n 's/^pr_state=//p')
    dot=$(printf '%s\n' "$out" | sed -n 's/^dot_review=\([a-z]*\).*/\1/p')
    items=$(printf '%s\n' "$out" | grep -v -e '^pr_state=' -e '^head=' -e '^dot_review=' -e '^next_since=' || true)
    if [[ $mode == check ]]; then
      printf '%s\n' "$out" | grep -v '^pr_state=OPEN$'
      [[ $state == OPEN ]] && exit 0 || exit 3
    fi
    if [[ $state != OPEN ]]; then
      echo "pr_state=$state"; exit 3
    fi
    if [[ -n $items || $dot == clean || $dot == findings ]]; then
      printf '%s\n' "$out" | grep -v '^pr_state='
      exit 0
    fi
    if [[ $dot == overdue ]]; then
      printf '%s\n' "$out" | grep -v '^pr_state='
      exit 6
    fi
  else
    failures=$((failures + 1))
    echo "gh api failed ($failures): $out" >&2
    if (( failures >= 5 )) || [[ $mode == check ]]; then exit 4; fi
  fi
  if (( $(date +%s) + interval > deadline )); then
    echo "no new self-authored feedback"; echo "next_since=$since"; exit 5
  fi
  sleep "$interval"
done
