#!/bin/sh
# CI: rehearse ha-deploy's release mode against this repo, with the real deployer, in a throwaway Alpine container of
# the deploy host's release.
#
#   docker run --rm -v "$PWD":/src:ro alpine:3.24 sh /src/deploy/rehearse.sh
#
# /src must be a git clone (not a `git worktree`) that holds HEAD and the commit before it. It tests what is committed
# at HEAD (A), not uncommitted changes. It needs the network: Alpine's packages, GitHub for ha-deploy, and PyPI for the
# hometown-mcp venv, which is the real one here. It installs ha-deploy (pinned below), then:
#   0. installs the previous commit with that commit's own installer, with hometown-mcp configured, and puts a marker in
#      the settings and in the data; then installs A over it with A's installer: /healthz reports A
#   1. adopts the running install at the commit it reports: the build runs unprivileged, the service restarts from
#      /opt/hometown/current, and hometown-mcp restarts with it and answers
#   2. deploys a second commit (B): both services run it, and hometown-mcp answers
#   3. deploys a commit that cannot start (C) and sees the deployer put B back by itself
#   4. removes what the plain install left in /opt/hometown: the service, hometown-mcp, and the cron jobs still work;
#      then runs the installer again, which must leave the releases and the running service alone
# After every step both markers must be there and the four cron jobs must be the installer's copies.
# Prints "ALL OK" last. What it cannot show: OpenRC as PID 1, the real network, and the real settings and data.
set -eu

# Bump it with the contract. From this version on root fetches the commit from GitHub itself.
HA_DEPLOY_REPO=https://github.com/SDNick484/ha-deploy
HA_DEPLOY_SHA=0937d9738b5f4f50d03361e2a17309cc462715c3

ID=hometown
SERVICE=hometown
SVC_USER=hometown
MCP=hometown-mcp
REPO=SDNick484/hometown-table
DEST=/opt/hometown
CONF=/etc/conf.d/hometown
DATA=/var/lib/hometown
HEALTH=http://127.0.0.1:8782/healthz
MCP_HEALTH=http://127.0.0.1:8783/healthz
CHECKOUT=/srv/apps/hometown-table
ORIGIN=/srv/origin/hometown-table.git
WORK=/srv/origin/work
STATE=/var/lib/ha-deploy-status/$ID.json
OPS_LOG=/var/log/ct210-ops.log
BACKUPS=/var/backups/ct210
CRON_JOBS="daily/hometown-backup daily/hometown-sync daily/hometown-tidy weekly/hometown-scan"

step() { printf '\n==== %s\n' "$*"; }
ok() { printf 'ok: %s\n' "$*"; }
dump() {
	# shellcheck disable=SC2012  # newest two by mtime; the deployer names these logs
	for f in $(ls -t /var/log/ha-deploy/$ID/*.log 2>/dev/null | head -n 2) /var/log/hometown.log /var/log/hometown-mcp.log $OPS_LOG; do
		[ -f "$f" ] && { printf '\n---- %s\n' "$f"; tail -n 60 "$f"; }
	done
	[ -f "$STATE" ] && { printf '\n---- %s\n' "$STATE"; cat "$STATE"; }
	return 0
}
fail() {
	printf '\nFAIL: %s\n' "$*" >&2
	echo "::error title=Release rehearsal failed::$*"
	dump
	exit 1
}
as_deploy() { su -s /bin/sh deploy -c "cd / && $*"; }
git_deploy() { as_deploy "git -c user.name=Rehearsal -c user.email=rehearsal@example.com $*"; }

# ---------------------------------------------------------------- the app
health_key() {   # health_key KEY: that key of the app's /healthz, or nothing
	curl -s -m 5 "$HEALTH" 2>/dev/null |
		python3 -c 'import json, sys; print(json.load(sys.stdin).get(sys.argv[1]) or "")' "$1" 2>/dev/null || true
}
wait_commit() {
	for _ in $(seq 150); do [ "$(health_key commit)" = "$1" ] && return 0; sleep 0.2; done
	return 1
}
state() { python3 -c 'import json, sys; print(eval(sys.argv[2], {"s": json.load(open(sys.argv[1]))}))' "$STATE" "$1"; }
# gunicorn's processes, from /proc: busybox ps cuts long lines. The supervisor's own command line holds gunicorn's
# arguments too, so match the interpreter. The first is the master (the lowest pid).
app_pid() {
	for p in $(find /proc -maxdepth 1 -name '[0-9]*' | sed 's#/proc/##' | sort -n); do
		if { tr '\0' ' ' <"/proc/$p/cmdline"; } 2>/dev/null | grep -q '^[^ ]*python[^ ]* .*gunicorn.* app:app'; then echo "$p"; return 0; fi
	done
}
# app_runs CHDIR DIR: gunicorn got --chdir CHDIR and really runs in DIR (current resolved when it started). The cwd is
# read as the service user: without CAP_SYS_PTRACE root may not read another user's /proc/<pid>/cwd.
app_runs() {
	pid=$(app_pid)
	[ -n "$pid" ] || fail "gunicorn is not running, expected it in $2"
	tr '\0' '\n' <"/proc/$pid/cmdline" | grep -A1 '^--chdir$' | grep -qx "$1" || fail "gunicorn was not started with --chdir $1"
	cwd=$(su-exec $SVC_USER readlink "/proc/$pid/cwd" || true)
	[ "$cwd" = "$2" ] || fail "gunicorn runs in '$cwd', expected $2"
}

# ---------------------------------------------------------------- hometown-mcp, which the installer keeps
mcp_pid() {
	for p in $(find /proc -maxdepth 1 -name '[0-9]*' | sed 's#/proc/##' | sort -n); do
		if { tr '\0' ' ' <"/proc/$p/cmdline"; } 2>/dev/null | grep -q '^/opt/hometown-mcp/venv/bin/python [^ ]*mcp_http.py'; then echo "$p"; return 0; fi
	done
}
mcp_answers() { [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' $MCP_HEALTH 2>/dev/null)" = 200 ]; }
# mcp_runs CODE_DIR DIR WHEN: it runs CODE_DIR/mcp_http.py, in DIR, and its /healthz says it reaches the app
mcp_runs() {
	for _ in $(seq 150); do mcp_answers && break; sleep 0.2; done
	mcp_answers || fail "$MCP does not answer $3"
	pid=$(mcp_pid)
	tr '\0' '\n' <"/proc/$pid/cmdline" | grep -qx "$1/mcp_http.py" || fail "$MCP does not run $1/mcp_http.py $3"
	cwd=$(su-exec $MCP readlink "/proc/$pid/cwd" || true)
	[ "$cwd" = "$2" ] || fail "$MCP runs in '$cwd' $3, expected $2"
}

# ---------------------------------------------------------------- what every step must leave alone
kept() {   # kept WHAT: the markers, and the cron jobs as A's installer wrote them
	grep -q '^# rehearsal marker$' $CONF || fail "$1 lost the marker in $CONF"
	[ "$(cat $DATA/marker)" = marker ] || fail "$1 lost the marker in $DATA"
	for j in $CRON_JOBS; do
		cmp -s "/etc/periodic/$j" "/tmp/new/ops/${j#*/}" && [ -x "/etc/periodic/$j" ] || fail "$1 removed or changed /etc/periodic/$j"
	done
}
run_jobs() {   # run_jobs WHEN: each cron job once, as cron would (no keys and no feeds: there is nothing to fetch)
	: >$OPS_LOG
	rm -rf $BACKUPS
	for j in $CRON_JOBS; do "/etc/periodic/$j" || fail "${j#*/} failed $1"; done
	ls $BACKUPS/*/hometown.db.gz >/dev/null 2>&1 || fail "hometown-backup wrote no copy $1"
	for line in 'hometown-tidy: Cleared Google data' 'hometown-scan: GOOGLE_PLACES_KEY is not set' 'hometown-sync: Visit sync is off'; do
		grep -q "$line" $OPS_LOG || fail "the cron jobs did not log '$line' $1"
	done
}
releases_print() { readlink $DEST/current; find $DEST/releases -exec stat -c '%n %F %s %Y %a %U:%G' {} + | sort; }
dest_holds() { find $DEST -mindepth 1 -maxdepth 1 | sed "s#^$DEST/##" | sort | tr '\n' ' '; }

step "What the host already has: OpenRC, git, curl"
apk add --no-cache openrc git curl su-exec python3 >/dev/null
# OpenRC in a container: it needs to believe it has booted, and that the network (which the services `need`) is there
printf 'rc_sys="docker"\nrc_provide="loopback net"\n' >>/etc/rc.conf
mkdir -p /run/openrc && touch /run/openrc/softlevel

step "ha-deploy at $HA_DEPLOY_SHA"
git clone -q "$HA_DEPLOY_REPO" /usr/local/src/ha-deploy
git -C /usr/local/src/ha-deploy -c advice.detachedHead=false checkout -q "$HA_DEPLOY_SHA"
sh /usr/local/src/ha-deploy/install.sh >/tmp/ha-deploy-install.log 2>&1 || { cat /tmp/ha-deploy-install.log; fail "ha-deploy's install.sh failed"; }

step "The repo: A is the commit under test, B is a good change, C cannot start"
git config --system --add safe.directory '*'
A=$(git -C /src rev-parse HEAD)
PREV=$(git -C /src rev-parse -q --verify 'HEAD^1^{commit}') || fail "/src does not hold the commit before HEAD (CI needs fetch-depth: 2)"
install -d -o deploy -g deploy /srv/origin /srv/apps
git clone -q --bare file:///src "$ORIGIN"
chown -R deploy:deploy "$ORIGIN"
# The deployer fetches https://github.com/<repo>.git, as root's fetch user and as deploy. In this container that
# address is the local repository, so A, B, and C need not be on GitHub.
git config --system "url.file://$ORIGIN.insteadOf" "https://github.com/$REPO.git"
git_deploy "clone -q $ORIGIN $WORK"
git_deploy "-C $WORK checkout -q -B main $A"
as_deploy "echo '# rehearsal: release B' >>$WORK/app.py"
git_deploy "-C $WORK commit -q -am B"
B=$(as_deploy "git -C $WORK rev-parse HEAD")
as_deploy "echo 'raise SystemExit(\"rehearsal: release C cannot start\")' >$WORK/app.py"
git_deploy "-C $WORK commit -q -am C"
C=$(as_deploy "git -C $WORK rev-parse HEAD")
git_deploy "-C $WORK push -q -f $ORIGIN $A:refs/heads/main"
echo "PREV=$PREV A=$A B=$B C=$C"

step "0. the previous commit's installer, a marker in the settings and in the data, then A's installer over it"
mkdir /tmp/old /tmp/new
git -C "$ORIGIN" archive "$PREV" | tar -x -C /tmp/old
sh /tmp/old/installer/build.sh >/dev/null
# hometown-mcp starts only when these two are set; the names are placeholders, and nothing signs in here
printf '%s\n' 'CF_ACCESS_TEAM_DOMAIN="example.cloudflareaccess.com"' 'CF_ACCESS_AUD="rehearsal"' 'MCP_PUBLIC_HOSTS="hometown.example.com"' >$CONF
sh /tmp/old/dist/setup-hometown.sh >/tmp/setup-old.log 2>&1 || { cat /tmp/setup-old.log; fail "the previous commit's installer failed"; }
[ -n "$(health_key ok)" ] || fail "the previous commit's install does not answer /healthz"
mcp_runs $DEST $DEST "after the previous commit's installer"
echo '# rehearsal marker' >>$CONF
su-exec $SVC_USER sh -c "echo marker >$DATA/marker"

git clone -q "https://github.com/$REPO.git" /tmp/new   # as on a host, so COMMIT names the repo
[ "$(git -C /tmp/new rev-parse HEAD)" = "$A" ] || fail "the clone is not at A"
sh /tmp/new/installer/build.sh >/dev/null
sh /tmp/new/dist/setup-hometown.sh >/tmp/setup-new.log 2>&1 || { cat /tmp/setup-new.log; fail "the installer failed over the previous install"; }
wait_commit "$A" || fail "the plain install reports '$(health_key commit)' on /healthz, expected A"
[ "$(health_key status)" = ok ] || fail "/healthz has no status ok"
app_runs $DEST $DEST
mcp_runs $DEST $DEST "after the plain install"
cmp -s /etc/init.d/$SERVICE /tmp/new/deploy/hometown.initd || fail "/etc/init.d/$SERVICE is not deploy/hometown.initd"
kept "the installer"
run_jobs "after the plain install"
ok "installed over the previous commit: both services run from $DEST, /healthz reports A, and the cron jobs run"

step "1. adopt, over the running plain install"
git_deploy "clone -q -b main https://github.com/$REPO.git $CHECKOUT"
cat >/etc/ha-deploy/projects.conf <<REG
$ID name="Hometown Table" mode=release repo=$REPO src=$CHECKOUT dest=$DEST service=$SERVICE user=$SVC_USER health=$HEALTH checks="release"
REG
/opt/ha-deploy/bin/ha-deploy-root sync-doas
as_deploy "ha-deploy manifest-check $CHECKOUT/deploy/app.toml" || fail "deploy/app.toml is not a valid manifest"
as_deploy "ha-deploy manifest-check $CHECKOUT/deploy/app.toml --project $ID" || fail "deploy/app.toml is outside the registry pins"
mcp_before=$(mcp_pid)
as_deploy "ha-deploy adopt $ID" || fail "adopt failed"
wait_commit "$A" || fail "/healthz reports '$(health_key commit)' after adopt, expected A"
app_runs $DEST/current "$DEST/releases/$A"
[ "$(state 's["result"]')" = adopted ] || fail "the state file's result is $(state 's["result"]')"
id deploy-build-$ID >/dev/null 2>&1 || fail "the build did not run as deploy-build-$ID"
cmp -s $DEST/current/deploy/hometown.initd /etc/init.d/$SERVICE || fail "adopt did not install the release's init script"
cmp -s $DEST/COMMIT $DEST/current/COMMIT || fail "the installer's COMMIT is not what the deployer writes"
rc-update show default | grep -q "^ *$SERVICE " || fail "$SERVICE is not in the default runlevel after adopt"
mcp_runs $DEST/current "$DEST/releases/$A" "after adopt"
[ "$(mcp_pid)" != "$mcp_before" ] || fail "adopt did not restart $MCP"
kept adopt
ok "adopted: the app and $MCP run releases/A, and the markers survive"

step "2. deploy B"
git_deploy "-C $WORK push -q $ORIGIN $B:refs/heads/main"
as_deploy "ha-deploy run $ID deploy" >/dev/null || fail "the deploy of B failed"
wait_commit "$B" || fail "/healthz reports '$(health_key commit)', expected B"
app_runs $DEST/current "$DEST/releases/$B"
[ "$(state '(s["result"], s["running"], s["previous"])')" = "('deployed', '$B', '$A')" ] || fail "the state file after B: $(state s)"
loose=$(find $DEST/releases $DEST/current ! -type l \( ! -user root -o -perm -0020 -o -perm -0002 \) | head -n 5)
[ -z "$loose" ] || fail "not root-owned, or writable by others, in a release: $loose"
mcp_runs $DEST/current "$DEST/releases/$B" "after the deploy of B"
kept "the deploy of B"
ok "deployed B: the app and $MCP run releases/B"

step "3. deploy C, which cannot start: the deployer must put B back"
git_deploy "-C $WORK push -q $ORIGIN $C:refs/heads/main"
if as_deploy "ha-deploy run $ID deploy" >/dev/null; then fail "the deploy of C reported success"; fi
wait_commit "$B" || fail "/healthz reports '$(health_key commit)' after the rollback, expected B"
app_runs $DEST/current "$DEST/releases/$B"
[ "$(state 's["result"]')" = rolled_back ] || fail "the state file's result is $(state 's["result"]')"
[ "$(state "'$C' in s['bad']")" = True ] || fail "C is not on the state file's bad list"
kept "the rollback"
# The deployer's rollback stops the app to put the data back, which stops $MCP (it needs the app), and then starts only
# the services in the manifest. The README says to start $MCP by hand then, as step 4 does.
echo "note: after the rollback $MCP is $(rc-service $MCP status 2>&1 | sed -n 's/^.*status: //p')"
ok "C was rolled back: /healthz reports B, C is marked bad, and the markers survive"

step "4. without what the plain install left in $DEST"
find $DEST -mindepth 1 -maxdepth 1 ! -name releases ! -name current -exec rm -rf {} +
[ "$(dest_holds)" = "current releases " ] || fail "$DEST holds: $(dest_holds)"
rc-service $MCP start >/dev/null 2>&1 || fail "$MCP did not start after the rollback"
start=$(date +%s)
rc-service $SERVICE restart >/dev/null 2>&1 || fail "$SERVICE did not restart"
wait_commit "$B" || fail "after a restart /healthz reports '$(health_key commit)', expected B"
echo "note: a restart took $(($(date +%s) - start)) s to answer /healthz"
app_runs $DEST/current "$DEST/releases/$B"
mcp_runs $DEST/current "$DEST/releases/$B" "without the leftovers"
run_jobs "without the leftovers"
kept "removing the leftovers"
ok "the app, $MCP, and the cron jobs need only $DEST/current"

before=$(releases_print)
pid=$(app_pid)
sh /tmp/new/dist/setup-hometown.sh >/tmp/setup-adopted.log 2>&1 || { cat /tmp/setup-adopted.log; fail "the installer failed on an adopted host"; }
grep -q 'deployed by ha-deploy' /tmp/setup-adopted.log || fail "the installer did not say the app is deployed by ha-deploy"
[ "$(releases_print)" = "$before" ] || fail "the installer changed $DEST/releases or $DEST/current"
[ "$(dest_holds)" = "current releases " ] || fail "the installer unpacked into $DEST: $(dest_holds)"
[ "$(app_pid)" = "$pid" ] || fail "the installer restarted $SERVICE"
wait_commit "$B" || fail "after the installer /healthz reports '$(health_key commit)', expected B"
mcp_runs $DEST/current "$DEST/releases/$B" "after the installer ran on the adopted host"
kept "the installer, on an adopted host,"
ok "the installer left the releases and the running service alone, and restarted $MCP"

rc-service $MCP stop >/dev/null 2>&1 || true
rc-service $SERVICE stop >/dev/null 2>&1 || true
printf '\nALL OK\n'
