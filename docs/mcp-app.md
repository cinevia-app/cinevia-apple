# Controlling the app via REST and MCP

Every Cinevia app (Apple TV, iPhone, iPad, Mac) can be controlled from outside: by scripts, by `curl`, by an
AI assistant via MCP. One catalog of commands drives MCP tools, REST routes and the OpenAPI description,
so a command means the same on every path. Full reference: [control.md](control.md),
tools: [control-tools.md](control-tools.md), OpenAPI: [control-openapi.json](control-openapi.json).

This is about the **app**. To let an assistant manage your archive (catalog, matching, diagnostics), connect
the **server**: [server MCP guide](https://github.com/cinevia-app/cinevia/blob/main/docs/mcp-getting-started.md).

## Addresses

| Path | Address | When |
|---|---|---|
| Loopback (same Mac) | `http://127.0.0.1:47811/mcp` | when remote control is on |
| Local network | `https://<device-ip>:47812/mcp` | switch "local network" (default: on for iOS/tvOS, off for macOS) |
| Bonjour | `_cinevia-app._tcp` | with local network |

Switch it on and manage access in the app's settings under **API & MCP**.

## Pair and connect

1. Ask for pairing: `curl -k -H 'Content-Type: application/json' -d '{"device_name":"Laptop","device_kind":"computer","platform":"macos"}' https://<ip>:47812/api/v2/pairing`
   → returns an `id`; **a PIN appears on the app's screen**.
2. Confirm: `curl -k -H 'Content-Type: application/json' -d '{"code":"<PIN>"}' https://<ip>:47812/api/v2/pairing/<id>/confirm`
   → returns the token once (`st1_…`). Or create a token in the settings.
3. Trust the device's certificate (self-signed; compare the fingerprint with the one in the settings):
   share the PEM from the settings ("Share Certificate (PEM)") or
   `echo | openssl s_client -connect <ip>:47812 2>/dev/null | openssl x509 > ~/.cinevia/living-room.pem`.
4. Claude Code:

   ```bash
   claude mcp add --transport http cinevia-app http://127.0.0.1:47811/mcp --header "Authorization: Bearer st1_..."   # same Mac
   claude mcp add --transport http living-room https://<ip>:47812/mcp --header "Authorization: Bearer st1_..." # Apple TV
   NODE_EXTRA_CA_CERTS=~/.cinevia/living-room.pem claude     # start Claude Code so that it trusts the device
   ```

   Other clients: type "HTTP" or "Streamable HTTP" with the same address and header, as in the
   [server guide](https://github.com/cinevia-app/cinevia/blob/main/docs/mcp-getting-started.md#1-connecting).

## Examples

- *"Pause the living room Apple TV and switch to the German audio track."*
- *"What is playing on the iPad, and how far in?"*
- *"Take a screenshot of the app's screen and tell me why the subtitle looks wrong."*

## Safety

- Every client needs a token from pairing (PIN on screen) or from the settings; tokens have roles and can be
  revoked in the settings.
- Requests are accepted only from loopback and the local network. Do not forward the ports.
- Screenshots via the API show only the app's own screen.

