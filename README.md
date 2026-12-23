# Apple NOCA Parser — 33 ms Zero-VRAM Screen Parser for NVIDIA NOCA on Apple Silicon

[![CI](https://github.com/kaswani29/apple-noca-parser/actions/workflows/ci.yml/badge.svg)](https://github.com/kaswani29/apple-noca-parser/actions/workflows/ci.yml)

**Turn any Apple Silicon Mac into the zero-VRAM "Eyes" for NVIDIA NOCA.** A 486 KB native Swift 6 drop-in provider for `noca/parser` powered by Apple's Vision Neural Engine: accepts a PNG/JPEG screenshot and returns UI elements, normalized click bounds, and an optional numbered Set-of-Mark (SoM) image in **33–123 ms/frame** — keeping 100% of your discrete GPU VRAM free for the LLM.

The package targets macOS 15 or later on Apple Silicon. It uses Apple frameworks only, with no SwiftPM dependencies or model downloads of its own (486 KB release binary). The optional risk guard requires macOS 26 and an available Apple Intelligence system model.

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

## Build and run

```sh
swift build -c release
.build/release/apple-noca-parser
```

The default listener is `127.0.0.1:8095`. Stop it with Ctrl-C or SIGTERM. It serves one HTTP request per TCP connection and handles connections concurrently. Keep it on loopback unless you provide network access controls. The endpoint accepts screenshots without authentication or TLS.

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

## Connect NOCA

Run these commands where the NOCA router can reach the Mac at the specified loopback address.

```sh
noca router provider create --name apple-parser --type local --base-url http://127.0.0.1:8095/parse
noca router route add --alias noca/parser --provider apple-parser --model omni-parser --capability parser --timeout 30
noca sandbox create --parser
```

The router sends its POST directly to the provider URL, including `/parse`. If the router runs inside another machine or container, its loopback address points to that environment.

## HTTP API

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

## Tests

With full Xcode selected, run `swift test`. With standalone Swift 6.3.3 Command Line Tools, pass the framework path to SwiftPM’s generated test runner so it discovers Swift Testing.

```sh
swift test -Xswiftc -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks
```

The standalone SDK also omits the Foundation Models macro plugin. Its build uses explicit `Generable` conformances with the same guided fields as the Xcode `@Generable` types.

Tests cover geometry, fusion, suppression, reading order, HTTP framing and routing, both response layouts, PNG/JPEG rendering, and a synthetic screenshot through Vision. The live Vision case skips if the process cannot allocate IOSurface-backed Core Video buffers. The other image tests use fixed observations and real ImageIO and Core Graphics operations.

## License

[Apache License 2.0](LICENSE)
