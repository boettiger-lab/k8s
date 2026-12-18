#!/usr/bin/env bash
# Personal space on rustfs-s3 for every lab member: bucket `users`, one folder per
# GitHub login, reached with temporary keys from a Dex login (STS).
#
#   bash platform/rustfs/users-space.sh
#
# Creates the bucket if missing and writes policy `boettiger-lab:current-members`
# from policy-current-members.json (RustFS replaces a policy of the same name, so
# re-running applies edits). RustFS maps each value of the Dex token's `groups`
# claim to the policy of that name, so every member of that GitHub team gets read
# and write on users/<login>/ and nothing else in the bucket; `${jwt:preferred_username}`
# is the GitHub login, capitals included. No step is needed per user.
#
# Check afterwards with: bash platform/rustfs/sts-check.sh
# Runs rc in a throwaway pod with the root key, as guest-upload.sh does.
set -euo pipefail
cd "$(dirname "$0")"
BUCKET=users POLICY=boettiger-lab:current-members

rc_pod() {   # stdin = shell script run inside the rc pod, alias `s` = root
  local n="rc-users-$$"
  kubectl -n rustfs run "$n" --rm -i --restart=Never --quiet --image=rustfs/rc:latest \
    --overrides='{"spec":{"containers":[{"name":"'"$n"'","image":"rustfs/rc:latest","stdin":true,"stdinOnce":true,
      "command":["sh","-c","rc alias set s http://rustfs-s3.rustfs.svc:9000 \"$AK\" \"$SK\" >/dev/null && sh -s"],
      "env":[{"name":"AK","valueFrom":{"secretKeyRef":{"name":"rustfs-s3-root","key":"access-key"}}},
             {"name":"SK","valueFrom":{"secretKeyRef":{"name":"rustfs-s3-root","key":"secret-key"}}}]}]}}'
}

RESULT=$(rc_pod <<SH || true
rc bucket list s 2>/dev/null | grep -q " $BUCKET/" || rc bucket create s/$BUCKET
cat > /tmp/p.json <<'JSON'
$(cat policy-current-members.json)
JSON
rc admin policy create s '$POLICY' /tmp/p.json 2>&1 | tail -1
rc bucket list s 2>/dev/null | grep -q " $BUCKET/" && echo BUCKET-OK
rc admin policy info s '$POLICY' 2>&1 | grep -q 'preferred_username' && echo POLICY-OK
SH
)
echo "$RESULT"
grep -q BUCKET-OK <<<"$RESULT" && grep -q POLICY-OK <<<"$RESULT" \
  || { echo "FAILED: bucket $BUCKET or policy $POLICY not set up (see above)"; exit 1; }
echo "Ready: bucket $BUCKET, policy $POLICY. Check with: bash platform/rustfs/sts-check.sh"
