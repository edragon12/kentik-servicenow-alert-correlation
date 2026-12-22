#!/usr/bin/env bash
# Send three fake Kentik "Are you Down" events to ServiceNow Event Management,
# shaped like the events produced by kentik_servicenow_event.json.tmpl.
#
#   ./send_test_events.sh 2            open the three alerts (severity 2 = Major)
#   ./send_test_events.sh 2 children   open only the two downstream (dist) alerts
#   ./send_test_events.sh 2 core       open only the head-end (core) alert
#   ./send_test_events.sh 0            clear the three alerts (severity 0)
#   DRY_RUN=1 ./send_test_events.sh 2  print the JSON payload and do not send
#
# Settings (environment variables):
#   SNOW_URL        https://<instance>.service-now.com   (required unless DRY_RUN=1)
#   SNOW_USER       ServiceNow user with the evt_mgmt_integration role (required unless DRY_RUN=1)
#   HEADEND_NODE    head-end switch name           (default: core-sw-01, sent with tier:core)
#   DIST_NODE_1     downstream router name        (default: edge-rtr-01, sent with tier:dist)
#   DIST_NODE_2     downstream access point name  (default: access-ap-01, sent with tier:dist)
#   HEADEND_LABEL   value of the headend label    (default: same as HEADEND_NODE)
#   POLICY_NAME     alert type                    (default: Are you Down)
#
# The password is never stored: curl asks for it (-u user).
set -euo pipefail

SEV="${1:-}"
WHICH="${2:-all}"
case "$SEV" in
  0|1|2|3|4|5) ;;
  *) echo "usage: $0 <severity 0-5> [all|children|core]   (2 = open, 0 = clear)" >&2; exit 2 ;;
esac
case "$WHICH" in
  all|children|core) ;;
  *) echo "second argument must be all, children or core" >&2; exit 2 ;;
esac

HEADEND_NODE="${HEADEND_NODE:-core-sw-01}"
DIST_NODE_1="${DIST_NODE_1:-edge-rtr-01}"
DIST_NODE_2="${DIST_NODE_2:-access-ap-01}"
HEADEND_LABEL="${HEADEND_LABEL:-$HEADEND_NODE}"
POLICY_NAME="${POLICY_NAME:-${DOWN_POLICY:-Are you Down}}"
export SEV WHICH HEADEND_NODE DIST_NODE_1 DIST_NODE_2 HEADEND_LABEL POLICY_NAME

PAYLOAD="$(python3 - <<'PY'
import json, os
e = os.environ
sev = e["SEV"]
state = "cleared" if sev == "0" else "alarm"
devices = []
if e["WHICH"] in ("all", "children"):
    devices += [(e["DIST_NODE_1"], "dist"), (e["DIST_NODE_2"], "dist")]
if e["WHICH"] in ("all", "core"):
    devices += [(e["HEADEND_NODE"], "core")]
records = []
for node, tier in devices:
    info = {"headend": e["HEADEND_LABEL"], "tier": tier,
            "kentik_labels": "headend:%s,tier:%s" % (e["HEADEND_LABEL"], tier)}
    records.append({
        "source": "Kentik",
        "node": node,
        "type": e["POLICY_NAME"],
        "severity": sev,
        "message_key": "group-test-%s-%s" % (node, e["POLICY_NAME"]),
        "description": "[TEST] %s %s on %s" % (e["POLICY_NAME"], state, node),
        "additional_info": json.dumps(info),
    })
print(json.dumps({"records": records}, indent=2))
PY
)"

if [ "${DRY_RUN:-0}" = "1" ]; then
  printf '%s\n' "$PAYLOAD"
  exit 0
fi

: "${SNOW_URL:?set SNOW_URL to https://<instance>.service-now.com}"
: "${SNOW_USER:?set SNOW_USER to the ServiceNow integration user}"
URL="${SNOW_URL%/}/api/global/em/jsonv2"

printf '%s' "$PAYLOAD" | curl --silent --show-error --fail-with-body \
  --user "$SNOW_USER" \
  --header 'Content-Type: application/json' \
  --header 'Accept: application/json' \
  --data @- \
  "$URL"
echo
