# Deploying the remote signer alongside an edge service

Who this is for: you already run the SEAD stack (sead-core + edge-service +
gateway, or the full compose deployment) and you need to **sign server-side
data** — telemetry, logs, pipeline outputs — with a Stardome-verifiable
software identity. Some of that data may incorporate source artifacts that
were signed by Stardome **hardware modules** owned by other observed orgs;
your software attestations sit *alongside* those hardware attestations, never
in place of them.

## 1. Where the signer fits (broker vs. remote signer)

| | `stardome-broker` | `sead-remote-signer` |
|---|---|---|
| Purpose | boilerplate that **demonstrates the hardware signing path** (SEAD connect + sign via a Stardome module) | **maintained software signer**, ready to deploy as-is |
| Signing key | held by the hardware module (PUF) | XMSS software key (`0xF001` class), file-secret on your host |
| Module integration | happens in *your* proprietary firmware | none needed — pure software |
| Edge connection | you wire it to your edge services | same: you wire your host app to your edge |
| Attestation class | hardware (`0x05`) | software (`0xF001`) — lower assurance class, visible end-to-end, never laundered into a hardware verdict |

Functionally both are "sign server-side data and hand it to your edge". The
broker exists because the hardware path needs a reference host; the remote
signer exists because the software path should need no host code at all — it
is a vertical sign-only service you deploy next to (or anywhere near) your
edge.

The signer is **sign-only**: it never talks to SEAD, never ingests, never
pins. Your host app carries the returned attestation to the edge over the
standard ingest path. See [integrator-guide.md](integrator-guide.md) §1 for
the end-to-end diagram and §3 for the full API reference.

## 2. Deployment topologies

The signer binds to an **organization**, not to a machine. "Binding to an
edge service" means: the signer's `SIGNER_ORG_ID` is the org that owns the
edge, and the signer key is **enrolled under that org's genesis** (§3.2).
Where the container runs is your choice:

### 2a. Local — same host as the edge stack (simplest)

```
 edge host
 ├── sead-network (docker)
 │    ├── sead-core, edge-service, gateway, …
 │    └── sead-remote-signer        ← joins the same docker network
 └── your host app ──► https://signer:8443/v1/sign (mTLS)
                   └─► https://gateway:30080/ingest (Bearer)
```

The signer container joins the existing external `sead-network`; it publishes
**no ports** (mesh/private network reachability only). Your host app calls it
by container DNS name.

### 2b. Remote — signer on a separate host in the same mesh/VPC

```
 mesh / private subnet
 ├── edge host:  gateway :30080 (ingest)
 └── signer host: sead-remote-signer :8443 (mTLS, mesh IP only)
      ▲
      └── your host app (anywhere in the mesh)
```

Same compose file, same `SIGNER_ORG_ID`. The server TLS certificate must list
the mesh DNS name / IP your clients dial (SAN). Nothing about the binding
changes — enrollment is org-level, so a signer can even serve several edges
of the same org from one host.

**Never expose the signer to the public internet** (no reverse proxy, no
published port). It is a key-holding service; the mesh *is* its perimeter.

## 3. Deploy procedure (one org, one signer)

Prereqs: the SEAD stack is up and the org has a live `org_genesis` (see the
`stardome-sead` public bootstrap docs). Enrollment (§3.2) is performed by the
org's operator; you receive the enrollment material from them out-of-band.

### 3.1 Generate the signer key (once per signer)

On a trusted workstation/bench — height-20 XMSS keygen is CPU-heavy (~15 min):

```sh
keygen --label signer_v1 --software-signer | tee signer_v1.keygen.txt
```

From the output, write the raw-binary file-secrets and record `ID=` (that is
the `signer_id` the service will report):

```sh
sed -n 's/^SECRET_KEY=//p' signer_v1.keygen.txt | tr -d '\n' | xxd -r -p > signer_signing_key
sed -n 's/^PUBLIC_KEY=//p' signer_v1.keygen.txt | tr -d '\n' | xxd -r -p > signer_signing_pub
chmod 0400 signer_signing_key
```

### 3.2 Enroll the signer under the org (operator task)

The signer key must be **enrolled under the org's genesis** before the
service can produce verifiable attestations. Enrollment is performed by the
org's operator (Stardome or your own security team): the procedure involves
the org signing key and endorsement policy decisions, so it is **not
published here**.

What you receive from the operator (out-of-band — treat as key material):

- the signer **SK/PK file secrets** (§3.1), unless the operator generated
  them on your behalf;
- `key_index.sqlite` — the burn-gate DB in its birth state, which **must
  seed the service state volume** (§3.4); starting the service with a fresh
  DB against an enrolled SK risks re-signing a burned leaf;
- confirmation that the org genesis now lists the signer (the operator
  handles all genesis-side steps).

> **Policy.** Software enrollment is a **transitional accommodation** for
> orgs that begin a deployment before a Stardome hardware module is
> available. The canonical endorsement is a hardware module endorsement —
> a module is unclonable and remains a challengeable, device-bound witness
> for its whole life, while a software key held as a file offers no such
> guarantee (compromise is undetectable and its only remedy is org
> rotation). Plan the move to hardware module endorsement as soon as a
> module is available.

### 3.3 mTLS material

One self-managed CA per org deployment; one client cert per calling service.
Server cert SAN must list every address clients dial
(`DNS:signer,IP:<mesh-ip>` for 2b; `DNS:localhost` suffices for 2a):

```sh
openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -sha256 \
    -keyout ca.key -out ca.pem -subj "/CN=<org>-signer-ca"
# server + client certs: see runbook §2 (serverAuth / clientAuth EKUs)
```

This CA is **independent** of the gateway's public TLS certificate: the
gateway terminates its own TLS on `:30080` from `./secrets` (see
[`stardome-sead` docs/setup-vps.md](https://github.com/Stardome-technology/stardome-sead/blob/main/docs/setup-vps.md)
and the node playbook's
[`gateway_tls` role](https://github.com/Stardome-technology/stardome-sead-node-playbook#gateway_tls),
modes `provided` / ACME). The signer's mTLS CA is a private mesh-internal CA
— the same trust pattern the fleet uses for peer gateways behind a private CA
(`GATEWAY_PEER_CA_CERT`) — trusted only by your signer clients and never
exposed publicly.

### 3.4 Deploy the container

Use the repo's [`docker-compose.remote.yml`](../docker-compose.remote.yml)
(pull-and-run, digest-pinned, hardened, mesh-only). Copy `.env.example` to
`.env`, set **paths only** (never key values) plus the public `SIGNER_ORG_ID`:

```sh
IMAGE_REGISTRY=ghcr.io/stardome-technology/stardome-sead
SIGNER_IMAGE_TAG=<tag>
SIGNER_IMAGE_DIGEST=<index digest from: docker buildx imagetools inspect …>
SIGNER_ORG_ID=<org_id_hex>
SIGNER_SIGNING_KEY_FILE=./keys/signer_signing_key
SIGNER_SIGNING_PUB_FILE=./keys/signer_signing_pub
TLS_CA_FILE=./keys/ca.pem
TLS_SERVER_CERT_FILE=./keys/server.pem
TLS_SERVER_KEY_FILE=./keys/server.key
```

Place the material in `keys/`, fix ownership for the container uid, and
**seed the burn-gate DB** (the `key_index.sqlite` delivered in §3.2 is the
birth state of the monotonicity store):

```sh
chown 10001:10001 keys/* && chmod 0400 keys/*
docker volume create stardome-sead-remote-signer_signer_state
docker run --rm -v stardome-sead-remote-signer_signer_state:/vol \
    -v "$PWD/keys:/k:ro" alpine:3.22 \
    sh -c 'cp /k/key_index.sqlite /vol/key_index.sqlite &&
           chown 10001:10001 /vol /vol/key_index.sqlite &&
           chmod 0600 /vol/key_index.sqlite'
docker compose -f docker-compose.remote.yml up -d
```

Single writer: never scale the service; the state volume is the burn gate —
losing or restoring it is rotation territory.

### 3.5 Smoke test

```sh
# liveness + leaf counters (unauthenticated by design)
curl -s http://<signer>:8443/v1/health   # only from inside the mesh/network

# identity over mTLS
curl --cert client.pem --key client.key --cacert ca.pem \
     https://<signer>:8443/v1/identity

# sign one attestation
curl --cert client.pem --key client.key --cacert ca.pem \
     -X POST https://<signer>:8443/v1/sign -H 'Content-Type: application/json' \
     -d '{"ext_id":"aGVsbG8=","data_items":["oQE="]}'

# deliver it to the edge (standard ingest path, gateway Bearer edge token)
curl -k -X POST https://<gateway>:30080/ingest \
     -H "Authorization: Bearer $(cat gateway_edge_token)" \
     -H 'Content-Type: application/json' \
     -d '{"module_id":"<signer_id_hex>","org_id":"<org_id_hex>",
          "artifact":"<attestation_b64>","payload_kind":"attestation"}'
```

`module_id` is the signer's `signer_id` (`SHAKE256(pk)`, reported by
`/v1/identity`). The DAG path is class-agnostic — the attestation is an
opaque artifact (`payload_hash = SHAKE256(bytes)`); ingest, commit, pin and
sync need no signer-specific changes.

## 4. How the signer is called — endpoint list

Exactly three endpoints; there is **no** `/v1/verify` (verification is your
own flow — integrator-guide §7).

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `POST` | `/v1/sign` | mTLS (client cert) or bearer | produce a schema-2.0.1 attestation. Body: `ext_id` (required, base64), `data_items` (required, 1–25 canonical-CBOR items, base64), optional `previous_att`, `nonce`, `chain_data`. Response: `{attestation_b64, index, signer_id}`. Each accepted call burns exactly one XMSS leaf — auth/validate failures burn nothing. |
| `GET` | `/v1/identity` | mTLS or bearer | `pk_hex`, `org_id`, `scheme`, `signer_id`, leaf counters (`leaves_used` / `leaves_total` / `percent`), `index_monotonic_ok`. Check before your first sign call and in monitoring. |
| `GET` | `/v1/health` | none | liveness + exhaustion + monotonicity, no secrets. Wire alarms on `status: "key_exhausted"` and on `percent` crossing your rotation threshold. |

Full request/response shapes, error taxonomy, and the strict-base64 rule:
[integrator-guide.md](integrator-guide.md) §3.

## 5. Operational notes

- **Leaf budget**: 1,048,576 signatures per key. Plan rotation well before
  exhaustion; a compromised software key forces **org rotation** (the old
  key stays enrolled forever under the same org key). See the private-repo
  runbook §5.
- **Backup = rotation**: never restore an old `signer_state` volume over a
  newer one — the burn gate would rewind.
- **Mesh-only**: no published ports in production; the compose deliberately
  carries none. If a port publish ever appears in your fork, remove it.
- **Software ≠ hardware**: verifiers see the `0xF001` class and answer
  `SOFTWARE_SIGNED`. If your data incorporates hardware-signed source
  artifacts from other orgs, those keep their own hardware attestations —
  your signer adds your org's software attestation alongside them.
