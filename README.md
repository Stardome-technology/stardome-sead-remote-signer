# stardome-sead-remote-signer

Public mirror of the **Stardome SEAD remote signer**: a sign-only XMSS software
attestation signer (`XMSS-SHAKE256_20_256`, identity OID `0xF001`) for hosts
that cannot carry a Stardome hardware module (VPS, pod, container). It produces
attestations per schema **2.0.1** — the software-process variant of the
Stardome attestation scheme — as a vertical, sign-only tool that sits *along
the data chain*.

> Its output is a **lower assurance class** than hardware attestation and stays
> visible as such end-to-end — never laundered into a hardware verdict.

## What lives where

This mirror carries **compose + docs only** — no source and no image.
Development, docs and the operator runbook live in
[`stardome-sead-remote-signer-private`](https://github.com/Stardome-technology/stardome-sead-remote-signer-private):

- [`docs/01-charter-and-decisions.md`](https://github.com/Stardome-technology/stardome-sead-remote-signer-private/blob/dev/docs/01-charter-and-decisions.md) — charter, trust model, decision log.
- [`docs/02-security-and-deployment.md`](https://github.com/Stardome-technology/stardome-sead-remote-signer-private/blob/dev/docs/02-security-and-deployment.md) — threat model, secrets, XMSS lifecycle, deployment shape.
- [`docs/runbook.md`](https://github.com/Stardome-technology/stardome-sead-remote-signer-private/blob/dev/docs/runbook.md) — operator runbook (deploy, rotate, alarm).

Images are built from the private repo and published to
`ghcr.io/stardome-technology/stardome-sead/remote-signer` (publishing is a
human step). The mirror ships no image and no pre-built image reference is
committed here.

## Deploy

The mirror ships the production pull-and-run compose:

- [`docker-compose.remote.yml`](docker-compose.remote.yml) — pulls the
  digest-pinned multi-arch image and runs it **mesh-only**: no published ports,
  no public ingress; clients reach the container on the external
  `sead-network` bridge (OpenVPN mesh / private subnet).
- [`.env.example`](.env.example) — copy to `.env` and fill in **file-secret
  paths only** (never values), plus `SIGNER_ORG_ID` and the image
  tag/digest pair.

```sh
cp .env.example .env   # fill in paths + SIGNER_ORG_ID
docker compose -f docker-compose.remote.yml up -d
```

**Single writer:** never scale this service — the XMSS leaf-index burn gate
makes the `signer_state` volume the monotonicity store. Losing or restoring it
is rotation territory; never casually `docker volume rm`.

## Related repositories

| Repo | Role |
|------|------|
| `stardome-sead-private` | SEAD core docs/code; **WP-A** scheme-registry hardening lands here first |
| `stardome-cbor-schemes` | `stardome_attestation_schema_v2.0.1.cddl` — the signer's wire format (already exists, no changes) |
| `stardome-sead-gateway-private` | **WP-C** `/verify` software-signer class |
| `stardome-client` | **WP-D** verify 2.0.1 + auto-detect |
| `adeptus-v3` | **WP-E** `previous_att` device-fixed auto-set in firmware |
| `stardome-sead-remote-signer-private` | development repo (source, docs, runbook) |

## Git workflow
This repository follows GitHub Flow (https://docs.github.com/en/get-started/using-github/github-flow).
The authoritative rules for contributors and agents are in the `## Git workflow`
section of [AGENTS.md](AGENTS.md).
