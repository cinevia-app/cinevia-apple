# Controlling the app via REST and MCP

*Deutsche Kurzfassung am Ende.*

Every Cinevia app (Apple TV, iPhone, iPad, Mac) can be controlled from outside: by scripts, by `curl`, by an
AI assistant via MCP. One catalogue of commands drives MCP tools, REST routes and the OpenAPI description,
so a command means the same on every path. Full reference: [steuerung.md](steuerung.md) (German),
tools: [steuerung-werkzeuge.md](steuerung-werkzeuge.md), OpenAPI: [steuerung-openapi.json](steuerung-openapi.json).

This is about the **app**. To let an assistant manage your archive (catalogue, matching, diagnosis), connect
the **server**: [server MCP guide](https://github.com/cinevia-app/cinevia/blob/main/docs/mcp-einstieg.en.md).

## Addresses

| Path | Address | When |
|---|---|---|
| Loopback (same Mac) | `http://127.0.0.1:47811/mcp` | when remote control is on |
| Local network | `https://<device-ip>:47812/mcp` | switch "local network" (default: on for iOS/tvOS, off for macOS) |
| Bonjour | `_cinevia-app._tcp` | with local network |

Switch it on and manage access in the app's settings under **API & MCP**.

## Pair and connect

1. Ask for pairing: `curl -k -H 'Content-Type: application/json' -d '{"geraet_name":"Laptop","geraet_art":"rechner","plattform":"macos"}' https://<ip>:47812/api/v1/pairing`
   → returns an `id`; **a PIN appears on the app's screen**.
2. Confirm: `curl -k -H 'Content-Type: application/json' -d '{"code":"<PIN>"}' https://<ip>:47812/api/v1/pairing/<id>/bestaetigen`
   → returns the token once (`st1_…`). Or create a token in the settings.
3. Trust the device's certificate (self-signed; compare the fingerprint with the one in the settings):
   share the PEM from the settings ("Share certificate (PEM)") or
   `echo | openssl s_client -connect <ip>:47812 2>/dev/null | openssl x509 > ~/.cinevia/wohnzimmer.pem`.
4. Claude Code:

   ```bash
   claude mcp add --transport http cinevia-app http://127.0.0.1:47811/mcp --header "Authorization: Bearer st1_..."   # same Mac
   claude mcp add --transport http wohnzimmer https://<ip>:47812/mcp --header "Authorization: Bearer st1_..."  # Apple TV
   NODE_EXTRA_CA_CERTS=~/.cinevia/wohnzimmer.pem claude      # start Claude Code so that it trusts the device
   ```

   Claude Desktop and stdio-only clients: via `mcp-remote` as in the
   [server guide](https://github.com/cinevia-app/cinevia/blob/main/docs/mcp-einstieg.en.md#claude-desktop).

## Examples

- *"Pause the living room Apple TV and switch to the German audio track."*
- *"What is playing on the iPad, and how far in?"*
- *"Take a screenshot of the app's screen and tell me why the subtitle looks wrong."*

## Safety

- Every client needs a token from pairing (PIN on screen) or from the settings; tokens have roles and can be
  revoked in the settings.
- Requests are accepted only from loopback and the local network. Do not forward the ports.
- Screenshots via the API show only the app's own screen.

---

**Deutsch:** In den Einstellungen unter „API & MCP“ einschalten, koppeln (PIN erscheint auf dem Bildschirm),
dann `claude mcp add --transport http cinevia-app http://127.0.0.1:47811/mcp --header "Authorization: Bearer st1_..."`
(Mac) bzw. `https://<ip>:47812/mcp` im Heimnetz mit dem Zertifikat aus den Einstellungen. Ausführlich:
[steuerung.md](steuerung.md).
