# Remote signer — integrator guide

> **Skeleton (task 2.1).** Section structure per the change design
> (`add-remote-signer-integrator-guide`, design.md). Sections are filled by
> tasks 2.2–2.4; every claim will cite its source file/section so future drift
> is detectable.

Scope lock: this guide covers the **sign-only** surface — exactly
`POST /v1/sign`, `GET /v1/identity`, `GET /v1/health`. There is **no
`/v1/verify` endpoint** (decision, not omission — see §7). Examples are
`curl` + Python `requests` only; there is no reference integrator host app,
and the broker is SEAD-side boilerplate, not a signer integrator.

## 1. End-to-end path

The signer is **sign-only** (scope lock D2): it never talks to SEAD, never
ingests, never pins. The integrator's host app is the glue that carries the
attestation to the edge. Source: `docs/03-signer-edge-integration-assessment.md`
§1 (`stardome-sead-remote-signer-private`).

```
  integrator host app
        │  1. POST /v1/sign  (mTLS)          ┌───────────────────────┐
        ├────────────────────────────────────►│  sead-remote-signer   │
        │  2. ◄── {attestation_b64, index,    │  (mesh-only, sign-only)│
        │          signer_id}                 └───────────────────────┘
        │
        │  3. POST /ingest  (gateway, Bearer)  ┌───────────────────────┐
        └─────────────────────────────────────►│  gateway → edge-service│
             payload_kind=attestation          │  → sead-core (commit)  │
             payload = attestation bytes       └───────────────────────┘
```

The integrator's journey, top to bottom (each step links its authoritative
runbook/doc rather than duplicating it — the runbook is
`docs/runbook.md` in `stardome-sead-remote-signer-private`):

1. **Generate the signer key** — `keygen --software-signer` (identity OID
   `0xF001`, crypto OID `0x12`; height-20, ~15 min/key) → runbook §3.
2. **Self-endorse** — `signer-endorse` signs the org-genesis endorsement with
   the same SK the service will serve with; burns exactly one leaf and
   produces the burn-gate DB that seeds the service volume → runbook §4.
3. **Deploy + get your client cert** — mesh-only deployment; one client cert
   per integrator service → runbook §1 and §2.
4. **Confirm identity** — `GET /v1/identity` (§3.2): check `signer_id`,
   `org_id`, `scheme`, and the leaf counters before your first sign call.
5. **Sign** — `POST /v1/sign` (§3.1) → `{attestation_b64, index, signer_id}`,
   a canonical-CBOR attestation envelope, schema 2.0.1. The signer returns
   the bytes; it never submits them anywhere.
6. **Verify locally** — verification is your own flow (§7): check the XMSS
   signature under the `0xF001` software-signer class; the machine-visible
   class marker is the `SOFTWARE_SIGNED` verdict.
7. **Deliver** — `POST /ingest` on the gateway (`payload_kind=attestation`,
   standard gateway Bearer ingest path). The edge/DAG path is
   **class-agnostic**: attestation bytes are opaque artifacts
   (`payload_hash = SHAKE256(bytes)`), so ingest/commit/pin/sync need **zero
   changes** for a software attestation.

Once committed the attestation is **immutable**, and the `0xF001` scheme must
stay verifiable forever (retention rule — §7; `stardome-sead-private` doc 11
§1, same rule as the hardware class `0x05`).

## 2. Prerequisites

Everything here must exist before your first sign call. Keygen, endorsement,
and cert-issuance **commands** live in the operator runbook
(`docs/runbook.md`, `stardome-sead-remote-signer-private`); `0xF001`
software-signer **class facts** live in `stardome-sead-private` docs 01, 11,
13 and 14 (`docs/14-module-endorsement-and-org-lifecycle.md`). This guide
links both — it does not duplicate either.

Checklist:

- [ ] **Signer key** — `keygen --label signer_v1 --software-signer`
  (runbook §3). Identity OID `0xF001`, crypto OID `0x12` internally (§5).
  The printed `ID=` is the `signer_id` (`SHAKE256(pk)`) that
  `/v1/identity` and `/v1/health` will report. Height-20 keygen is
  CPU-heavy: budget ~15 min, run once, never in a loop.
- [ ] **Org key** (DAG class `0x12`) if the org does not already have one
  (runbook §3).
- [ ] **Self-endorsement** — `signer-endorse` signs the org-genesis
  endorsement `[org_id, org_pk, not_before, not_after]` with the signer SK
  (runbook §4). This burns exactly one leaf and produces the
  `key_index.sqlite` burn-gate DB that must seed the service volume
  (runbook §1). Genesis accepts `0xF001`-pk endorsements and rejects
  internal-class ones; the endorsement structure is doc 14 §1. Do not
  confuse this flow with the hardware **module endorsement** — different
  keys, classes, and tools (§5, Gap B).
- [ ] **Client cert** — one per integrator service, issued by the
  self-managed signer CA; the service pins that CA via
  `SIGNER_TLS_CA_FILE` (runbook §2). You need `ca.pem`, `client.pem`,
  `client.key` from your operator.
- [ ] **Mesh reachability** — the signer is **never internet-exposed**
  (placement rule, runbook §1): you dial its mesh address, and the server
  cert SAN lists exactly the mesh names/IPs clients use.

## 3. API reference

Exactly three endpoints exist — `POST /v1/sign`, `GET /v1/identity`,
`GET /v1/health`. There is no ingest, no pin, no passthrough endpoint, and no
`/v1/verify` (§7). All bodies are JSON (`application/json`). Each subsection
below cites the header it is derived from, at the shipped version.

### 3.1 `POST /v1/sign`

Source: `lib/sign_service.h`.

Request fields (all byte fields are strict base64 strings — see §3.4):

| Field | Required | Meaning |
|---|---|---|
| `ext_id` | yes, non-empty | external id of the record being attested |
| `data_items` | yes, 1..25 entries | array of base64-encoded CBOR items (opaque to the signer; each is strictly parsed and canonicalized during validation) |
| `previous_att` | optional | base64 previous attestation (chaining) |
| `nonce` | optional | base64 caller-supplied nonce; if absent the server generates one (see §3.5) |
| `chain_data` | optional | base64 chain data |

Unknown request fields are **rejected** (`invalid_body`): a caller-supplied
Merkle root, signature, or tree field is impossible by design. Limits: at most
25 `data_items` (the tree's source-slot count), and every decoded byte field
is capped at 64 KiB.

Success response (HTTP 200):

| Field | Meaning |
|---|---|
| `attestation_b64` | base64 of the signed attestation envelope |
| `index` | the burned XMSS leaf index used for this attestation |
| `signer_id` | hex signer identity (see §3.3) |

Error taxonomy (source: `lib/sign_service.h` — wire strings exactly these):

| `{"error": ...}` | HTTP status | Typical cause |
|---|---|---|
| `invalid_body` | 400 | JSON shape, base64, or CBOR well-formedness failure; unknown field; over-limit |
| `key_exhausted` | 503 | the one-time key has no unburned leaves left |
| `internal` | 500 | server-side failure (see the poisoned-state note below) |

Ordering guarantees (source: `lib/sign_service.h`, normative pipeline
`auth → validate body → burn gate → build → sign → persist → response`):

- Authentication is checked **before** any key state is touched (§4); a 401
  burns nothing.
- Validation (JSON shape, base64, CBOR canonicality) happens **before** any
  keystore touch: a request that fails validation can never burn a leaf.
- There is **no deduplication**: a retried request legitimately burns a new
  leaf. Design your retries accordingly.
- The signer holds one exclusive writer per key (single burn→sign→commit
  sequence under a mutex). If a signing operation ever corrupts the live key
  state, every subsequent request fails `internal` until restart (fail
  closed; the last persisted state is the recovery point).

### 3.2 `GET /v1/identity`

Source: `lib/status_service.h`.

Protected by the same authentication gate as `POST /v1/sign` (§4). Response
fields (the schema is **closed** — no field outside this list is ever
emitted):

| Field | Meaning |
|---|---|
| `pk_hex` | hex of the transmitted XMSS public key (software-signer identity class — see §5) |
| `org_id` | organization id (configured server-side, required at startup) |
| `scheme` | fixed string `"XMSS-SHAKE256_20_256 (software signer)"` |
| `signer_id` | hex signer identity (see §3.3) |
| `leaves_used` | burned leaf count |
| `leaves_total` | total leaves in the tree |
| `percent` | `leaves_used / leaves_total` as a percentage |
| `index_monotonic_ok` | boolean restored-volume detector: `false` means the persisted index went backwards (e.g. a restored stale volume) — treat as a fail-closed operational signal |

### 3.3 `GET /v1/health`

Source: `lib/status_service.h`.

**No authentication** (by design) and **no secrets**: this endpoint reads only
public values. Response fields (closed schema):

| Field | Meaning |
|---|---|
| `status` | `"ok"`, or `"key_exhausted"` when `leaves_used >= leaves_total` |
| `signer_id` | hex signer identity: `SHAKE256(pk)`, hex-encoded — stable across both endpoints and derived from the transmitted public key |
| `org_id` | as in §3.2 |
| `scheme` | as in §3.2 |
| `leaves_used` / `leaves_total` / `percent` | as in §3.2 |
| `index_monotonic_ok` | as in §3.2 |
| `version` | build version of the signer |

Poll this endpoint to detect key exhaustion and stale-restore conditions
before they surface as `503 key_exhausted` on `/v1/sign`.

### 3.4 Base64 rule

Source: `lib/sign_service.h`.

Every byte field on the wire uses **strict RFC 4648 base64**: padding
required, canonical trailing bits (zero), standard alphabet only. Any
deviation — missing padding, non-canonical trailing bits, URL-safe alphabet —
is rejected as `invalid_body` (400) before any key state is touched.

### 3.5 Server-set fields

Source: `lib/sign_service.h`.

These attestation fields are set by the signer and are **never
caller-controlled**: `timestamp` (unix seconds), `counter` (the burned leaf
index), `xmss_pk`, `tree`, and `nonce` when the request omits it (16 random
bytes). A caller may supply `nonce`; everything time-, index-, and
key-related is server-authoritative.

## 4. Auth model

Two authentication modes protect `POST /v1/sign` and `GET /v1/identity`.
`GET /v1/health` is **unauthenticated by design** (D-B6 — it reads only
public values, §3.3).

**mTLS — the default and primary mode** (listener `SIGNER_MTLS_PORT`,
default 8443). Client certificates are **required** and pinned to the
self-managed signer CA (`SIGNER_TLS_CA_FILE`); there is no
`optional_no_ca` mode. One client cert per integrator service (runbook §2).
Design your integration against this mode.

**Bearer token — fallback** (listener `SIGNER_BEARER_PORT`, default 8444).
A static token from a file-secret (`SIGNER_BEARER_TOKEN_FILE`), compared in
constant time; intended for mesh-only convenience where mTLS is
impractical. Send it as `Authorization: Bearer <token>`.

**Auth-before-burn (D-B4).** Authentication is checked **before** any XMSS
leaf is consumed — the normative pipeline is
`auth → validate body → burn gate → build → sign → persist → response`
(§3.1). A `401` burns nothing: a wrong or missing credential can never
spend a one-time key. Likewise a `400 invalid_body` burns nothing
(validation precedes any keystore touch). Only a request that authenticates
**and** validates reaches the burn gate, and each such request burns exactly
one leaf (no deduplication — §3.1).

**No `/v1/verify`.** The signer exposes no verification endpoint — sign-only
scope (D2). This is a decision, not an omission; see §7.

## 5. `0x12` vs `0xF001`, and "endorsement" disambiguation

Stub (task 2.4): table of the public-guide `0x12` keygen class vs the signer's
`0xF001` identity OID (assessment Gap A), plus the endorsement-name
disambiguation — module endorsement vs signer self-endorsement (Gap B).

## 6. Integrator checklist + worked example

The to-do list (source: assessment §4), condensed:

1. Generate the signer key (§2) — `keygen --software-signer`.
2. Self-endorse and seed the burn-gate DB into the service volume (§2,
   runbook §4 → §1).
3. Deploy the signer mesh-only; issue one client cert per integrator
   service (§2, runbook §1–§2).
4. `GET /v1/identity` — confirm `signer_id` / `org_id` before signing.
5. `POST /v1/sign` with mTLS — receive the attestation bytes.
6. Verify locally per your own scheme (§7 — SEAD does not verify for you).
7. Submit to the edge via `POST /ingest` (`payload_kind=attestation`,
   gateway Bearer) — the standard path, no signer-specific edge changes.

There is **no reference integrator host app** by decision: the examples
below are the contract, and the broker is SEAD-side boilerplate, not a
signer integrator — do not copy it.

### Worked example — curl

Set once (mesh address from the server cert SAN, runbook §2):

```sh
SIGNER_MTLS=https://signer.internal:8443     # mTLS listener
SIGNER_BEARER=https://signer.internal:8444   # bearer fallback listener
CA=ca.pem                                    # the pinned signer CA
CERT=client1.pem  KEY=client1.key            # your service's client cert
```

Health — no auth (§3.3):

```sh
curl -sS --cacert "$CA" "$SIGNER_MTLS/v1/health"
```

Identity — mTLS (§3.2). Do this once at startup and pin the `signer_id` you
expect:

```sh
curl -sS --cacert "$CA" --cert "$CERT" --key "$KEY" "$SIGNER_MTLS/v1/identity"
```

Sign — mTLS (§3.1). `data_items` entries must be strict-base64 canonical
CBOR (§3.4); `oQEB` below is the canonical CBOR for the map `{1: 1}` —
replace it with your real payload:

```sh
curl -sS --cacert "$CA" --cert "$CERT" --key "$KEY" \
  -H 'Content-Type: application/json' \
  -d '{"ext_id":"cmVjb3JkLTAwMDE=","data_items":["oQEB"]}' \
  "$SIGNER_MTLS/v1/sign"
# → {"attestation_b64":"...","index":<burned leaf>,"signer_id":"<hex64>"}
```

Sign — bearer fallback (§4):

```sh
curl -sS --cacert "$CA" \
  -H "Authorization: Bearer $(cat bearer_token)" \
  -H 'Content-Type: application/json' \
  -d '{"ext_id":"cmVjb3JkLTAwMDE=","data_items":["oQEB"]}' \
  "$SIGNER_BEARER/v1/sign"
```

Decode the attestation and hand it to your ingest flow (§1 step 7):

```sh
curl -sS --cacert "$CA" --cert "$CERT" --key "$KEY" \
  -H 'Content-Type: application/json' \
  -d '{"ext_id":"cmVjb3JkLTAwMDE=","data_items":["oQEB"]}' \
  "$SIGNER_MTLS/v1/sign" \
  | jq -r .attestation_b64 | base64 -d > attestation.cbor
# then: POST /ingest on the gateway, payload_kind=attestation,
# payload = attestation.cbor bytes (gateway Bearer auth — your gateway docs)
```

Error handling: `401` and `400 invalid_body` burn nothing (§4) — fix and
retry freely. `503 key_exhausted` means the key has no unburned leaves:
planned rotation, runbook §5.1. Any genuine retry of a *successful* sign
burns a new leaf (no dedup, §3.1) — deduplicate in your own layer if that
matters to you.

### Worked example — Python `requests`

```python
import base64
import requests

CA = "ca.pem"                                   # pinned signer CA
CERT = ("client1.pem", "client1.key")           # your client cert (mTLS)
BASE = "https://signer.internal:8443"           # mTLS listener

# 1. Confirm identity before signing (§1 step 4).
ident = requests.get(f"{BASE}/v1/identity", cert=CERT, verify=CA)
ident.raise_for_status()
signer_id = ident.json()["signer_id"]

# 2. Sign. data_items are strict base64 of canonical CBOR (§3.4);
#    b"\xa1\x01\x01" is the CBOR map {1: 1} — replace with your payload.
resp = requests.post(
    f"{BASE}/v1/sign",
    cert=CERT,
    verify=CA,
    json={
        "ext_id": base64.b64encode(b"record-0001").decode(),
        "data_items": [base64.b64encode(b"\xa1\x01\x01").decode()],
    },
)
resp.raise_for_status()                          # 400/401/503 → see §3.1, §4
body = resp.json()
assert body["signer_id"] == signer_id            # the same key answered

attestation = base64.b64decode(body["attestation_b64"])
with open("attestation.cbor", "wb") as f:        # verify (§7), then ingest (§1)
    f.write(attestation)

# Bearer fallback: same call on the bearer listener, no client cert.
token = open("bearer_token").read().strip()
resp = requests.post(
    "https://signer.internal:8444/v1/sign",
    verify=CA,
    headers={"Authorization": f"Bearer {token}"},
    json={"ext_id": base64.b64encode(b"record-0001").decode(),
          "data_items": [base64.b64encode(b"\xa1\x01\x01").decode()]},
)
```

## 7. Verification is yours

Stub (task 2.4): verification is strictly the integrator's own flow — the
signer exposes no `/v1/verify` endpoint, by decision. Covers the
`SOFTWARE_SIGNED` verdict, the `0xF001` retention rule, and why no verify
endpoint exists.
