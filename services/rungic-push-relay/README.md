# Rungic push relay

Rungic phone gateways call this relay over HTTPS with mutual TLS. The relay sends Apple push
notifications to the gateway's paired iPhones: VoIP pushes for incoming calls and alert pushes for
SMS. APNs uses token auth (.p8). The relay never sees message contents: caller numbers and SMS text
arrive already sealed (an opaque base64 `sealed` field) and are passed through unchanged.

Design background (Chinese): `docs/125-rungic-link-push.md`. Where it differs, this README and the
code are current: there is no SMS coalescing (each SMS is its own notification, no collapse id),
the store is a JSON file rather than SQLite, and request logs go to stdout.

Stack: Swift 6.2, Vapor 4, `vapor/apns` 5.1.0 (APNSwift 7).

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `RELAY_PORT` | `47400` | Listen port on 0.0.0.0. |
| `RELAY_TLS_CERT`, `RELAY_TLS_KEY` | required for `serve` | PEM paths of the relay's own self-signed certificate and key. Gateways pin the SHA-256 of its DER; no CA. |
| `APNS_KEY_PATH` | required | The .p8 key file. Mount it read-only; it is never logged or printed. |
| `APNS_KEY_ID`, `APNS_TEAM_ID` | required | Key id and team id. |
| `APNS_TOPIC` | required | App bundle id (`com.kevinzhow.rungiclink`). VoIP pushes use `APNS_TOPIC.voip`. |
| `RELAY_DATA` | `/data` | Directory of `relay.json` (directory 0700, file 0600). |
| `LOG_LEVEL` | `info` | Level of Vapor's own messages (stderr). |

The relay refuses to start if the APNs key cannot be read.

## TLS and identity

- TLS 1.3 only, HTTP/1.1, client certificate required. Any non-empty client chain is accepted.
- Gateway id = lowercase hex SHA-256 of the leaf client certificate's DER.
- Registration is automatic: the first valid request from an unknown gateway id creates its
  record, at most 10 new gateways per source IP per hour. `GET /v1/health` does not register.
- The relay must terminate TLS itself; a TLS-terminating proxy in front would hide the client
  certificate.

## API

JSON in and out. Errors are `{"error":{"code":"...","message":"..."}}`.
`{device}` is the iPhone app's identity id: exactly 64 lowercase hex characters (else 400 `invalid`).

| Request | Body | Answer |
|---|---|---|
| `GET /v1/health` | | 200 `{"ok":true}` |
| `PUT /v1/devices/{device}` | `{"voipToken": hex\|null, "alertToken": hex\|null, "topic": APNS_TOPIC, "environment": "production"\|"sandbox"}` | 204. Tokens: hex, even length, 32..400 chars, at least one. Upsert per (gateway, device). |
| `DELETE /v1/devices/{device}` | | 204, also when it did not exist |
| `POST /v1/devices/{device}/call` | `{"call": "1..128 chars", "sealed": "base64 <= 3000, optional"}` | 200 `{"apnsId": "..."}`; 404 `not_found` without a voipToken |
| `POST /v1/devices/{device}/sms` | `{"count": 1..99, "sealed": "base64 <= 3000, optional"}` | 200 `{"apnsId": "..."}`; 404 `not_found` without an alertToken |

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

APNs failures:

- `BadDeviceToken`, `Unregistered`, `DeviceTokenNotForTopic`: the token is removed from the record
  (the record is deleted when no token is left); 410 `token_invalid` with the APNs reason as message.
- Any other APNs error: 502 `apns_error` with the reason. No answer from APNs: 503 `unavailable`.

Rate limits (in memory, fixed windows; 429 `rate_limited` with `Retry-After` seconds):

- per gateway: calls 10/minute and 200/day; SMS 30/minute and 500/day; PUT+DELETE 30/hour;
- per source IP: 10 new gateways/hour;
- global: 50 pushes/second.

## Store

`$RELAY_DATA/relay.json`, written atomically (temp file, fsync, rename) on every change:
`{"version":1,"gateways":[{"id","created","lastSeen"}],"devices":[{"gateway","device","voipToken","alertToken","topic","environment","updated"}]}`.
`lastSeen` is updated at most once an hour.

## Logs

stdout carries one JSON line per request: `t`, `gw` (first 8 hex), `dev` (first 8 hex or null),
`route`, `status`, `apns`, `reason`, `apnsId`, `ms`, `limited`. The source IP (truncated to /24 or
/48) appears as `ip` only on new-gateway creation (`"newGateway":true`) and on 429. Tokens, `sealed`,
call ids, certificates and the key are never logged. Vapor's own messages go to stderr.

## APNs auth check

```
rungic-push-relay apns-check --environment production|sandbox --kind alert|voip
```

Sends one push to the invalid token `00…00` (64 zeros) with the configured key and prints
`{"environment":..,"kind":..,"reason":..,"status":..}`. Exit 0 when APNs answers `BadDeviceToken`
(the key, team and topic were accepted), 1 otherwise. Needs only the `APNS_*` variables.

## Build and test

Build and test in Docker on an x86_64 host (K8), e.g.:

```
docker run --rm --memory 12g --cpus 8 \
  -v "$PWD":/src -v /mnt/data/tmp/Alice/push-build/spm-cache:/root/.cache -w /src \
  swift:6.2-noble swift test

docker build -t rungic-push-relay:dev .
```

The tests use a fake APNs client and header-injected identity (XCTVapor), plus one real
mutual-TLS test that generates throwaway certificates at run time.

Run:

```
docker run -d --name rungic-push-relay -p 47400:47400 \
  -v /path/relay-tls:/tls:ro -v /path/apns:/apns:ro -v rungic-relay-data:/data \
  -e RELAY_TLS_CERT=/tls/relay.pem -e RELAY_TLS_KEY=/tls/relay.key \
  -e APNS_KEY_PATH=/apns/key.p8 -e APNS_KEY_ID=... -e APNS_TEAM_ID=... \
  -e APNS_TOPIC=com.kevinzhow.rungiclink \
  rungic-push-relay:dev
```

The container runs as the non-root user `relay` (uid 999): mounted key files must be readable by it.
