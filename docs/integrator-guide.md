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

Stub (task 2.3): diagram of signer → integrator → gateway `/ingest`, reusing
§1 of the integration assessment in `stardome-sead-remote-signer-private`
(`docs/03-signer-edge-integration-assessment.md`).

## 2. Prerequisites

Stub (task 2.3): signer keygen (`--software-signer`, identity `0xF001`,
crypto `0x12`), self-endorsement, and client cert issuance — links to the
operator runbook §2 in `stardome-sead-remote-signer-private`. 0xF001
software-signer class facts link to existing docs rather than duplicating.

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

Stub (task 2.3): mTLS default (pinned CA), bearer fallback, auth-before-burn
(authentication is checked before any XMSS leaf-index burn).

## 5. `0x12` vs `0xF001`, and "endorsement" disambiguation

Stub (task 2.4): table of the public-guide `0x12` keygen class vs the signer's
`0xF001` identity OID (assessment Gap A), plus the endorsement-name
disambiguation — module endorsement vs signer self-endorsement (Gap B).

## 6. Integrator checklist + worked example

Stub (task 2.3): the integrator's to-do checklist (assessment §4) plus a
worked `curl` example end-to-end.

## 7. Verification is yours

Stub (task 2.4): verification is strictly the integrator's own flow — the
signer exposes no `/v1/verify` endpoint, by decision. Covers the
`SOFTWARE_SIGNED` verdict, the `0xF001` retention rule, and why no verify
endpoint exists.
