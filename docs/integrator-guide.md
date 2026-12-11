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

Stub (task 2.2): exactly three endpoints, derived from `lib/sign_service.h` /
`lib/status_service.h` at the shipped version:

- `POST /v1/sign` — request/response JSON, error taxonomy, strict-base64
  rule, server-set fields.
- `GET /v1/identity` — protected; identity and key state.
- `GET /v1/health` — no auth, no secrets.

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
