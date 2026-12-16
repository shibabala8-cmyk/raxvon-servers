# raxvon-servers

The signed server list used by the RAXVON VPN app. `.github/workflows/servers.yml` rebuilds it
twice an hour and copies it to the GitLab and Codeberg mirrors. If GitHub Actions stops,
`.gitlab-ci.yml` on GitLab acts as a standby publisher: it signs with the same key and
publishes only when no published copy is fresh.

| File | What it is |
|---|---|
| `servers.json` | Server list, format version 2: one entry per country with healthy servers, plus `mirrors` (backup addresses the app learns) |
| `servers.json.sig` | Base64 DER ECDSA P-256 (SHA256withECDSA) signature over the exact bytes of `servers.json` |
| `history.json` | Recent check results per server id (ids are SHA-256 hashes, with no addresses) |
| `list-signing-key.pub.pem` | Public key (SPKI PEM) that the app uses to verify the list |
| `ci/publish-mirror.sh` | Copies the list to one mirror; never replaces a correctly signed newer list |
| `ci/gitlab-publish.sh` | The standby publisher run by `.gitlab-ci.yml` |

Only servers that passed a real check are published: TCP, a full Xray connection, and an
exit-country check through the tunnel. The app rejects a list whose signature does not
verify or whose `serial` is not newer than the one it already has.

Mirrors (all serve the same bytes):

- `https://raw.githubusercontent.com/shibabala8-cmyk/raxvon-servers/main/servers.json`
- `https://cdn.jsdelivr.net/gh/shibabala8-cmyk/raxvon-servers@main/servers.json`
- `https://shibabala8-cmyk.github.io/raxvon-servers/servers.json`
- `https://gitlab.com/shibabala8-cmyk/raxvon-servers/-/raw/main/servers.json`
- `https://codeberg.org/shibabala8-cmyk/raxvon-servers/raw/branch/main/servers.json`
