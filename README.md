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

Open WebUI uses `http://litellm:4000/v1` and its existing scoped virtual key. For tailnet clients, use the HTTPS URL
of the LiteLLM Tailscale node on port `8443`, with `/v1` as the API base and a separate scoped virtual key per client.
This listener serves `GET /v1/models` and `POST /v1/chat/completions` or `POST /v1/responses` on those exact paths.
The owner's Admin UI is on port `443` at `/ui/` and also requires LiteLLM admin authentication.

Tailscale Serve terminates HTTPS and forwards to HAProxy on the sidecar's loopback. HAProxy reaches LiteLLM over
`litellm_internal` and restricts the inference listener to the routes above. The existing `ai_network` carries
Open WebUI's direct connection to LiteLLM.

Before the signed release is deployed:

1. Back up the LiteLLM database and preserve the existing `LITELLM_SALT_KEY`. The LiteLLM upgrade can migrate the
   database. `STORE_MODEL_IN_DB` enables model management in the UI. Keep existing static model entries and avoid
   creating duplicate deployments for those names in the UI.
2. Enable tailnet HTTPS and MagicDNS, and define ownership of `tag:svc-litellm`. Grant only your user TCP `443`
   to this tag. Grant TCP `8443` to approved API clients. Check existing wildcard grants and ACLs for unintended
   access before enrolling the node.
3. Set `TS_AUTHKEY_LITELLM` through the same private secret workflow used for the other sidecars. Use a
   non-ephemeral, tag-scoped enrollment key and persist the `tailscale/litellm` state directory.
4. Save the [Serve example](.github/scripts/fixtures/litellm-serve.json) as
   `${VOLUME_BASE_DIRECTORY}/tailscale/litellm-serve/serve.json`, with the literal `${TS_CERT_DOMAIN}` placeholders.
   The sidecar mounts this directory read-only and expands the placeholders to its tailnet DNS name. Keep the file
   available before the signed release deploys. The separate `tailscale/litellm` directory holds writable node state.

After deployment, verify `tailscale serve status` in the sidecar, owner login, the API allowlist with a scoped key,
denial of admin access from an API-only identity and an existing-model conversation from Open WebUI. When replacing
the Tailscale container, recreate `litellm-ingress` with it so the proxy joins the new namespace. To remove ingress
quickly, revoke the new tailnet grants or stop `litellm-ts` and `litellm-ingress`. Restore Compose changes through
a signed fix-forward release.
