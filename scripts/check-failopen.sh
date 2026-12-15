#!/usr/bin/env bash
# Live test of fail-open. With both services running and DNS enforced, stops the gateway and watches lookups
# open for the configured limit (1 minute here), close, and recover when the gateway returns.
# DNS is enforced for about 5 minutes. A systemd timer stops both services and removes the test drop-in after
# 600 s even if this script dies. sudo is kept alive while it runs.
set -u
cd / || exit 1
REPO="$HOME/work-dns"
GWU=work-dns-gateway
AGU=work-dns-agent
STATE=/var/lib/work-dns-gw
TIMER=work-dns-test-timeout
DROPIN_DIR=/run/systemd/system/$AGU.service.d
DROPIN=$DROPIN_DIR/test-failopen.conf
KEEP=""

cleanup() {
  trap - EXIT INT TERM
  sudo systemctl stop "$AGU" >/dev/null 2>&1
  sudo systemctl stop "$GWU" >/dev/null 2>&1
  sudo rm -f "$DROPIN"
  sudo rmdir "$DROPIN_DIR" >/dev/null 2>&1
  sudo systemctl daemon-reload >/dev/null 2>&1
  sudo systemctl stop "$TIMER.timer" >/dev/null 2>&1
  sudo systemctl reset-failed "$AGU" "$GWU" >/dev/null 2>&1
  if [ -n "$KEEP" ]; then kill "$KEEP" 2>/dev/null; fi
  rm -f /tmp/qf.bin
}
trap cleanup EXIT INT TERM

since() { awk -v a="$1" -v b="$(date +%s.%N)" 'BEGIN{printf "%.0f", b-a}'; }
probe() { node "$REPO/scripts/dns-probe.mjs" "$1" 4000; }
queue_lines() { sudo sh -c 'wc -l < /var/lib/work-dns/queue.json 2>/dev/null || echo 0' | tr -d ' '; }

[ -f "$REPO/scripts/dns-probe.mjs" ] || { echo "missing $REPO/scripts/dns-probe.mjs"; exit 1; }
getent passwd work-dns-gw >/dev/null || { echo "the work-dns-gw account is missing"; exit 1; }
for f in /etc/systemd/system/work-dns-gateway.service /etc/systemd/system/work-dns-agent.service; do
  [ -f "$f" ] || { echo "missing unit: $f"; exit 1; }
done
grep -q 'AGENT_FAIL_OPEN_MAX_MINUTES' /opt/work-dns/apps/agent/dist/config.js || { echo "the deployed agent does not know AGENT_FAIL_OPEN_MAX_MINUTES: run scripts/deploy-local.sh"; exit 1; }
sudo -v || exit 1
( while true; do sudo -n true 2>/dev/null; sleep 50; done ) &
KEEP=$!
for u in "$AGU" "$GWU"; do
  if systemctl is-active --quiet "$u"; then echo "$u is already running: stop it first"; exit 1; fi
done
if ss -ltn | grep -q ':8053 '; then echo "port 8053 is busy"; exit 1; fi
if ss -lun | grep -q ':53 '; then echo "udp port 53 is busy"; exit 1; fi
echo "deployed build: $(cat /opt/work-dns/DEPLOYED_COMMIT)"

printf '\x00\x00\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x04mail\x06google\x03com\x00\x00\x01\x00\x01' > /tmp/qf.bin
code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/dns-message' --data-binary @/tmp/qf.bin https://1.0.0.1/dns-query)
if [ "$code" != "200" ]; then
  echo "the fallback resolver 1.0.0.1 is not reachable from this network (HTTP $code): fail-open could not open here"
  exit 1
fi
echo "fallback resolver 1.0.0.1 is reachable from this network"

sudo systemd-run --quiet --on-active=600 --unit="$TIMER" /bin/sh -c "systemctl stop $AGU $GWU; rm -f $DROPIN; systemctl daemon-reload" || { echo "could not set the safety timer"; exit 1; }
sudo sh -c "rm -f $STATE/audit.db $STATE/audit.db-wal $STATE/audit.db-shm"
sudo mkdir -p "$DROPIN_DIR"
printf '[Service]\nEnvironment=AGENT_FAIL_OPEN_MAX_MINUTES=1\n' | sudo tee "$DROPIN" > /dev/null
sudo systemctl daemon-reload
Q0=$(queue_lines)

SINCE=$(date '+%Y-%m-%d %H:%M:%S')
sudo systemctl start "$GWU"
up=0
for i in $(seq 1 50); do
  if curl -s -o /dev/null http://127.0.0.1:8053/health; then up=1; break; fi
  sleep 0.2
done
if [ "$up" != 1 ]; then
  echo "the gateway service did not come up:"
  journalctl -u "$GWU" --since "$SINCE" --no-pager -o cat | tail -n 15
  exit 1
fi

ASINCE=$(date '+%Y-%m-%d %H:%M:%S')
sudo systemctl start "$AGU"
ok=0
for i in $(seq 1 100); do
  if journalctl -u "$AGU" --since "$ASINCE" --no-pager -o cat 2>/dev/null | grep -q 'agent running'; then ok=1; break; fi
  if ! systemctl is-active --quiet "$AGU"; then break; fi
  sleep 0.3
done
if [ "$ok" != 1 ]; then
  echo "the agent service did not reach 'agent running':"
  journalctl -u "$AGU" --since "$ASINCE" --no-pager -o cat | tail -n 15
  exit 1
fi
echo "both services running; DNS is enforced; fail-open limit is 1 minute"

echo "--- baseline: gateway up"
echo "facebook.com (expect rcode 3, blocked): $(probe facebook.com)"
echo "mail.google.com (expect rcode 0, answered): $(probe mail.google.com)"

echo "--- stopping the gateway service: the agent keeps running"
T0=$(date +%s.%N)
sudo systemctl stop "$GWU"
for i in $(seq 1 14); do
  echo "  +$(since "$T0") s  facebook.com: $(probe facebook.com)"
  sleep 6
done

echo "--- starting the gateway service again"
T1=$(date +%s.%N)
sudo systemctl start "$GWU"
up=0
for i in $(seq 1 50); do
  if curl -s -o /dev/null http://127.0.0.1:8053/health; then up=1; break; fi
  sleep 0.2
done
if [ "$up" != 1 ]; then echo "the gateway did not come back"; exit 1; fi
for i in 1 2 3 4 5; do
  echo "  +$(since "$T1") s after the restart  facebook.com: $(probe facebook.com)"
  sleep 2
done
sleep 15

echo "--- clean stop of both services"
sudo systemctl stop "$AGU"
echo "agent result: $(systemctl show -p Result --value "$AGU")"
grep -E '^nameserver' /etc/resolv.conf
sudo systemctl stop "$GWU"
echo "gateway result: $(systemctl show -p Result --value "$GWU")"

echo "--- results"
echo "agent restarts: $(systemctl show -p NRestarts --value "$AGU")"
echo "agent journal, outage lines:"
journalctl -u "$AGU" --since "$ASINCE" --no-pager -o cat | grep -E 'gateway unreachable|time limit|fallback resolver failed' | cut -c1-200 | head -n 6
echo "offline records added to the local queue file (never delivered): $(( $(queue_lines) - Q0 ))"
echo "agent outbox bytes (0 means every event was confirmed):"
sudo wc -c /var/lib/work-dns/agent-outbox.jsonl
echo "--- audit log"
sudo -u work-dns-gw node --input-type=module -e "const { SqliteEventStore } = await import('/opt/work-dns/packages/events/dist/index.js'); const s = new SqliteEventStore('$STATE/audit.db'); const counts = {}; for (const e of s.readAll('comp-demo')) { const p = e.payload; const k = e.type + ' (' + (p.source ?? 'witnessed') + ')'; counts[k] = (counts[k] ?? 0) + 1; if (e.type.startsWith('fail_open')) console.log('  written', e.occurredAt.slice(11, 19), 'device time', (p.deviceReportedAt ?? '').slice(11, 19), e.type, p.cause ?? p.reason ?? '', 'maxMinutes=' + (p.maxMinutes ?? '-'), 'duration=' + (p.durationSeconds ?? '-') + 's'); } console.log(counts); console.log(s.verify('comp-demo')); s.close();"
