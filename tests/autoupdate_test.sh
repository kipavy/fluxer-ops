#!/bin/sh
# shellcheck disable=SC2034 # file-wide: the stub variables set here (UPGRADE_CHECK,
# UPDATE, ...) are inputs to the autoupdate.sh functions this file sources with `load`.
# autoupdate_test.sh - autoupdate.sh against stubs in a scratch directory.
# No real crontab, rexctl, update or network is touched.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(dirname "$HERE")
. "$HERE/assert.sh"
tmp=$(readlink -f "$(mktemp -d)")
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/inst/ops" "$tmp/cron" "$tmp/zoneinfo/Europe" "$tmp/bin"
cp "$SRC/autoupdate.sh" "$SRC/lib.sh" "$tmp/inst/ops/"
: > "$tmp/inst/docker-compose.yml"
: > "$tmp/zoneinfo/Europe/Paris"
printf 'FLUXER_DOMAIN=chat.example.test\nFLUXER_IMAGE_TAG=v1\n' > "$tmp/inst/.env"

# crontab stub, as in setup_test.sh: -l prints, - replaces (via a rename).
cat > "$tmp/bin/crontab" <<'EOF'
#!/bin/sh
f="$CRON_DIR/user"
case "$1" in
	-l) [ -f "$f" ] && cat "$f" || exit 1 ;;
	-) cat > "$f.new" && mv "$f.new" "$f" ;;
esac
EOF
# rexctl upgrade --check --json stub: an upgrade is out when $AVAIL is set, rexctl
# cannot reach it when $BLOCKED is, and the check itself fails when $CHECK_FAIL is.
cat > "$tmp/bin/upcheck" <<'X'
#!/bin/sh
[ -n "${CHECK_FAIL:-}" ] && { echo "Couldn't check for a new release." >&2; exit 1; }
if [ -n "${AVAIL:-}" ]; then
	b=false m=''
	[ -z "${BLOCKED:-}" ] || { b=true; m=2026.1024.1; }
	printf '{"current":"2026.1023.1","latest":"2026.1025.2","available":true,"blocked":%s,"min_from":"%s"}\n' "$b" "$m"
else
	printf '{"current":"2026.1025.2","latest":"2026.1025.2","available":false,"blocked":false}\n'
fi
X
# update.sh / changelog.sh / notify.sh / webhook poster: record their calls.
printf '#!/bin/sh\necho "update $*" >> "$CALLS"\necho "update output line"\nexit "${UPDATE_RC:-0}"\n' > "$tmp/bin/update"
cat > "$tmp/bin/changelog" <<'EOF'
#!/bin/sh
echo "changelog $*" >> "$CALLS"
printf '**Composants**\n- COMPONENT RUNNING ON v1\n\n**⚠️ À noter (1)**\n- moderation: remove a thing\n\n**✨ Nouveautés (1)**\n- app: a new thing\n\nTout voir : <https://github.com/x/compare/aaa...bbb>\n'
EOF
printf '#!/bin/sh\ncat > /dev/null\n[ -n "${AI_FAIL:-}" ] && exit 1\necho "- the short summary"\n' > "$tmp/bin/ai"
printf '#!/bin/sh\necho "notify $*" >> "$CALLS"\n' > "$tmp/bin/notify"
cat > "$tmp/bin/post" <<'EOF'
#!/bin/sh
body=$(cat)
echo "post $body" >> "$CALLS"
n=$(ls "$CALLS".post.* 2> /dev/null | wc -l)
printf '%s\n' "$body" > "$CALLS.post.$n.visible"
EOF
chmod +x "$tmp/bin/"*

load() {
	FLUXER_DIR="$tmp/inst" OPS_SELF="$tmp/inst/ops/autoupdate.sh" AUTOUPDATE_SOURCE_ONLY=1
	export FLUXER_DIR
	. "$tmp/inst/ops/autoupdate.sh"
	CRON_DIR="$tmp/cron" CALLS="$tmp/calls"; export CRON_DIR CALLS
	CRONTAB="$tmp/bin/crontab" UPGRADE_CHECK="$tmp/bin/upcheck"
	UPDATE="$tmp/bin/update" CHANGELOG="$tmp/bin/changelog"
	NOTIFY="$tmp/bin/notify" POST="$tmp/bin/post" ZONEINFO="$tmp/zoneinfo"
	SUDO_CHECK=true PGREP=false SLEEP=true CURL=false
	STATE="$tmp/state"; rm -rf "$STATE" "$CALLS" "$CALLS".post.* "$tmp/cron/user" "$tmp/pgn"
	AUTOUPDATE_WEBHOOK_URL=https://chat.example.test/api/v1/webhooks/1/secret
	AUTOUPDATE_OPENROUTER_KEY='' AI="$tmp/bin/ai"
}
cron() { cat "$tmp/cron/user" 2> /dev/null || true; }
posts() { cat "$CALLS".post.*."$1" 2> /dev/null || true; }

# --- on / off: the crontab line, the confirmation, other lines left alone
( load
  printf '0 3 * * * FLUXER_DIR=x /x/backup.sh\n' > "$tmp/cron/user"
  printf 'n\n' | cmd_on --at 05:30 > /dev/null
  assert_eq "on: answering n writes nothing" 1 "$(cron | grep -c .)"
  out=$(printf 'y\n' | cmd_on --at 05:30)
  assert_contains "on: warns about downtime" "DOWNTIME" "$out"
  assert_contains "on: asks y/N" "[y/N]" "$out"
  assert_contains "on: hourly at the minute, the hour is checked at run time" \
	"30 * * * * FLUXER_DIR=$tmp/inst $tmp/inst/ops/autoupdate.sh run --at 05:30 --tz Europe/Paris" "$(cron)"
  assert_contains "on: keeps other lines" "/x/backup.sh" "$(cron)"
  cmd_on --at 04:00 --yes > /dev/null
  assert_eq "on again: replaces, never duplicates" 1 "$(cron | grep -c autoupdate.sh)"
  assert_contains "on again: new time" "run --at 04:00" "$(cron)"
  mkdir -p "$STATE"; : > "$STATE/paused"
  cmd_on --yes > /dev/null
  [ -e "$STATE/paused" ] && fail "on: resumes after a failure" || pass "on: resumes after a failure"
  assert_contains "on: default 05:00" "run --at 05:00 --tz Europe/Paris" "$(cron)"
  cmd_off > /dev/null
  assert_eq "off: removes only its line" "0 3 * * * FLUXER_DIR=x /x/backup.sh" "$(cron)"
  finish )

( load
  rc=0; cmd_on --at 25:00 --yes > /dev/null 2>&1 || rc=$?
  assert_eq "on: rejects a bad time" 2 "$rc"
  rc=0; cmd_on --tz Mars/Base --yes > /dev/null 2>&1 || rc=$?
  assert_eq "on: rejects an unknown zone" 2 "$rc"
  rc=0; cmd_on < /dev/null > /dev/null 2>&1 || rc=$?
  assert_eq "on: no terminal and no --yes refuses" 2 "$rc"
  SUDO_CHECK=false
  rc=0; cmd_on --yes > /dev/null 2>&1 || rc=$?
  assert_eq "on: refuses without passwordless sudo (update.sh needs it)" 1 "$rc"
  assert_eq "on: refusal writes nothing" "" "$(cron)"
  finish )

( load
  AUTOUPDATE_WEBHOOK_URL=''
  out=$(cmd_on --yes 2>&1)
  assert_contains "on: says when no changelog channel is configured" "AUTOUPDATE_WEBHOOK_URL" "$out"
  finish )

# --- detect: what counts as an update (rexctl's answer)
( load
  rc=0; detect > /dev/null || rc=$?
  assert_eq "detect: no newer release = nothing" 1 "$rc"
  AVAIL=1; export AVAIL
  rc=0; r=$(detect) || rc=$?
  assert_eq "detect: a newer release is an update" 0 "$rc"
  assert_contains "detect: names both releases" "2026.1023.1 -> 2026.1025.2" "$r"
  finish )
( load
  AVAIL=1 BLOCKED=1; export AVAIL BLOCKED
  rc=0; r=$(detect 2>&1) || rc=$?
  assert_eq "detect: blocked = needs a human, never forced" 3 "$rc"
  assert_contains "detect: says what it needs first" "2026.1024.1" "$r"
  finish )
( load
  CHECK_FAIL=1; export CHECK_FAIL
  rc=0; r=$(detect 2>&1) || rc=$?
  assert_eq "detect: failing check = cannot tell" 2 "$rc"
  assert_contains "detect: says why" "Couldn't check" "$r"
  UPGRADE_CHECK=true
  unset CHECK_FAIL
  rc=0; detect > /dev/null 2>&1 || rc=$?
  assert_eq "detect: empty answer = cannot tell, not 'nothing'" 2 "$rc"
  finish )
( load
  UPGRADE_CHECK=''
  rc=0; r=$(detect 2>&1) || rc=$?
  assert_eq "detect: an old-installer instance = cannot tell" 2 "$rc"
  assert_contains "detect: ... and says to migrate" "fluxer migrate" "$r"
  finish )

# --- run: the hour gate, pause, and both outcomes
( load
  DATE_HOUR=04
  cmd_run --at 05:00 --tz Europe/Paris
  [ -e "$CALLS" ] && fail "run: wrong hour does nothing" || pass "run: wrong hour does nothing"
  mkdir -p "$STATE"; : > "$STATE/paused"
  DATE_HOUR=05
  cmd_run --at 05:00 --tz Europe/Paris
  [ -e "$CALLS" ] && fail "run: paused does nothing" || pass "run: paused does nothing"
  finish )
( load
  DATE_HOUR=05
  cmd_run --at 05:00 --tz Europe/Paris
  assert_eq "run: nothing new = no update, no post" "notify ok autoupdate" "$(cat "$CALLS")"
  assert_contains "run: records it" "up to date" "$(cat "$STATE/last")"
  finish )
( load
  AVAIL=1; export AVAIL
  cmd_run
  calls=$(cat "$CALLS")
  assert_contains "run: changelog (summary form) before the update" "changelog --summary" "$(head -n 1 "$CALLS")"
  assert_contains "run: update with --yes" "update --yes" "$calls"
  assert_eq "run: one post per update" 1 "$(ls "$CALLS".post.* | wc -l)"
  case "$calls" in *"a new thing"*) fail "run: the detailed list is not posted" ;; *) pass "run: the detailed list is not posted" ;; esac
  assert_contains "run: no summary, so the heads-up is shown" "remove a thing" "$(posts visible)"
  assert_contains "run: links the detailed changelog" "Changelog détaillé : <https://github.com/x/compare/aaa...bbb>" "$(posts visible)"
  assert_contains "run: the post names the release" "_Release 2026.1023.1 -> 2026.1025.2_" "$calls"
  case "$calls" in *"En bref"*) fail "run: no key, no AI summary" ;; *) pass "run: no key, no AI summary" ;; esac
  assert_contains "run: success clears an alert" "notify ok autoupdate" "$calls"
  assert_contains "run: records it" "updated" "$(cat "$STATE/last")"
  finish )
( load
  AVAIL=1 UPDATE_RC=1; export AVAIL UPDATE_RC
  rc=0; cmd_run > /dev/null 2>&1 || rc=$?
  assert_eq "run: failed update exits 1" 1 "$rc"
  [ -e "$STATE/paused" ] && pass "run: failure pauses auto-updates" || fail "run: failure pauses auto-updates"
  calls=$(cat "$CALLS")
  assert_contains "run: failure alerts" "notify alert autoupdate" "$calls"
  assert_contains "run: failure posts the tail of the log" "update output line" "$calls"

  assert_contains "run: the post says it is paused" "en pause" "$calls"
  finish )
( load
  CHECK_FAIL=1; export CHECK_FAIL
  rc=0; cmd_run > /dev/null 2>&1 || rc=$?
  assert_eq "run: cannot tell exits 1" 1 "$rc"
  assert_contains "run: cannot tell alerts, no update" "notify alert autoupdate" "$(cat "$CALLS")"
  assert_contains "run: cannot tell is posted to the channel" "impossible" "$(posts visible)"
  rc=0; cmd_run > /dev/null 2>&1 || rc=$?
  assert_eq "run: ... once, not every night" 1 "$(grep -c 'impossible' "$CALLS")"
  unset CHECK_FAIL
  cmd_run > /dev/null
  assert_contains "run: recovery is posted" "rétablie" "$(cat "$CALLS")"
  cmd_run > /dev/null
  assert_eq "run: ... once" 1 "$(grep -c 'rétablie' "$CALLS")"
  case "$(cat "$CALLS")" in *update*--yes*) fail "run: cannot tell never updates" ;; *) pass "run: cannot tell never updates" ;; esac
  finish )
# --- a release only a human can unblock: said once, never retried (2026-12-02)
( load
  AVAIL=1 BLOCKED=1; export AVAIL BLOCKED
  DATE_HOUR=05
  cmd_run --at 05:00 --tz Europe/Paris > /dev/null 2>&1 || true
  cmd_run --at 05:00 --tz Europe/Paris > /dev/null 2>&1 || true
  assert_eq "run: blocked is posted once" 1 "$(grep -c 'étape manuelle' "$CALLS")"
  [ -e "$STATE/retry" ] && fail "run: blocked is not retried" || pass "run: blocked is not retried"
  [ -e "$STATE/paused" ] && fail "run: blocked does not pause" || pass "run: blocked does not pause"
  case "$(cat "$CALLS")" in *"update --yes"*) fail "run: blocked never updates" ;; *) pass "run: blocked never updates" ;; esac
  finish )
( load
  AVAIL=1 UPDATE_RC=76; export AVAIL UPDATE_RC
  cmd_run > /dev/null 2>&1 || true
  case "$(posts visible)" in *"mis à jour"*) fail "run: an unchanged release is no success" ;; *) pass "run: an unchanged release is no success" ;; esac
  assert_contains "run: an unchanged release asks for a human" "étape manuelle" "$(posts visible)"
  finish )

# --- a failure that changed nothing: no pause, retried the next hour (2026-11-28)
( load
  AVAIL=1 UPDATE_RC=75; export AVAIL UPDATE_RC
  DATE_HOUR=05
  rc=0; cmd_run --at 05:00 --tz Europe/Paris > /dev/null 2>&1 || rc=$?
  assert_eq "run: update.sh 75 exits 1" 1 "$rc"
  [ -e "$STATE/paused" ] && fail "run: update.sh 75 does not pause" || pass "run: update.sh 75 does not pause"
  assert_eq "run: update.sh 75 schedules a retry" 1 "$(cat "$STATE/retry")"
  assert_contains "run: update.sh 75 alerts" "notify alert autoupdate" "$(cat "$CALLS")"
  assert_contains "run: update.sh 75 is posted as nothing applied" "impossible" "$(posts visible)"
  case "$(posts visible)" in *"en pause"*) fail "run: update.sh 75 never says paused" ;; *) pass "run: update.sh 75 never says paused" ;; esac
  assert_contains "status: shows the retry" "retry      next hour (1/3)" "$(cmd_status)"
  # The next hour: off schedule, but the retry runs, and succeeds.
  unset UPDATE_RC
  DATE_HOUR=06
  cmd_run --at 05:00 --tz Europe/Paris > /dev/null
  assert_eq "run: the retry runs off schedule" 2 "$(grep -c 'update --yes' "$CALLS")"
  [ -e "$STATE/retry" ] && fail "run: success ends the retries" || pass "run: success ends the retries"
  assert_contains "run: recovery is posted after a retry" "rétablie" "$(cat "$CALLS")"
  cmd_run --at 05:00 --tz Europe/Paris > /dev/null
  assert_eq "run: no retry due, off schedule does nothing" 2 "$(grep -c 'update --yes' "$CALLS")"
  finish )
( load
  CHECK_FAIL=1; export CHECK_FAIL
  DATE_HOUR=05
  cmd_run --at 05:00 --tz Europe/Paris > /dev/null 2>&1 || true
  for h in 06 07 08; do DATE_HOUR=$h; cmd_run --at 05:00 --tz Europe/Paris > /dev/null 2>&1 || true; done
  [ -e "$STATE/retry" ] && fail "run: 3 retries, then none" || pass "run: 3 retries, then none"
  assert_eq "run: ... 4 checks in all" 4 "$(grep -c 'notify alert' "$CALLS")"
  DATE_HOUR=09
  cmd_run --at 05:00 --tz Europe/Paris > /dev/null 2>&1 || true
  assert_eq "run: ... then waits for the scheduled hour" 4 "$(grep -c 'notify alert' "$CALLS")"
  [ -e "$STATE/paused" ] && fail "run: failed checks never pause" || pass "run: failed checks never pause"
  finish )
( load
  AVAIL=1 UPDATE_RC=1; export AVAIL UPDATE_RC
  mkdir -p "$STATE"; echo 1 > "$STATE/retry"
  cmd_run > /dev/null 2>&1 || true
  [ -e "$STATE/retry" ] && fail "run: a real failure cancels the retries" || pass "run: a real failure cancels the retries"
  finish )

( load
  AVAIL=1; export AVAIL
  cmd_run --dry-run > /dev/null
  case "$(cat "$CALLS" 2>/dev/null)" in *update*) fail "run --dry-run: never updates" ;; *) pass "run --dry-run: never updates" ;; esac
  finish )

( load
  AVAIL=1; export AVAIL
  AUTOUPDATE_OPENROUTER_KEY=sk-test
  cmd_run
  calls=$(cat "$CALLS")
  assert_contains "run: with a key, the AI summary heads the post" "En bref" "$(posts visible)"
  case "$(posts visible)" in *"remove a thing"*) fail "run: with a summary, only the summary" ;;
	*) pass "run: with a summary, only the summary" ;; esac
  assert_contains "run: ... and the link" "Changelog détaillé" "$(posts visible)"
  assert_contains "run: the AI text is in it" "- the short summary" "$calls"

  finish )
( load
  AVAIL=1 AI_FAIL=1; export AVAIL AI_FAIL
  AUTOUPDATE_OPENROUTER_KEY=sk-test
  cmd_run
  calls=$(cat "$CALLS")
  case "$calls" in *"En bref"*) fail "run: failed AI call, no summary" ;; *) pass "run: failed AI call, no summary" ;; esac
  assert_contains "run: failed AI call falls back to the heads-up" "remove a thing" "$calls"
  finish )

# --- the backup is waited for
( load
  n=0
  PGREP="$tmp/bin/pg"
  printf '#!/bin/sh\nc=$(cat "%s/pgn" 2>/dev/null || echo 0); echo $((c+1)) > "%s/pgn"; [ "$c" -lt 2 ]\n' "$tmp" "$tmp" > "$PGREP"
  chmod +x "$PGREP"
  cmd_run > /dev/null
  assert_eq "run: waits while backup.sh runs" 3 "$(cat "$tmp/pgn")"
  finish )

finish
