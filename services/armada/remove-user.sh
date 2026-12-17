#!/bin/bash
# Take a lab member's cirrus Armada access away: their queue, RustFS user, policy
# and Secret. Their bucket armada-<queue> and its data are kept until an owner
# decides what to do with them.
#
#   ./remove-user.sh <queue-name>
#
# Cancel the queue's jobs first (armadactl cancel); this script does not, and the
# key stops working under any job still running. Needs armadactl with a `cirrus` context and an Armada login in
# boettiger-lab:owners, plus what user-storage.sh needs.
set -euo pipefail
QUEUE="${1:?usage: $0 <queue-name>}"
CONTEXT="${ARMADA_CONTEXT:-cirrus}"
if armadactl -c "$CONTEXT" get queue "$QUEUE" >/dev/null 2>&1; then
  armadactl -c "$CONTEXT" delete queue "$QUEUE"
else
  echo "No queue $QUEUE on $CONTEXT."
fi
"$(dirname "$0")/user-storage.sh" remove "$QUEUE"
