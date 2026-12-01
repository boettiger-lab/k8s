# Init-container image for the operator's migration Jobs (Scheduler and Lookout
# `migrationDbWaitImage`, k8s#263). The init container runs `nc -z` until
# Postgres answers, then `psql` to create the database. The operator default,
# postgres:15.2-alpine, carries a critical (krb5); current postgres:*-alpine
# images carry gosu's Go stdlib critical and server packages this never uses.
# Plain Alpine with just the client tools carries neither.
FROM alpine:3.24
RUN apk add --no-cache postgresql-client netcat-openbsd
USER 65532:65532
