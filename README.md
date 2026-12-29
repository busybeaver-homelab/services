# services

Services running in the personal HomeLab

## Development

The tooling is managed with [mise](https://mise.jdx.dev):

```sh
mise run setup   # install the pinned tools and the git hooks
mise tasks       # list all tasks
mise run check   # run all checks (same linter configs as the CI)
mise run format  # format all tracked files
```

`docs/` is encrypted with [git-crypt](https://github.com/AGWA/git-crypt) for the homelab production GPG key. Run
`git-crypt unlock` after cloning to read it. The pre-commit hook and CI fail if a file under `docs/` is staged unencrypted
(which happens without a warning in a clone that is not unlocked).

## PostgreSQL client URLs

Set `POSTGRES_PASSWORD` to the raw database password and `POSTGRES_PASSWORD_URLENCODED` to the same password
percent-encoded as a URI component. PostgreSQL uses the raw value. LiteLLM and Open WebUI use the encoded value
in their database URLs. Update both values when rotating the database password.

## Releases

Hosts deploy only from signed GitHub Releases (design: [docs/plans](docs/plans/2026-10-16-homelab-services-github-releases-design.md)).

- **Trigger:** `Release CI` runs after every green `Docker CI` push run on `main`. It releases only if a released Compose
  file (`docker-compose.<target>.yaml`, not the CI overlays `docker-compose.<target>.ci.yaml`) changed since the last release.
- **Tag:** `v<YYYY.MM.DD>-<run number>` (UTC), strictly increasing.
- **Assets:** every `docker-compose.<target>.yaml` as committed, `RELEASE` (the tag), `SHA256SUMS` and the cosign bundle
  `SHA256SUMS.sigstore.json`. Every release contains all targets.
- **Verify** (in the directory with the downloaded assets):

  ```sh
  cosign verify-blob --key public_key/cosign.pub --bundle SHA256SUMS.sigstore.json SHA256SUMS
  sha256sum -c SHA256SUMS
  ```

- **Add a target:** add `docker-compose.<target>.yaml` (lowercase letters, digits and `-`; `ci` is reserved) and its
  variables to `.env.ci` (synthetic values only). Cloud targets are bridge-only (no `network_mode: host`, macvlan/ipvlan,
  `mac_address`, external networks or `${VAR}` in `network_mode`/network drivers). Images must be digest-pinned and the file self-contained (no relative paths, `include` or
  `extends.file`). `mise run check:release` runs the same policy check as the CI.
- **Force a release** (e.g. after a signing key rotation): `gh workflow run release.yaml -f force=true`. It still
  requires a green `Docker CI` push run for the commit.
- **Fix forward:** never re-mark an old release as latest; hosts reject downgrades. Commit a fix instead, which creates a
  new release.

## LiteLLM over Tailscale

The owner-only Tailscale Serve endpoint on HTTPS port `443` serves the LiteLLM Admin UI at `/ui/` and the API
under `/v1`. Sign in to the Admin UI with the LiteLLM username and password. Use a scoped LiteLLM virtual key
for each API client. Open WebUI uses `http://litellm:4000/v1` and its existing scoped virtual key.

Before the signed release is deployed:

1. Back up the LiteLLM database and preserve the existing `LITELLM_SALT_KEY`. The LiteLLM upgrade can migrate the
   database. `STORE_MODEL_IN_DB` enables model management in the UI. Keep existing static model entries and avoid
   creating duplicate deployments for those names in the UI.
2. Enable tailnet HTTPS and MagicDNS, and define ownership of `tag:svc-litellm`. Grant only your user TCP `443`
   to this tag because the same HTTPS endpoint serves the UI and API. Before enrollment, review all grants and ACLs
   matching `tag:svc-litellm`, `tag:type-docker`, `tag:hosting-onpremise`, or wildcard destinations. The effective
   policy must allow only your user on TCP `443` and block direct TCP `4000` access.
3. Set `TS_AUTHKEY_LITELLM` and a unique `LITELLM_UI_PASSWORD` through the existing private secret workflow.
   Set `LITELLM_UI_USERNAME` if you want a username other than `admin`. Use a non-ephemeral enrollment key with all
   three advertised tags and persist the `tailscale/litellm` state directory.
4. Check that the NAS has `/dev/net/tun`, as for the other kernel-mode sidecars.

After enrollment, verify the node has all three tags and check its effective port access. Configure Serve once on
the NAS by writing the JSON into the existing state volume:

```sh
docker exec -i litellm-ts sh -ec 'umask 077; cat > "${TS_SERVE_CONFIG}.tmp"; mv "${TS_SERVE_CONFIG}.tmp" "$TS_SERVE_CONFIG"' <<'JSON'
{
  "TCP": { "443": { "HTTPS": true } },
  "Web": {
    "${TS_CERT_DOMAIN}:443": {
      "Handlers": { "/": { "Proxy": "http://litellm:4000" } }
    }
  },
  "AllowFunnel": {}
}
JSON
docker exec litellm-ts tailscale serve status
```

The sidecar loads the file from its state volume and resolves `litellm` over `ai_network`. Keep the literal
`${TS_CERT_DOMAIN}` placeholder, which Tailscale expands after enrollment. Verify owner login, the API with a scoped
key, and an existing-model conversation from Open WebUI. To remove ingress quickly, revoke the new tailnet grant
or stop `litellm-ts`. Restore Compose changes through a signed fix-forward release.

## Node-RED on the LAN and over Tailscale

Node-RED and its Tailscale sidecar share a dedicated Docker bridge. The sidecar terminates HTTPS on tailnet TCP 443
and forwards requests to `http://node-red:1880`. Anyone who can reach the published LAN listener can bypass the
tailnet access policy. Keep editor authentication and review access to HTTP In endpoints before the cutover.

Update the deployment environment for the signed release:

| Variable                                                   | Value or action                                                                   |
| ---------------------------------------------------------- | --------------------------------------------------------------------------------- |
| `NODE_RED_LAN_IP`                                          | Set to the NAS LAN IPv4 address. Compose publishes HTTP TCP 1880 on this address. |
| `NODE_RED_MAC_ADDRESS`, `NODE_RED_DOMAIN`, `NODE_RED_PORT` | Remove if present once the old Compose release is retired.                        |
| `NODE_RED_USER`, `TS_AUTHKEY_NODE_RED`                     | Keep their existing values.                                                       |

Compose sets the container's `PORT` to `1880`; the deployment environment does not need a `PORT` override.

Before deploying the signed release:

1. Back up the Node-RED data directory. In its existing `settings.js`, remove the `https` and
   `httpsRefreshInterval` settings, set `requireHttps: false`, and use `uiPort: Number(process.env.PORT || 1880)`.
   Preserve existing authentication, flow paths and credentials. If `uiHost` is set to the old LAN IP or
   loopback, set it to `0.0.0.0` so the sidecar can connect.
2. Update devices, webhooks and LAN clients that use the old macvlan address to use the published NAS address and
   port. Verify flow egress after the move, especially for devices that filter by source IP or rely on discovery.

After deploying the signed release, update the existing HTTPS listener on the NAS:

```sh
docker exec node-red-ts tailscale serve --bg --https=443 http://node-red:1880
docker exec node-red-ts tailscale serve status
```

The first command replaces the root handler on HTTPS port 443. Serve stores the background configuration in the
sidecar's existing Tailscale state volume, so it survives a normal container restart or recreation.

If DSM filters Docker bridge forwarding, allow this sidecar to reach the configured resolver for certificate
issuance and renewal. Scope the rule to the new bridge, current sidecar address and resolver. Check the
sidecar-to-app path and published LAN port separately. Confirm the editor login over tailnet HTTPS and test
the flows that use the LAN before retiring the old addresses.
