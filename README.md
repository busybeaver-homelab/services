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
under `/v1`. Sign in to the Admin UI with your database-backed LiteLLM admin account. Use a scoped virtual key
for each API client. Open WebUI uses `http://litellm:4000/v1` and its existing scoped virtual key.

Before the signed release is deployed:

1. Back up the LiteLLM database and preserve the existing `LITELLM_SALT_KEY`. The LiteLLM upgrade can migrate the
   database. `STORE_MODEL_IN_DB` enables model management in the UI. Keep existing static model entries and avoid
   creating duplicate deployments for those names in the UI.
2. Enable tailnet HTTPS and MagicDNS, and define ownership of `tag:svc-litellm`. Grant only your user TCP `443`
   to this tag because the same HTTPS endpoint serves the UI and API. Before enrollment, review all grants and ACLs
   matching `tag:svc-litellm`, `tag:type-docker`, `tag:hosting-onpremise`, or wildcard destinations. The effective
   policy must allow only your user on TCP `443` and block direct TCP `4000` access.
3. For an existing installation, verify that a database-backed `proxy_admin` can sign in. Set
   `general_settings.disable_env_credential_login: true` in the mounted LiteLLM config and restart LiteLLM
   before upgrading. Remove `LITELLM_UI_USERNAME` and `LITELLM_UI_PASSWORD` from the deployment environment
   once the new release is in use. For a fresh installation, provision the first admin through the
   [LiteLLM management API](https://docs.litellm.ai/docs/proxy/ui#keep-a-break-glass-admin-account-for-sso-outages).
4. Set `TS_AUTHKEY_LITELLM` through the existing private secret workflow. Use a non-ephemeral enrollment key with
   all three advertised tags and persist the `tailscale/litellm` state directory.
5. Check that the NAS has `/dev/net/tun`, as for the other kernel-mode sidecars.

After deploying the signed release, verify all three tags and the effective port access. LiteLLM and its
sidecar have no published LAN ports. On DSM, run the firewall reconciliation task so the sidecar can reach
`DNS_IP` for certificate issuance and renewal. Then configure Serve on the NAS:

```sh
docker exec litellm-ts tailscale serve --bg --https=443 http://litellm:4000
docker exec litellm-ts tailscale serve status
```

Serve stores the route in the existing Tailscale state volume. The sidecar resolves `litellm` over `ai_network`.
Verify owner login, the API with a scoped key, and an existing-model conversation from Open WebUI. To remove
ingress quickly, revoke the tailnet grant or stop `litellm-ts`. Restore Compose changes through a signed fix-forward
release.

### Optional native ChatGPT subscription

Before deploying, create `litellm/chatgpt` under `VOLUME_BASE_DIRECTORY` with mode `0700`, owned by `LITELLM_USER`
and `DOCKER_USER_GROUP`. An empty directory is sufficient for installations that only use existing providers.
The mount is writable so LiteLLM can persist each OAuth token refresh. Keep the token file owner-only.

Complete [ChatGPT device sign-in](https://docs.litellm.ai/docs/providers/chatgpt#sign-in-before-starting-the-proxy)
with the intended account before adding a `chatgpt/` deployment. Give the deployment its own alias and authorize only
intended callers. Keep the existing Magpie deployments and verify the native alias after a controlled LiteLLM restart.
Never run a pilot and production from copies of the same refresh token at the same time.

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

## Open WebUI over Tailscale

Open WebUI uses `open-webui_internal` for direct HTTP from its Tailscale sidecar, `ai_network` to reach LiteLLM,
and `postgres_internal` for its database. Set `OPEN_WEBUI_LAN_IP` to the NAS LAN IPv4 address to publish the
fallback HTTP listener on TCP 8080. Restrict the port to intended LAN clients in DSM Firewall because this
listener is reached directly, outside the tailnet policy. The old macvlan address and its Docker alias go away.
Remove `OPEN_WEBUI_MAC_ADDRESS` and `OPEN_WEBUI_DOMAIN` from the deployment environment once the old release
is retired. The app and sidecar both use the existing `DNS_IP` setting.

Verify that the effective tailnet policy grants TCP 443 to `tag:svc-open-webui` only for the intended users.
Deploy the signed Compose release and run the updated DSM firewall reconciliation task. Then configure Serve:

```sh
docker exec open-webui-ts tailscale serve --bg --https=443 http://open-webui:8080
docker exec open-webui-ts tailscale serve status
```

Serve keeps its settings in the existing sidecar state volume. Check the UI login and an existing-model chat
over the tailnet HTTPS URL. The app continues to use its existing LiteLLM virtual key and PostgreSQL volume.

## Beszel Hub UI over Tailscale

Beszel Hub and its Tailscale sidecar share a dedicated Docker bridge. Set `BESZEL_LAN_IP` to the NAS LAN
IPv4 address. This publishes HTTP TCP 8090 on that address and sets the hub URL used in links and agent
setup. Restrict the port to intended LAN clients and WebSocket agents in DSM Firewall.

The old macvlan address and its Docker alias go away. After retiring the old release, remove
`BESZEL_MAC_ADDRESS` and `BESZEL_DOMAIN` from the deployment environment. Both containers use the existing
`DNS_IP`. Update `HUB_URL` on WebSocket agents that still point to the old address, and check reachability
to agents the hub contacts over SSH.

Verify that the effective tailnet policy grants TCP 443 to `tag:svc-beszel` only for the intended users.
Deploy the signed Compose release and run the updated DSM firewall reconciliation task. Check the existing
Serve route, or configure it if missing or pointing to a different target:

```sh
docker exec beszel-hub-ts tailscale serve status
docker exec beszel-hub-ts tailscale serve --bg --https=443 http://beszel-hub:8090
```

Open the Beszel tailnet URL and confirm the UI loads and existing agents are still connected.

## Magpie over Tailscale

Magpie's browser UI uses private Tailscale HTTPS. The app publishes no LAN ports. The sidecar reaches
`http://magpie:3430` on `magpie_bridge`, which also provides outbound access for sign-in and inference.
Only LiteLLM and Magpie join `magpie_internal`. LiteLLM calls `http://magpie:3425/v1` on that bridge with a
scoped Magpie gateway key. Open WebUI and coding clients continue to use LiteLLM.

Before deploying the signed release:

1. Set `TS_AUTHKEY_MAGPIE` through the private secret workflow and use a non-ephemeral key for
   `tag:type-docker`, `tag:hosting-onpremise`, and `tag:svc-magpie`. Check every matching grant and ACL
   so only the owner can reach the Magpie node on TCP 443. The web listener can also handle API routes.
2. Set `MAGPIE_WEB_KEY` to a unique random key of at least 16 characters, for example from
   `openssl rand -hex 32`. The app can print a bootstrap URL containing the key in its startup logs.
   Keep the URL and logs private.
3. Create `magpie/config` on NAS-local storage under `VOLUME_BASE_DIRECTORY`, owned by `65532:65532`
   with mode `0700`. Provision `tailscale/magpie` as `root:root` with mode `0700`. Preserve both
   directories on updates. Magpie stores provider sign-ins and gateway keys under `/config`.
4. Install the signed DSM firewall reconciler with Magpie support. Run the existing reconciliation task
   after deploying. Verify both private Docker paths and outbound DNS and HTTPS before signing in.

After the sidecar enrolls and HTTPS is enabled in the tailnet, configure Serve:

```sh
docker exec magpie-ts tailscale serve --bg --https=443 http://magpie:3430
docker exec magpie-ts tailscale serve status
```

Open the reported HTTPS host with `/?k=<your-web-key>` to initialize the browser session. In Magpie, enable
the intended provider and generate a dedicated gateway key for LiteLLM. Scope the key to the model you intend
to expose. In the LiteLLM Admin UI, add a model with provider model `openai/<exact-Magpie-model-id>`
and API base `http://magpie:3425/v1`. Set the Magpie gateway key as that model's upstream credential and
choose a client-facing alias. Check the exact upstream model ID using Magpie's authenticated model list.

Start with ChatGPT/Codex after confirming the plan permits the intended use. Verify a streamed Open WebUI chat
and a Codex Responses request with a tool call and follow-up. Leave metered fallback disabled. To roll back,
remove the LiteLLM alias, revoke the Magpie gateway key, and stop the sidecar if needed. Keep the protected
state volumes for recovery. See the [Magpie Docker documentation](https://usemagpie.ai/docs/docker).
