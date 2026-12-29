# MCP Studio

<img src=".github/app-icon.png" alt="MCP Studio app icon" width="128">

MCP Studio is a native macOS app for exploring and trying out MCP servers. It shows tools, resources, resource templates, and prompts, sends requests, displays results as an expandable schema or JSON, and records MCP traffic from other clients. It does not require an LLM.

![MCP Studio screenshot](.github/screenshot.jpg)

## Features

- Explore tools, resources, resource templates, and prompts without an LLM.
- Connect to local servers over stdio or remote servers over Streamable HTTP.
- Call tools using a form or JSON editor, inspect responses, and export results.
- Record requests and responses from MCP clients over stdio or Streamable HTTP, including HTTPS servers.
- Try the included City Archive demo server and use the app in English or German.

## Getting started

MCP Studio requires macOS 14 or later. Check [Releases](https://github.com/anga83/mcp-studio/releases) for available downloads, or build the app from source below.

## Build from source

Install the Xcode Command Line Tools with Swift 6, then clone the repository and build the app:

```sh
git clone https://github.com/anga83/mcp-studio.git
cd mcp-studio
./scripts/build-app.sh
open "dist/MCP Studio.app"
```

By default, the build produces a locally ad-hoc signed app for the build machine’s architecture. The app bundle includes a local demo server. Run the tests with `swift test`.

With ad hoc signing, macOS may require fresh Keychain approval after an update. If you have a code signing certificate, set the `MCP_STUDIO_SIGNING_IDENTITY` environment variable to the signing identity’s name or SHA-1 fingerprint when building. Use the same identity for subsequent builds. Switching identities may require authorizing existing items again.

## Record MCP traffic

Select a local server and choose **MCP recording → New recording**. Copy either the Codex TOML fields or the JSON fields into that server's existing client configuration, replacing `command` and `args`. Keep its environment variables and working directory in the client configuration, then reconnect the client. MCP Studio shows reconstructed messages as they arrive. Disconnect the client to stop recording. Each client launch requires a new recording because a capture file is never overwritten. You can reopen or move a capture to Trash in the recording view.

For a Streamable HTTP profile, **New recording** starts a loopback-only proxy. Replace the server URL in the client with the displayed local URL and reconnect. The proxy forwards requests to the configured HTTP or HTTPS endpoint, streams SSE responses, and keeps MCP session headers. Client headers take precedence; profile headers and bearer tokens fill in missing headers. Stop the proxy in the app when finished. The local URL contains an access secret: anyone who has it and can access the local machine can use the proxy and its configured credentials.

HTTP recording covers Streamable HTTP JSON and SSE messages; the older separate HTTP+SSE transport and browser-based OAuth are not supported. Requests with an `Origin` header are rejected, and redirects are not followed. Each request body and recorded JSON response is limited to 32 MB. HTTP headers and server stderr are not displayed or recorded. HTTP errors, malformed or non-JSON responses and interrupted streams may not appear as MCP messages. HTTPS uses normal system certificate validation. A client on another machine cannot reach the loopback proxy.

The capture is stored in the user's temporary directory, is readable only by its owner, and may be removed by macOS. It contains unredacted message bodies, including potentially sensitive data. The view retains at most 2,000 messages in memory; the capture itself remains complete unless a recording error occurs. A file's presence does not indicate whether the client is still connected.

The app also includes a command-line relay for local stdio servers. Configure the MCP client to launch the bundled `Contents/MacOS/MCPRecorder` executable instead of its normal server command, with arguments `--log`, an absolute path to a **new** capture file, `--`, the server executable's absolute path, and the server's usual arguments. The client's existing environment and working directory are inherited by the server. For example:

```text
MCPRecorder --log /path/to/new-capture.jsonl -- /absolute/path/to/server server-argument
```

The client must be reconnected through this relay; it cannot attach to an existing session. Every launch needs a different, non-existent capture path. The file is created with owner-only permissions and contains JSON lines with timestamps, directions and base64-encoded byte chunks. Chunks are not necessarily complete MCP messages; concatenate decoded chunks in order for each direction. Server stderr is forwarded to the client and is not captured. The relay reports recording errors on stderr; a failed write leaves an incomplete capture. Captures contain unredacted traffic, potentially including sensitive data; remove them when no longer needed.

Test the relay after a debug build with `python3 Tests/test_recorder.py`.

## Explore a server

1. Open **City Archive** for a demo or use **+** to add your own server.
2. For **Streamable HTTP**, enter the full MCP endpoint URL. You can optionally supply a bearer token and HTTP headers. Both HTTP and HTTPS work with remote endpoints, including Tailscale hostnames and IP addresses. Include the MCP path and port where needed, for example `http://vps.example-tailnet.ts.net:8080/mcp`. HTTP does not add TLS to the connection.
3. For **Local process**, choose the executable and put each argument on its own line. The app starts the program directly with the supplied arguments, optional working directory, and additional environment variables.
4. Choose a catalog entry. For tools, switch between the form and JSON editor. The app displays the server’s annotations about possible effects. The run button sends the tool call regardless of that classification.
5. Switch between **Schema** and **JSON** in the response. In **Schema**, use **Enlarge Image** to open a larger preview and **Save Image …** to save the image in its original format. The response menu offers copying, JSON export, and CSV export for flat data sets. Session history is kept until the app quits.

The app selects German or English from your preferred system languages and falls back to English. Choose a language or follow the system under **MCP Studio → Settings → Language**. To hide City Archive, use its context menu. Restore it with **Show demo server** in Settings.

Server profiles are stored in local app preferences. Bearer tokens, HTTP header values, and environment variable values are stored in the macOS Keychain. Pass credentials for local servers through environment variables because command arguments are stored with the profile.

When connecting or starting an HTTP recording, MCP Studio tries to read credentials without a password prompt. If macOS requires permission, enter the server credentials and choose **Use Once**. They apply only to this connection or recording and leave the saved item unchanged. To retrieve the saved credentials instead, choose **Use Keychain…**. macOS may ask for your keychain password when you choose this option or when you edit or remove a profile.

## MCP compatibility

The app supports `2026-07-28`, `2025-11-25`, `2025-06-18`, and `2025-03-26` over Streamable HTTP or stdio. It handles JSON and SSE responses over Streamable HTTP. Browser-based OAuth, the separate 2024 HTTP+SSE transport, and interactive MCP extensions such as MCP Apps are outside the current scope. If an operation asks for additional client capabilities, the app shows the server’s response.

## Project structure

`MCPCore` contains the MCP client and transport layers. `MCPStudio` contains the SwiftUI interface and profile storage. `MCPDemo` is a local stdio server with fictional exhibition data. `MCPRecorder` relays and records stdio traffic.
