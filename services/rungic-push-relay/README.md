# Rungic push relay

Rungic phone gateways call this relay over HTTPS with mutual TLS. The relay sends Apple push
notifications to the gateway's paired iPhones (VoIP pushes for incoming calls, alert pushes for
SMS) and Firebase Cloud Messaging data messages to its paired Android devices. APNs uses token auth
(.p8); FCM uses HTTP v1 with a service-account key (OAuth2 access tokens signed with jwt-kit). The relay never sees message contents: caller numbers and SMS text
arrive already sealed (an opaque base64 `sealed` field) and are passed through unchanged.

Design background (Chinese): `docs/125-rungic-link-push.md`. Where it differs, this README and the
code are current: there is no SMS coalescing (each SMS is its own notification, no collapse id),
the store is a JSON file rather than SQLite, and request logs go to stdout.

Stack: Swift 6.2, Vapor 4, `vapor/apns` 5.1.0 (APNSwift 7), `vapor/jwt-kit` 5.9 (FCM's OAuth2 assertion).

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `RELAY_PORT` | `47400` | Listen port on 0.0.0.0. |
| `RELAY_TLS_CERT`, `RELAY_TLS_KEY` | required for `serve` | PEM paths of the relay's own self-signed certificate and key. Gateways pin the SHA-256 of its DER; no CA. |
| `APNS_KEY_PATH` | required | The .p8 key file. Mount it read-only; it is never logged or printed. |
| `APNS_KEY_ID`, `APNS_TEAM_ID` | required | Key id and team id. |
| `APNS_TOPIC` | required | App bundle id (`com.kevinzhow.rungiclink`). VoIP pushes use `APNS_TOPIC.voip`. |
| `FCM_SERVICE_ACCOUNT` | `/opt/rungic-push-relay/fcm-service-account.json` if that file exists, else off | Firebase service-account key (JSON) for Android pushes. Mount it read-only; its contents are never logged or printed. `off` turns Android pushes off. Without it Android devices can still register and their pushes answer 503. |
| `FCM_PACKAGE` | `com.rungic.link` | The Android app's package; an Android registration's `topic` must equal it. |
| `RELAY_DATA` | `/data` | Directory of `relay.json` (directory 0700, file 0600). |
| `LOG_LEVEL` | `info` | Level of Vapor's own messages (stderr). |

The relay refuses to start if the APNs key, or a configured FCM service account, cannot be read.
At start it logs `FCM: project <id>, Android package <package>` (or that there is no FCM account).

## TLS and identity

- TLS 1.3 only, HTTP/1.1, client certificate required. Any non-empty client chain is accepted.
- Gateway id = lowercase hex SHA-256 of the leaf client certificate's DER.
- Registration is automatic: the first valid request from an unknown gateway id creates its
  record, at most 10 new gateways per source IP per hour. `GET /v1/health` does not register.
- The relay must terminate TLS itself; a TLS-terminating proxy in front would hide the client
  certificate.

## API

JSON in and out. Errors are `{"error":{"code":"...","message":"..."}}`.
`{device}` is the app's identity id: exactly 64 lowercase hex characters (else 400 `invalid`).

| Request | Body | Answer |
|---|---|---|
| `GET /v1/health` | | 200 `{"ok":true}` |
| `PUT /v1/devices/{device}` | `{"voipToken": hex\|null, "alertToken": hex\|null, "topic": APNS_TOPIC, "environment": "production"\|"sandbox"}` | 204. Tokens: hex, even length, 32..400 chars, at least one. Upsert per (gateway, device). |
| `PUT /v1/devices/{device}` (Android) | `{"fcmToken": "...", "topic": FCM_PACKAGE}` | 204. `fcmToken`: 32..4096 chars of `A-Z a-z 0-9 - _ :`; no APNs tokens and no `environment` alongside it. |
| `DELETE /v1/devices/{device}` | | 204, also when it did not exist |
| `POST /v1/devices/{device}/call` | `{"call": "1..128 chars", "sealed": "base64 <= 3000, optional"}` | 200 `{"apnsId": "..."}` (Android: `{"fcmId": "..."}`); 404 `not_found` without a voipToken (or fcmToken) |
| `POST /v1/devices/{device}/sms` | `{"count": 1..99, "sealed": "base64 <= 3000, optional"}` | 200 `{"apnsId": "..."}` (Android: `{"fcmId": "..."}`); 404 `not_found` without an alertToken (or fcmToken) |

A gateway only ever sees its own devices: the same device id under another gateway is a separate
record, and another gateway's device answers 404 (or a no-op 204 for DELETE).

Pushes:

- call: push type `voip`, topic `APNS_TOPIC.voip`, priority 10, expiration 0,
  payload `{"rl":{"v":1,"kind":"call","call":...,"sealed":...}}`.
- sms: push type `alert`, topic `APNS_TOPIC`, title "Rungic Link", body "新短信" (count 1) or
  "N 条新短信", sound default, thread-id `sms`, mutable-content 1, priority 10, expiration now + 24 h,
  no collapse id, plus `"rl":{"v":1,"kind":"sms","count":N,"sealed":...}`.
- The device record's `environment` picks the APNs endpoint (one client each for production and
  sandbox).
- Android (a record with `fcmToken`): one FCM HTTP v1 `messages:send` per push, data only (no
  `notification`, the app builds its own notification or call UI), `android.priority` `HIGH`.
  call: `ttl` `60s`, data `{"v":"1","kind":"call","call":...,"sealed":...}`;
  sms: `ttl` `86400s`, data `{"v":"1","kind":"sms","count":"N","sealed":...}`.
  The OAuth2 access token (scope `firebase.messaging`) is cached until 60 s before it expires; one
  fetch at a time; FCM 401 drops it so the next push fetches a new one.

APNs failures:

- `BadDeviceToken`, `Unregistered`, `DeviceTokenNotForTopic`: the token is removed from the record
  (the record is deleted when no token is left); 410 `token_invalid` with the APNs reason as message.
- Any other APNs error: 502 `apns_error` with the reason. No answer from APNs: 503 `unavailable`.

FCM failures:

- `UNREGISTERED`, `INVALID_ARGUMENT`, `SENDER_ID_MISMATCH`: the fcmToken and its record are removed;
  410 `token_invalid` with the FCM error code as message.
- Any other FCM error, or Google refusing the OAuth2 assertion: 502 `fcm_error`. No answer from FCM
  or Google: 503 `unavailable`. No service account configured: 503 `unavailable`.

Rate limits (in memory, fixed windows; 429 `rate_limited` with `Retry-After` seconds):

- per gateway: calls 10/minute and 200/day; SMS 30/minute and 500/day; PUT+DELETE 30/hour;
- per source IP: 10 new gateways/hour;
- global: 50 pushes/second.

## Store

`$RELAY_DATA/relay.json`, written atomically (temp file, fsync, rename) on every change:
`{"version":1,"gateways":[{"id","created","lastSeen"}],"devices":[{"gateway","device","voipToken","alertToken","fcmToken","topic","environment","updated"}]}`.
`fcmToken` is written only for Android records, so stores written before it load unchanged.
`lastSeen` is updated at most once an hour.

## Logs

stdout carries one JSON line per request: `t`, `gw` (first 8 hex), `dev` (first 8 hex or null),
`route`, `status`, `apns`, `reason`, `apnsId`, `fcm` (FCM's HTTP status, Android pushes only; `reason` is then
FCM's error code), `ms`, `limited`. The source IP (truncated to /24 or
/48) appears as `ip` only on new-gateway creation (`"newGateway":true`) and on 429. Tokens, `sealed`,
call ids, certificates and the key are never logged. Vapor's own messages go to stderr.

## APNs auth check

```
rungic-push-relay apns-check --environment production|sandbox --kind alert|voip
```

Sends one push to the invalid token `00…00` (64 zeros) with the configured key and prints
`{"environment":..,"kind":..,"reason":..,"status":..}`. Exit 0 when APNs answers `BadDeviceToken`
(the key, team and topic were accepted), 1 otherwise. Needs only the `APNS_*` variables.

## FCM auth check

```
rungic-push-relay fcm-check
```

Sends one data message to a made-up registration token with the configured service account and prints
`{"reason":..,"status":..}`. Exit 0 when FCM answers `INVALID_ARGUMENT` or `UNREGISTERED`
(the account's access token was accepted for the project), 1 otherwise. Needs the `APNS_*` variables
as well (the command is set up after APNs) and a service account.

## Build and test

Build and test in Docker on an x86_64 host (K8), e.g.:

```
docker run --rm --memory 12g --cpus 8 \
  -v "$PWD":/src -v /mnt/data/tmp/Alice/push-build/spm-cache:/root/.cache -w /src \
  swift:6.2-noble swift test

docker build -t rungic-push-relay:dev .
```

The tests use a fake APNs client and header-injected identity (XCTVapor), plus one real
mutual-TLS test that generates throwaway certificates at run time. The FCM tests run a fake Google
token endpoint and a fake FCM endpoint on 127.0.0.1 and sign with an RSA key generated at run time.

Run:

```
docker run -d --name rungic-push-relay -p 47400:47400 \
  -v /path/relay-tls:/tls:ro -v /path/apns:/apns:ro -v rungic-relay-data:/data \
  -e RELAY_TLS_CERT=/tls/relay.pem -e RELAY_TLS_KEY=/tls/relay.key \
  -e APNS_KEY_PATH=/apns/key.p8 -e APNS_KEY_ID=... -e APNS_TEAM_ID=... \
  -e APNS_TOPIC=com.kevinzhow.rungiclink \
  -v /opt/rungic-push-relay/fcm-service-account.json:/opt/rungic-push-relay/fcm-service-account.json:ro \
  rungic-push-relay:dev
```

The container runs as the non-root user `relay` (uid 999): mounted key files must be readable by it.
