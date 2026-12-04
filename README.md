# raxvon-servers

The signed server list used by the RAXVON VPN app. It is rebuilt every 3 hours by
`.github/workflows/servers.yml`.

| File | What it is |
|---|---|
| `servers.json` | Server list, format version 2: 16 countries and 2 special pools, each with a status of `ok`, `limited` or `unavailable` |
| `servers.json.sig` | Base64 DER ECDSA P-256 (SHA256withECDSA) signature over the exact bytes of `servers.json` |
| `history.json` | Recent check results per server id (ids are SHA-256 hashes, with no addresses) |
| `list-signing-key.pub.pem` | Public key (SPKI PEM) that the app uses to verify the list |

Only servers that passed a real check are published: TCP, a full Xray connection, and an
exit-country check through the tunnel. The app rejects a list whose signature does not
verify or whose `serial` is not newer than the one it already has.

Mirrors (all serve the same bytes):

- `https://raw.githubusercontent.com/shibabala8-cmyk/raxvon-servers/main/servers.json`
- `https://cdn.jsdelivr.net/gh/shibabala8-cmyk/raxvon-servers@main/servers.json`
- `https://shibabala8-cmyk.github.io/raxvon-servers/servers.json`
