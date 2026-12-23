#!/usr/bin/env bash
# A cirrus Armada user's own RustFS bucket and key (cluster-ops#156).
#
#   ./user-storage.sh add QUEUE [LOGIN]   # bucket, user, policy, Secret; re-runnable
#   ./user-storage.sh rotate QUEUE   # new key, Secret updated
#   ./user-storage.sh remove QUEUE   # user, policy, Secret; bucket and data kept
#
# QUEUE is the user's queue name (the lowercased GitHub login, as add-user.sh sets
# it). Creates bucket armada-QUEUE on rustfs-s3, RustFS user armada-QUEUE with
# policy armada-QUEUE-readwrite, and Secret rustfs-armada-QUEUE in armada-jobs.
# The key can list, read, write and delete objects in that one bucket and nothing
# else: no other bucket, no bucket create or delete, no listing of all buckets.
# Projects are prefixes inside the bucket (armada-QUEUE/PROJECT/...).
#
# The key can also read and write the user's personal folder users/LOGIN/ in bucket
# `users`, which notebooks reach with temporary keys from a Dex login
# (platform/rustfs/users-space.sh). That folder is how an agent in a notebook hands
# data to the Armada jobs it dispatches, and gets results back. LOGIN is the GitHub
# login with its exact capitals, because that is what the notebook's policy uses.
# add-user.sh passes it; it is kept as an annotation on the Secret, so a re-run
# without LOGIN reuses it, and it defaults to QUEUE.
#
# The key can also write the user's folder QUEUE/ in bucket public-armada, which
# anyone can read and list without a key (https://s3.carlboettiger.info/public-armada/).
# That bucket is for outputs meant to leave the cluster: other workflows and NRP
# jobs read or copy them anonymously, so no NRP credential is needed on cirrus.
# One bucket serves every user and project (public-armada/QUEUE/PROJECT/...); a
# user's key cannot write another user's folder. `add` creates the bucket and sets
# its anonymous read policy if they are missing; `remove` leaves the folder.
#
# Jobs use it with envFrom on the Secret. It carries the key pair plus the endpoint
# and an rclone remote named `rustfs`, so `rclone copy out rustfs:armada-QUEUE/x/`
# and boto3 or the AWS CLI work without further configuration.
#
# The secret key is generated here, sent to rc over stdin and written only to the
# Secret. Runs rc in a throwaway pod with the root key from Secret
# rustfs/rustfs-s3-root, as platform/rustfs/guest-upload.sh does. Needs kubectl
# with rights to read that Secret and to write Secrets in armada-jobs.
set -euo pipefail
CMD=${1:-}; NAME=${2:-}
[[ "$CMD" =~ ^(add|rotate|remove)$ && "$NAME" =~ ^[a-z0-9][a-z0-9-]{0,38}$ ]] \
  || { echo "usage: $0 add|rotate|remove QUEUE   (QUEUE: lowercase letters, digits, -)"; exit 1; }
BUCKET=armada-$NAME RUSER=armada-$NAME POLICY=armada-$NAME-readwrite
NS=armada-jobs SECRET=rustfs-armada-$NAME PUBLIC=public-armada
LOGIN=${3:-$(kubectl -n "$NS" get secret "$SECRET" -o jsonpath='{.metadata.annotations.boettiger-lab/github-login}' 2>/dev/null || true)}
LOGIN=${LOGIN:-$NAME}
[[ "$LOGIN" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]] || { echo "bad GitHub login: $LOGIN"; exit 1; }
ENDPOINT=http://rustfs-s3.rustfs.svc:9000

rc_pod() {   # stdin = shell script run inside the rc pod, alias `s` = root
  # kubectl run -i attaches to the container NAMED AFTER THE POD.
  local n="rc-armada-$$"
  kubectl -n rustfs run "$n" --rm -i --restart=Never --quiet --image=rustfs/rc:latest \
    --overrides='{"spec":{"containers":[{"name":"'"$n"'","image":"rustfs/rc:latest","stdin":true,"stdinOnce":true,
      "command":["sh","-c","rc alias set s http://rustfs-s3.rustfs.svc:9000 \"$AK\" \"$SK\" >/dev/null && sh -s"],
      "env":[{"name":"AK","valueFrom":{"secretKeyRef":{"name":"rustfs-s3-root","key":"access-key"}}},
             {"name":"SK","valueFrom":{"secretKeyRef":{"name":"rustfs-s3-root","key":"secret-key"}}}]}]}}'
}

write_secret() {   # $1 = secret key
  kubectl -n "$NS" create secret generic "$SECRET" --dry-run=client -o yaml \
    --from-literal=AWS_ACCESS_KEY_ID="$RUSER" \
    --from-file=AWS_SECRET_ACCESS_KEY=<(printf '%s' "$1") \
    --from-literal=AWS_ENDPOINT_URL="$ENDPOINT" \
    --from-literal=AWS_REGION=us-east-1 \
    --from-literal=RCLONE_CONFIG_RUSTFS_TYPE=s3 \
    --from-literal=RCLONE_CONFIG_RUSTFS_PROVIDER=Other \
    --from-literal=RCLONE_CONFIG_RUSTFS_ENV_AUTH=true \
    --from-literal=RCLONE_CONFIG_RUSTFS_ENDPOINT="$ENDPOINT" \
    --from-literal=RCLONE_CONFIG_RUSTFS_FORCE_PATH_STYLE=true \
    --from-literal=RCLONE_S3_NO_CHECK_BUCKET=true \
    | kubectl label --local -f - -o yaml boettiger-lab/armada-queue="$NAME" \
    | kubectl annotate --local -f - -o yaml boettiger-lab/github-login="$LOGIN" \
    | kubectl apply -f -
}

if [ "$CMD" = remove ]; then
  rc_pod <<EOF
set -x
rc admin policy detach s $POLICY --user $RUSER || true
rc admin user rm s $RUSER || true
rc admin policy rm s $POLICY || true
EOF
  kubectl -n "$NS" delete secret "$SECRET" --ignore-not-found
  echo "Removed $RUSER, $POLICY and $SECRET. Bucket $BUCKET and folder $PUBLIC/$NAME/ are kept."
  exit 0
fi

if [ "$CMD" = rotate ]; then
  KEY=$(openssl rand -hex 24)
  RESULT=$(rc_pod <<EOF || true
export NEWKEY='$KEY'
rc admin user passwd s $RUSER --password-from-env NEWKEY >/dev/null && echo ROTATED
EOF
)
  grep -q ROTATED <<<"$RESULT" || { echo "$RESULT"; echo "FAILED: key for $RUSER not rotated"; exit 1; }
  write_secret "$KEY"
  echo "Rotated $RUSER. Running jobs keep the old key until they restart, and it no longer works."
  exit 0
fi

# add: re-runnable. The bucket is created if missing and the policy is (re)written
# on every run (RustFS replaces a policy of the same name). An existing user keeps
# its key, so running jobs are not disturbed; a new user gets a key and the Secret.
NEWUSER=yes
kubectl -n "$NS" get secret "$SECRET" >/dev/null 2>&1 && NEWUSER=no
KEY=$(openssl rand -hex 24)
RESULT=$(rc_pod <<EOF || true
rc bucket list s 2>/dev/null | grep -q " $BUCKET/" || rc bucket create s/$BUCKET
rc bucket list s 2>/dev/null | grep -q " $PUBLIC/" || rc bucket create s/$PUBLIC
cat > /tmp/anon.json <<'JSON'
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Principal":{"AWS":["*"]},"Action":["s3:GetBucketLocation","s3:ListBucket"],
  "Resource":["arn:aws:s3:::$PUBLIC"]},
 {"Effect":"Allow","Principal":{"AWS":["*"]},"Action":["s3:GetObject"],
  "Resource":["arn:aws:s3:::$PUBLIC/*"]}]}
JSON
rc bucket anonymous set-json /tmp/anon.json s/$PUBLIC >/dev/null && echo PUBLIC-OK
cat > /tmp/p.json <<'JSON'
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["s3:ListBucket","s3:ListBucketMultipartUploads","s3:GetBucketLocation"],
  "Resource":["arn:aws:s3:::$BUCKET"]},
 {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],
  "Resource":["arn:aws:s3:::$BUCKET/*"]},
 {"Effect":"Allow","Action":["s3:GetBucketLocation"],"Resource":["arn:aws:s3:::users"]},
 {"Effect":"Allow","Action":["s3:ListBucket","s3:ListBucketMultipartUploads"],"Resource":["arn:aws:s3:::users"],
  "Condition":{"StringLike":{"s3:prefix":["$LOGIN/","$LOGIN/*"]}}},
 {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],
  "Resource":["arn:aws:s3:::users/$LOGIN/*"]},
 {"Effect":"Allow","Action":["s3:GetBucketLocation"],"Resource":["arn:aws:s3:::$PUBLIC"]},
 {"Effect":"Allow","Action":["s3:ListBucket","s3:ListBucketMultipartUploads"],"Resource":["arn:aws:s3:::$PUBLIC"],
  "Condition":{"StringLike":{"s3:prefix":["$NAME/","$NAME/*"]}}},
 {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],
  "Resource":["arn:aws:s3:::$PUBLIC/$NAME/*"]}]}
JSON
rc admin policy create s $POLICY /tmp/p.json 2>&1 | tail -1
if rc admin user info s $RUSER >/dev/null 2>&1; then
  echo USER-EXISTS
else
  rc admin user add s $RUSER '$KEY' >/dev/null && echo USER-CREATED
fi
rc admin policy attach s $POLICY --user $RUSER >/dev/null 2>&1 || true
rc bucket list s 2>/dev/null | grep -q " $BUCKET/" && echo BUCKET-OK
rc admin user ls s 2>&1 | grep -F "$RUSER (policies: $POLICY" && echo USER-OK
EOF
)
echo "$RESULT"
grep -q BUCKET-OK <<<"$RESULT" && grep -q USER-OK <<<"$RESULT" && grep -q PUBLIC-OK <<<"$RESULT" \
  || { echo "FAILED: $BUCKET, $PUBLIC or $RUSER not set up (see above)"; exit 1; }
if grep -q USER-CREATED <<<"$RESULT"; then
  write_secret "$KEY"
elif [ "$NEWUSER" = no ]; then
  kubectl -n "$NS" annotate secret "$SECRET" --overwrite boettiger-lab/github-login="$LOGIN" >/dev/null
elif [ "$NEWUSER" = yes ]; then
  echo "FAILED: $RUSER exists but Secret $SECRET does not; run: $0 rotate $NAME"; exit 1
fi
echo "Ready: bucket $BUCKET, folders users/$LOGIN/ and $PUBLIC/$NAME/ (public), Secret $SECRET in $NS."
