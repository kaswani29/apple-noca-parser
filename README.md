# Apple NOCA Parser · v0.2.0

[![CI](https://github.com/kaswani29/apple-noca-parser/actions/workflows/ci.yml/badge.svg)](https://github.com/kaswani29/apple-noca-parser/actions/workflows/ci.yml)

Turn a screenshot into UI labels, normalized click bounds, and an optional numbered Set-of-Mark (SoM) image. Run a [single CLI command](#standalone-cli), give an agent [two MCP tools](#native-stdio-mcp-server), or use the default [NVIDIA NOCA HTTP server](#nvidia-noca-http-server) as a drop-in `noca/parser` provider.

**Apple Silicon · macOS 15+ · Swift 6 · no external SwiftPM dependencies.** Apple Vision processes screenshots locally. The optional risk guard needs macOS 26 and an available Apple Intelligence system model. PNG and JPEG inputs are limited to 64 million pixels. Local image files are limited to 64 MiB.

<p align="center">
  <img src="assets/noca_ane_demo.gif" alt="apple-noca-parser live 3-stage demo: raw macOS screenshot to Apple M4 ANE Set-of-Mark to macOS 26 FoundationModels risk guard" width="100%" />
</p>

## Live Visual Output (Before & After)

Real output from `.build/release/apple-noca-parser --enable-fm-guard` on an M4 Mac mini (`1280×800` macOS Settings UI): **22/22 controls detected (100% recall)** in **118 ms** Vision + SoM (`0 GPU VRAM`, `$0 cloud`), with Apple Intelligence `FoundationModels` highlighting **`#18 Purchase Pro Plan`** and **`#21 Delete Workspace`** in red as high-risk actions before an agent clicks.

<p align="center">
  <img src="assets/som_before_after.png" alt="Side-by-side comparison of input macOS screenshot and Apple M4 ANE Set-of-Mark output with FoundationModels high-risk highlights" width="100%" />
</p>

## Latency & Hybrid Architecture

Running GUI parsing on Apple Silicon Vision ANE frees 4–6 GB of discrete GPU VRAM on local agent rigs (e.g., pairing an M4 Mac mini as the zero-VRAM **Eyes** with an 8 GB GPU like a GTX 1070 as the **Brain** so 100% of GPU VRAM stays reserved for LLM reasoning).

<p align="center">
  <img src="assets/latency_comparison.png" alt="GUI screenshot parsing latency comparison: Apple M4 ANE Fast 33ms vs Accurate 123ms vs PyTorch OmniParser V2 RTX 4090 ~700ms and hybrid M4-Eyes + GTX-1070-Brain architecture" width="100%" />
</p>

## Install via Homebrew

The repository doubles as a [Homebrew tap](https://docs.brew.sh/Taps) via [`Formula/apple-noca-parser.rb`](Formula/apple-noca-parser.rb) — install from `HEAD` today while the tagged v0.2.0 release archive checksum is pending.

> Looking for a full macOS computer-use engine (AX + Vision ANE fusion, safe zero-cursor actions, 3-tier pluggable brain, MCP + NOCA)? Check out our companion flagship repo: **[`kaswani29/apple-use`](https://github.com/kaswani29/apple-use)**.

```sh
brew tap kaswani29/apple-noca-parser https://github.com/kaswani29/apple-noca-parser.git
brew install --HEAD kaswani29/apple-noca-parser/apple-noca-parser
apple-noca-parser --version
```

After the tag and checksum are published, omit `--HEAD` for the stable release. To run the HTTP listener at login, use `brew services start apple-noca-parser`. Stop it with `brew services stop apple-noca-parser` before running another listener on the same port.

### Build from source

Use Xcode or the standalone Swift 6 Command Line Tools. From a checkout, run the last three commands.

```sh
git clone https://github.com/kaswani29/apple-noca-parser.git
cd apple-noca-parser
swift build -c release
export PATH="$PWD/.build/release:$PATH"
apple-noca-parser --version
```

## Standalone CLI

```sh
apple-noca-parser parse screenshot.png --som out.png --accurate --enable-fm-guard --json
```

Omit `--json` for a summary with dimensions, timings, IDs, normalized bounds, labels and risk badges. For a quick text-only pass, use `apple-noca-parser parse --fast screenshot.png`. Options can go before or after the input path. The default is accurate OCR. Both `--ocr-level fast|accurate` and `--max-elements N` work here too.

`--som` creates missing parent directories and saves the overlay with owner-only permissions (`0600`). It refuses to overwrite the input image, including through hard links and symlinks. A `.jpg` or `.jpeg` output selects JPEG, otherwise the parser writes PNG. Override this with `--som-format png|jpeg`. Without `--som`, rendering is skipped. JSON output is one line with the [HTTP response fields](#example-response), omitting `som_image_base64` and adding `som_path` when the image is saved. Errors go to stderr with a nonzero exit status.

## Native stdio MCP server

Run `apple-noca-parser mcp` as a local subprocess. It speaks newline-delimited JSON-RPC 2.0 on stdin/stdout. Each request line may contain up to 1 MiB. It supports the **2025-11-25** `initialize` handshake and **2026-07-28** `server/discover` with stateless `tools/list` and `tools/call` requests carrying `_meta["io.modelcontextprotocol/protocolVersion"]`. Notifications receive no reply. No HTTP listener is needed.

| Tool | Input |
| --- | --- |
| `parse_screenshot` | Required `image_path` to a local PNG or JPEG. Absolute paths and `~/` work. |
| `capture_and_parse_screen` | Captures the main display, parses it and removes the temporary files. Capture times out after 15 seconds. |

Both accept optional `mode` (`fast` or `accurate`), `draw_som` (default `false`) and `enable_risk_guard` (boolean). The response starts with compact JSON text. With `draw_som: true`, a second content block holds the numbered PNG. The server accepts `--ocr-level`, `--max-elements` and `--enable-fm-guard` as defaults. A tool error returns `isError: true` with a text explanation.

Allow screen capture for the host app under **System Settings > Privacy & Security > Screen & System Audio Recording**. Grant these tools only to trusted clients. A client can read local screenshots and receive screen contents, which it may forward to its model provider.

The examples use the Apple Silicon Homebrew path. For a source build, replace it with the absolute path from `command -v apple-noca-parser`. Merge entries into existing client configuration files.

### Claude Code

```sh
claude mcp add --transport stdio apple-noca-parser -- /opt/homebrew/bin/apple-noca-parser mcp
```

### Cursor

Add this to `.cursor/mcp.json` in your project.

```json
{
  "mcpServers": {
    "apple-noca-parser": {
      "command": "/opt/homebrew/bin/apple-noca-parser",
      "args": ["mcp"]
    }
  }
}
```

### OpenCode

Add a local server to `opencode.json`.

```json
{
  "mcp": {
    "apple-noca-parser": {
      "type": "local",
      "command": ["/opt/homebrew/bin/apple-noca-parser", "mcp"],
      "enabled": true
    }
  }
}
```

### Antigravity

Open the MCP Servers panel and edit its `mcp_config.json`.

```json
{
  "mcpServers": {
    "apple-noca-parser": {
      "command": "/opt/homebrew/bin/apple-noca-parser",
      "args": ["mcp", "--enable-fm-guard"]
    }
  }
}
```

## NVIDIA NOCA HTTP server

With no subcommand, the parser starts the existing HTTP server. The following command makes the default address and port explicit.

```sh
apple-noca-parser --host 127.0.0.1 --port 8095
```

The default listener is `127.0.0.1:8095` and requires no configuration. Stop it with Ctrl-C or SIGTERM. To require authentication on `/parse` and `/v1/completions`, set a nonempty `APPLE_NOCA_TOKEN` in the server environment and send `Authorization: Bearer <token>` with each request. `/health` stays open. HTTP is unencrypted, so keep the listener on loopback unless you provide network access controls.

The server accepts one request per connection, with up to 32 connections, two active parses and four queued parses. Additional connections close immediately. A full parse queue returns `503` with `Retry-After: 1`. Cross-site browser requests, foreign or null origins, and nonlocal Host headers on loopback return `403`.

| Option | Default | Effect |
| --- | --- | --- |
| `--host <ip>` | `127.0.0.1` | Bind to an IPv4 or IPv6 address |
| `--port <port>` | `8095` | Listen on TCP port 1–65535 |
| `--ocr-level accurate\|fast` | `accurate` | Choose Vision text recognition level |
| `--som-format png\|jpeg` | `png` | Encode the annotated image as PNG or JPEG at quality 0.85 |
| `--max-elements <N>` | `128` | Keep up to N elements in reading order |
| `--enable-fm-guard` | off | Assess risky actions with Foundation Models |
| `--help`, `--version` | | Print usage or version and exit |

### Run at login with LaunchAgent

Build the release binary first and stop any foreground parser using the same port. From the repository in your macOS login session, run the command you need.

```sh
./scripts/install_launchagent.sh --dry-run  # Preview the plist
./scripts/install_launchagent.sh            # Install and start the agent
./scripts/install_launchagent.sh --uninstall # Stop and remove the agent
```

The agent runs with your user account and writes logs to `~/Library/Logs/apple-noca-parser`. Use `./scripts/install_launchagent.sh --help` to see the available options.

### Connect NOCA

Run these commands where the NOCA router can reach the Mac at the specified loopback address.

```sh
noca router provider create --name apple-parser --type local --base-url http://127.0.0.1:8095/parse
noca router route add --alias noca/parser --provider apple-parser --model omni-parser --capability parser --timeout 30
noca sandbox create --parser
```

The router sends its POST directly to the provider URL, including `/parse`. If the router runs inside another machine or container, its loopback address points to that environment.

### HTTP API

Check liveness with `curl -sS http://127.0.0.1:8095/health`. The response is `{"status":"ok","engine":"apple-vision-ane"}`. This checks the HTTP service only.

Use the macOS `base64` command with an existing screenshot. Piping the JSON through stdin keeps the image out of the shell’s argument list. The router-style request includes a PNG SoM by default.

```sh
{ printf '{"image":"'; base64 -i screenshot.png | tr -d '\n'; printf '"}'; } |
  curl -sS http://127.0.0.1:8095/parse \
    -H 'Content-Type: application/json' --data-binary @- > response.json
```

The direct endpoint accepts the same body. This example uses a JPEG data URL and skips the SoM.

```sh
{ printf '{"model":"noca/parser","include_som":false,"image":"data:image/jpeg;base64,'; \
  base64 -i screenshot.jpg | tr -d '\n'; printf '"}'; } |
  curl -sS http://127.0.0.1:8095/v1/completions \
    -H 'Content-Type: application/json' -H 'X-Model-Id: noca/parser' --data-binary @-
```

Both endpoints accept a base64 `image` string with or without the data URL prefix. The optional `model` and `X-Model-Id` are accepted for compatibility. Use a JSON boolean for `include_som`. Setting it to `false` omits `som_image_base64`, retains `som_media_type`, and sets `som_ms` to zero.

The complete JSON body, including base64 expansion, is limited to 25 MiB (26,214,400 bytes). POST requires `Content-Length`. The server accepts fragmented TCP reads and answers `Expect: 100-continue` before waiting for the payload. HTTP chunked transfer encoding is unsupported. Decoded images are limited to 64 megapixels to bound memory use.

### Example response

This illustrative response uses `include_som: false` with the default PNG setting.

```json
{
  "omni_parser": {
    "parsed_content_list": [
      {
        "id": 0, "type": "button", "bbox": [0.07, 0.2, 0.34, 0.33],
        "interactivity": true, "content": "Continue",
        "source": "apple_vision_fused", "confidence": 0.95
      }
    ],
    "image_size": {"width": 1280, "height": 800}
  },
  "parsed_content_list": [
    {
      "id": 0, "type": "button", "bbox": [0.07, 0.2, 0.34, 0.33],
      "interactivity": true, "content": "Continue",
      "source": "apple_vision_fused", "confidence": 0.95
    }
  ],
  "som_media_type": "image/png",
  "latency": 0.042,
  "parse_ms": 42.0,
  "element_count": 1,
  "timings_ms": {
    "decode_ms": 2.0, "vision_ms": 39.8, "merge_ms": 0.2,
    "som_ms": 0.0, "fm_guard_ms": 0.0, "total_ms": 42.0
  },
  "engine": "apple-vision-ane",
  "fm_guard": {
    "enabled": false, "available": false, "used": false,
    "status": "disabled", "flagged_ids": []
  }
}
```

Both lists contain the same elements. Each `bbox` is `[left, top, right, bottom]` normalized to the source image, with origin at the top left. Multiply x coordinates by width and y coordinates by height for pixels. Coordinates and confidence are rounded to four decimal places. IDs start at zero. `latency` is in seconds. `parse_ms` and `timings_ms.total_ms` measure the same pipeline time in milliseconds, through SoM base64 encoding and before final JSON serialization and network I/O.

Errors have an `error` string. Malformed requests and invalid images return 400, unknown routes 404, wrong methods 405, oversized bodies or images 413, and Vision or rendering failures 500.

## Apple Silicon pipeline

1. ImageIO validates PNG or JPEG data and decodes the image. Vision runs text recognition with language correction and rectangle detection together in a single image request handler. Apple’s scheduler selects supported compute devices, including the Neural Engine when available. The engine label does not guarantee ANE execution for every stage.
2. The parser converts Vision’s bottom-left boxes to top-left coordinates using `top = 1 - (y + height)` and `bottom = 1 - y`. It removes background rectangles and assigns each label to the smallest eligible control enclosing at least 70% of its area. Fused controls use the rectangle’s click bounds. Wide, sparsely labeled fields and placeholder text suggest inputs.
3. Remaining labels become text. Non-overlapping unlabeled rectangles become inputs or icons. Source labels are `apple_vision_fused`, `apple_vision_ocr`, and `apple_vision_rect`, in suppression priority order. Non-maximum suppression uses an IoU threshold of 0.55. The parser groups nearby vertical centers into rows, orders each row left to right, and assigns IDs.
4. With `--enable-fm-guard`, the on-device model receives batches of IDs, types and truncated labels. A successful assessment adds `risk` (`none`, `low`, `medium`, or `high`) and a short `risk_reason` for flagged elements. If the model is unavailable or generation fails, parsing continues without risk fields. Check `fm_guard.used` and `status` before relying on an empty `flagged_ids` list. Risk labels are advisory.
5. Core Graphics and Core Text draw two-pixel borders and numbered badges. High risk is red, buttons blue, text green, and icons and inputs orange. ImageIO encodes the result. No AppKit event loop is needed.

## 5-Scenario Apple M4 ANE Benchmark

Measured on an **Apple M4 Mac mini** running **macOS 26.5.2** (612 KB release binary, `apple-noca-parser 0.2.0`, 3 measured runs per mode after 1 warmup run). Unlike the warm HTTP daemon timing above, CLI wall time includes **process launch, disk image I/O, Vision OCR + rectangle detection, SoM PNG encoding, and JSON output**. Full samples live in [`benchmarks/m4_ane_benchmark.json`](benchmarks/m4_ane_benchmark.json).

<p align="center">
  <img src="assets/m4_5scenario_benchmark.png" alt="5-scenario Apple M4 Mac mini benchmark chart for apple-noca-parser v0.2.0 covering fast OCR, accurate OCR, peak RSS, element counts, and FoundationModels risk guard" width="100%" />
</p>

<!-- BENCHMARK_TABLE -->
| Scenario | Pixels | Elements (fast / acc) | Fast median (RSS) | Accurate median (RSS) | Accurate + FM guard |
| --- | --- | :---: | ---: | ---: | ---: |
| Settings, Retina | 2560×1600 | 37 / 37 | 175.5 ms (114.8 MiB) | 360.4 ms (137.9 MiB) | — |
| Settings, standard | 1280×800 | 36 / 36 | 140.3 ms (63.1 MiB) | 386.3 ms (86.9 MiB) | — |
| Dark code IDE | 1920×1080 | 68 / 77 | 175.9 ms (88.1 MiB) | 404.2 ms (114.4 MiB) | — |
| Browser checkout | 1440×900 | 39 / 42 | 149.6 ms (67.2 MiB) | 328.7 ms (90.8 MiB) | 9,083.4 ms (19 flagged) |
| Confirmation dialog | 800×600 | 8 / 8 | 120.8 ms (46.7 MiB) | 237.8 ms (64.7 MiB) | 1,117.0 ms (2 flagged) |
<!-- /BENCHMARK_TABLE -->

> **FoundationModels caveat (honest finding):** The optional on-device macOS 26 `SystemLanguageModel` guard runs locally with zero cloud calls, excludes `.icon`/`.input` elements so raw form values and unlabeled icons are never sent, and flagged both `Purchase $299` and `Delete Account` on `browser_checkout` and `Erase Disk` on `modal_dialog`. However, as a small on-device model it **over-flagged nearby labels** (`browser_checkout`: 19 total including prices/titles/headings; `modal_dialog`: `Disk Utility` alongside `Erase Disk`) and exhibited high latency variance (up to 48.4 s on one checkout sample). Keep `--enable-fm-guard` off for latency-critical loops and treat its risk labels as strictly advisory.

Build the release executable and run outside a restricted sandbox on macOS. The Python 3.9+ script uses only the standard library. It compiles a small Core Graphics/Core Text renderer once in a temporary directory. It does not capture your desktop or need Screen Recording permission.

```sh
swift build -c release
./scripts/benchmark_m4_scenarios.py --runs 3 --warmup --keep-images /tmp/noca-fixtures
./scripts/benchmark_m4_scenarios.py --from-json
```

The default is three measured runs per mode. `--warmup` discards one extra run per mode and scenario. `--keep-images` retains the input PNGs. The script writes `benchmarks/m4_ane_benchmark.json` and `assets/m4_5scenario_benchmark.png`. Use `--from-json [FILE]` to rebuild only the chart. It tries headless Chrome, then `rsvg-convert`, then the native renderer.

The JSON preserves all samples and reports median, minimum and maximum wall time in milliseconds. Stage timings, element count, guard status, flagged IDs and labels, and peak RSS (macOS `/usr/bin/time -l` bytes converted to MiB) come from the sample closest to the median. Check `fm_guard.used` before interpreting an empty flag list. Vision chooses compute devices automatically.

## Tests

With full Xcode selected, run `swift test`. With standalone Swift 6.3.3 Command Line Tools, pass the framework path to SwiftPM’s generated test runner so it discovers Swift Testing.

```sh
swift test -Xswiftc -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks
```

The standalone SDK also omits the Foundation Models macro plugin. Its build uses explicit `Generable` conformances with the same guided fields as the Xcode `@Generable` types.

Tests cover CLI options, file output, both MCP protocols, mock capture and permission errors, geometry, fusion, suppression, reading order, HTTP framing and routing, both response layouts, PNG/JPEG rendering, and a synthetic screenshot through Vision. The live Vision case skips if the process cannot allocate IOSurface-backed Core Video buffers. The other image tests use fixed observations and real ImageIO and Core Graphics operations.

## License

[Apache License 2.0](LICENSE)
