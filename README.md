# MCP Studio

<img src=".github/app-icon.png" alt="MCP Studio app icon" width="128">

[Deutsch](README.de.md)

MCP Studio is a native macOS app for exploring and trying out MCP servers. It shows tools, resources, resource templates, and prompts, sends requests, and displays results as an expandable schema or JSON. It does not require an LLM.

![MCP Studio screenshot](.github/screenshot.jpg)

## Build and run

You need macOS 14 or later and the Xcode Command Line Tools with Swift 6. From the project directory:

```sh
./scripts/build-app.sh
open "dist/MCP Studio.app"
```

The build produces a locally ad-hoc signed app for the build machine’s architecture. The app bundle includes a local demo server. Run the tests with `swift test`.

The **Build macOS app** workflow runs on pushes to `main`, version tags, pull requests, and on demand. After a successful run, download the **MCP-Studio-macOS-arm64.zip** ZIP artifact in GitHub **Actions** to get the Apple Silicon app. Pushing a `v*` tag also publishes the ZIP as a GitHub Release.

## Explore a server

1. Open **City Archive** for a demo or use **+** to add your own server.
2. For **Streamable HTTP**, enter the full MCP endpoint URL. You can optionally supply a bearer token and HTTP headers. Both HTTP and HTTPS work with remote endpoints, including Tailscale hostnames and IP addresses. Include the MCP path and port where needed, for example `http://vps.example-tailnet.ts.net:8080/mcp`. HTTP does not add TLS to the connection.
3. For **Local process**, choose the executable and put each argument on its own line. The app starts the program directly with the supplied arguments, optional working directory, and additional environment variables.
4. Choose a catalog entry. For tools, switch between the form and JSON editor. The app displays the server’s annotations about possible effects. The run button sends the tool call regardless of that classification.
5. Switch between **Schema** and **JSON** in the response. The response menu offers copying, JSON export, and CSV export for flat data sets. Session history is kept until the app quits.

The app selects German or English from your preferred system languages and falls back to English. Choose a language or follow the system under **MCP Studio → Settings → Language**. To hide City Archive, use its context menu. Restore it with **Show demo server** in Settings.

Server profiles are stored in local app preferences. Bearer tokens, HTTP header values, and environment variable values are stored in the macOS Keychain. Pass credentials for local servers through environment variables because command arguments are stored with the profile.

## MCP compatibility

The app supports `2026-07-28`, `2025-11-25`, `2025-06-18`, and `2025-03-26` over Streamable HTTP or stdio. It handles JSON and SSE responses over Streamable HTTP. Browser-based OAuth, the separate 2024 HTTP+SSE transport, and interactive MCP extensions such as MCP Apps are outside the current scope. If an operation asks for additional client capabilities, the app shows the server’s response.

## Project structure

`MCPCore` contains the MCP client and transport layers. `MCPStudio` contains the SwiftUI interface and profile storage. `MCPDemo` is a local stdio server with fictional exhibition data.
