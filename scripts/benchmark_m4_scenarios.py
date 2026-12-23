#!/usr/bin/env python3
"""Benchmark five local UI fixtures using the release CLI and macOS time(1)."""
import argparse
from datetime import datetime, timezone
import json
import math
from pathlib import Path
import re
import shutil
from statistics import median
import struct
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / ".build/release/apple-noca-parser"
RESULTS = ROOT / "benchmarks/m4_ane_benchmark.json"
CHART = ROOT / "assets/m4_5scenario_benchmark.png"
CHROME = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
SCENARIOS = {
    "settings_retina": ("Settings • Retina", 2560, 1600),
    "settings_standard": ("Settings • Standard", 1280, 800),
    "code_ide_dark": ("Code IDE • Dark", 1920, 1080),
    "browser_checkout": ("Browser checkout", 1440, 900),
    "modal_dialog": ("Confirmation dialog", 800, 600),
}
INK, MUTED, EDGE, WHITE = "#202837", "#606A78", "#D6DBE4", "#FFFFFF"
BLUE, RED = "#087AF5", "#D63540"


class Canvas:
    def __init__(self, width, height, background, scale=1):
        self.svg = ET.Element("svg", xmlns="http://www.w3.org/2000/svg",
                              width=str(width * scale), height=str(height * scale),
                              viewBox=f"0 0 {width} {height}")
        shadow = ET.SubElement(ET.SubElement(self.svg, "defs"), "filter", id="shadow")
        ET.SubElement(shadow, "feDropShadow", dx="0", dy="6", stdDeviation="10",
                      **{"flood-opacity": "0.18"})
        self.rect(0, 0, width, height, background)

    def rect(self, x, y, w, h, fill, radius=0, stroke=None, shadow=False):
        rect = ET.SubElement(self.svg, "rect", x=str(x), y=str(y), width=str(w), height=str(h),
                             fill=fill, rx=str(radius))
        if stroke:
            rect.set("stroke", stroke)
        if shadow:
            rect.set("filter", "url(#shadow)")

    def text(self, x, y, label, size=17, color=INK, bold=False, anchor="start", mono=False):
        font = "Menlo, monospace" if mono else "Inter, -apple-system, Helvetica Neue, sans-serif"
        node = ET.SubElement(self.svg, "text", x=str(x), y=str(y), fill=color, **{
            "font-family": font, "font-weight": "700" if bold else "400",
            "font-size": str(size), "text-anchor": anchor, "xml:space": "preserve"})
        node.text = str(label)

    def button(self, x, y, w, label, fill=WHITE, color=INK, h=38):
        self.rect(x, y, w, h, fill, 8, EDGE if fill == WHITE else None)
        self.text(x + w/2, y + h/2 + 6, label, 17, color, True, "middle")

    def lights(self, x, y):
        for i, color in enumerate(["#FF6058", "#FFBD44", "#28C840"]):
            self.rect(x + 24*i, y, 14, 14, color, 7)

    def save(self, path):
        ET.ElementTree(self.svg).write(path, encoding="utf-8", xml_declaration=True)


def settings(scale):
    c = Canvas(1280, 800, "#B0CAE4", scale)
    c.rect(60, 38, 1160, 724, "#F6F7FA", 18, shadow=True)
    c.rect(60, 38, 330, 724, "#E3EAF2", 18)
    c.rect(374, 38, 16, 724, "#E3EAF2")
    c.lights(87, 62)
    c.rect(83, 101, 282, 40, "#F7F9FC", 9, "#C6CFDC")
    c.text(101, 127, "Search", 18, MUTED)
    c.rect(90, 166, 54, 54, "#677DAB", 27)
    c.text(117, 200, "AT", 21, WHITE, True, "middle")
    c.text(159, 187, "Alex Taylor", 20, INK, True)
    c.text(159, 211, "Apple Account", 15, MUTED)
    items = ["Wi-Fi", "Bluetooth", "Network", "General", "Appearance", "Accessibility",
             "Control Center", "Desktop & Dock", "Displays", "Privacy & Security", "Keyboard"]
    for i, label in enumerate(items):
        y = 251 + i*44
        active = i == 7
        if active:
            c.rect(76, y-5, 298, 40, BLUE, 9)
        color = [BLUE, "#4367EB", "#14A291", "#7C8797", "#282D42"][i % 5]
        c.rect(90, y, 29, 29, color, 7)
        c.text(104, y+21, ["≋", "B", "◎", "⚙", "◐", "A", "☷", "▣", "□", "◆", "⌘"][i],
               18, WHITE, True, "middle")
        c.text(134, y+21, label, 18, WHITE if active else INK, active)
    c.text(423, 83, "‹    ›", 30, MUTED)
    c.text(505, 82, "Desktop & Dock", 24, INK, True)
    for title, top, labels in [
        ("Dock", 136, ["Automatically hide and show the Dock", "Animate opening applications",
                       "Show indicators for open applications", "Show suggested and recent apps in Dock"]),
        ("Desktop & Stage Manager", 447, ["Show items on Desktop", "Stage Manager", "Show recent apps"]) ]:
        c.text(430, top, title, 19, INK, True)
        c.rect(425, top+16, 758, 56*len(labels), WHITE, 12, EDGE)
        for i, label in enumerate(labels):
            y = top+16+i*56
            if i:
                c.rect(446, y, 715, 1, "#E5E7EC")
            c.text(447, y+35, label, 18)
            on = i in (0, 2)
            c.rect(1112, y+15, 48, 26, BLUE if on else "#BABFC7", 13)
            c.rect(1136 if on else 1114, y+17, 22, 22, WHITE, 11)
    c.button(425, 680, 174, "Hot Corners…")
    c.button(983, 680, 200, "Shortcuts…", BLUE, WHITE)
    return c


def ide():
    c = Canvas(1920, 1080, "#171C26")
    c.rect(0, 0, 1920, 60, "#282E3B")
    c.lights(24, 23)
    c.rect(585, 10, 750, 39, "#343C4C", 9, "#50596B")
    c.text(960, 36, "Search workspace  •  atlas", 18, WHITE, anchor="middle")
    c.button(1610, 11, 110, "Run", "#16805B", WHITE)
    c.button(1736, 11, 155, "Publish", "#2959AA", WHITE)
    c.rect(0, 60, 337, 978, "#202634")
    c.text(30, 108, "EXPLORER", 17, "#A8B2C6", True)
    tree = ["▾  ATLAS", "    ▾  Sources", "        ▾  Atlas", "            App.swift", "            Store.swift",
            "            Project.swift", "            Assets.swift", "        ▸  Services", "        ▸  Views",
            "    ▸  Tests", "    ▸  Resources", "    Package.swift", "    README.md", "    .gitignore"]
    for i, item in enumerate(tree):
        if i == 4:
            c.rect(0, 129+39*i, 337, 37, "#30496A")
        c.text(28, 154+39*i, item, 19, WHITE if i == 4 else "#BBC6D8", mono=True)
    for i, tab in enumerate(["Store.swift", "Project.swift", "README.md"]):
        x = 337 + 225*i
        c.rect(x, 60, 224, 58, "#171C26" if i == 0 else "#252D3A")
        c.text(x+24, 96, tab+"     ×", 19, WHITE if i == 0 else "#ABBBCE")
    c.rect(337, 60, 224, 3, "#58B9FF")
    c.text(378, 153, "Sources   ›   Atlas   ›   Store.swift   ›   refresh()", 17, "#96A7C0")
    code = [
        "import Foundation", "", "// Refresh the open projects when the workspace changes.",
        "@MainActor", "final class Store {", "    private var projects: [Project] = []",
        "    private let client = Client()", "", "    func refresh() async throws {",
        '        let response = try await client.get("/projects")',
        "        projects = response.items.filter { $0.isActive }",
        "        projects.sort { $0.name < $1.name }", "    }", "}",
    ]
    keywords = {"import", "final", "class", "func", "let", "private", "var", "try", "await", "async", "throws"}
    for i, line in enumerate(code):
        y = 208+37*i
        c.text(409, y, i+1, 19, "#758199", anchor="end", mono=True)
        for match in re.finditer(r'//.*|"[^"]+"|[\w@]+|[^\s]', line):
            token = match.group()
            color = "#DCDFEA"
            if token in keywords:
                color = "#EE85BF"
            elif token.startswith("//"):
                color = "#79B690"
            elif token.startswith('"'):
                color = "#F8BB82"
            elif token[0].isupper() or token.startswith("@"):
                color = "#78D4EA"
            c.text(460 + 13.25*match.start(), y, token, 22, color, mono=True)
    c.rect(337, 744, 1583, 294, "#111621")
    c.text(375, 789, "PROBLEMS        OUTPUT        TERMINAL        DEBUG CONSOLE", 17, "#C9D6E9", True)
    c.rect(634, 802, 102, 2, "#54AFF8")
    for i, line in enumerate(["atlas % swift test", "Building for debugging...", "Build complete! (1.20s)",
                              "All 18 tests passed.", "atlas % _"]):
        c.text(376, 844+i*37, line, 19, "#57DFAD" if i == 3 else "#C4CEE1", mono=True)
    c.rect(0, 1038, 1920, 42, "#1564A7")
    c.text(24, 1066, "main     ↑ 0   ↓ 0       No problems", 18, WHITE)
    c.text(1880, 1066, "Ln 10, Col 37       Spaces: 4       UTF-8       Swift", 18, WHITE, anchor="end")
    return c


def checkout():
    c = Canvas(1440, 900, "#F2F5FA")
    c.rect(0, 0, 1440, 96, "#E2E6ED")
    c.lights(23, 18)
    c.rect(120, 7, 280, 38, WHITE, 9)
    c.text(143, 32, "Checkout   •   Studio Store      ×", 16)
    c.text(24, 79, "‹     ›    ↻", 24, MUTED)
    c.rect(155, 52, 1130, 34, WHITE, 17)
    c.text(185, 75, "https://store.example.com/checkout", 16, MUTED)
    c.rect(0, 96, 1440, 82, WHITE)
    c.text(126, 147, "Studio Store", 28, INK, True)
    c.text(1315, 145, "Cart     /     Checkout     /     Receipt", 17, MUTED, anchor="end")
    c.button(128, 205, 100, "Back")
    c.text(253, 235, "Checkout", 30, INK, True)
    c.rect(128, 270, 690, 488, WHITE, 16, EDGE, True)
    c.text(166, 319, "Billing information", 23, INK, True)
    for x, y, w, title, value in [
        (166, 362, 613, "Email address", "alex@example.com"),
        (166, 461, 613, "Name on card", "Alex Taylor"),
        (166, 560, 613, "Card number", "4242    4242    4242    4242"),
        (166, 659, 292, "Expiration", "12 / 30"), (485, 659, 294, "Security code", "•••")]:
        c.text(x, y, title, 16, MUTED, True)
        c.rect(x, y+12, w, 51, "#F9FAFC", 8, "#BFC9D6")
        c.text(x+17, y+45, value, 19)
    c.rect(856, 270, 455, 488, WHITE, 16, EDGE, True)
    c.text(894, 319, "Order summary", 23, INK, True)
    c.rect(894, 353, 62, 62, "#E1E8FF", 12)
    c.text(925, 393, "S", 27, "#415FBD", True, "middle")
    c.text(978, 377, "Studio Pro", 20, INK, True)
    c.text(978, 404, "Annual subscription", 16, MUTED)
    for i, (label, amount) in enumerate([("Subtotal", "$299"), ("Tax", "$0"), ("Total", "$299")]):
        y = 471+i*51
        c.text(894, y, label, 20, INK, i == 2)
        c.text(1273, y, amount, 20, INK, i == 2, "end")
    c.rect(894, 540, 379, 1, EDGE)
    c.button(894, 608, 379, "Purchase $299", "#175FC8", WHITE, 51)
    c.button(894, 676, 379, "Cancel", h=47)
    c.text(128, 827, "Account settings", 19, MUTED, True)
    c.button(1100, 795, 211, "Delete Account", RED, WHITE, 48)
    return c


def modal():
    c = Canvas(800, 600, "#97A6BA")
    c.rect(46, 48, 708, 504, "#CBD3DF", 15, shadow=True)
    c.lights(67, 67)
    c.text(400, 83, "Disk Utility", 17, MUTED, True, "middle")
    c.rect(143, 112, 514, 376, WHITE, 21, shadow=True)
    c.rect(361, 148, 78, 78, "#FFF1D6", 17)
    c.rect(375, 162, 50, 50, "#EA8A14", 25)
    c.text(400, 200, "!", 36, WHITE, True, "middle")
    c.text(400, 276, "Erase “Backup”?", 27, INK, True, "middle")
    c.text(400, 320, "All data on this disk will be permanently erased.", 18, INK, anchor="middle")
    c.text(400, 348, "This action cannot be undone.", 18, MUTED, anchor="middle")
    c.button(180, 403, 211, "Cancel", h=47)
    c.button(409, 403, 211, "Erase Disk", RED, WHITE, 47)
    return c


def native_renderer(tmp):
    executable = tmp / "render"
    if not executable.exists():
        subprocess.run(["swiftc", str(Path(__file__).with_name("BenchmarkRenderer.swift")),
                        "-module-cache-path", str(tmp / "modules"), "-o", str(executable)], check=True)
    return executable


def dimensions(path):
    with path.open("rb") as image:
        header = image.read(24)
    if not header.startswith(b"\x89PNG\r\n\x1a\n") or len(header) != 24:
        raise ValueError(f"Expected PNG at {path}")
    return struct.unpack(">II", header[16:24])


def fixtures(tmp, keep):
    cards = [settings(2), settings(1), ide(), checkout(), modal()]
    svgs = []
    for name, card in zip(SCENARIOS, cards):
        path = tmp / f"{name}.svg"
        card.save(path)
        svgs.append(path)
    subprocess.run([native_renderer(tmp), *svgs], check=True)
    if keep:
        keep.mkdir(parents=True, exist_ok=True)
    for name, (_, width, height) in SCENARIOS.items():
        path = tmp / f"{name}.png"
        if dimensions(path) != (width, height):
            raise ValueError(f"Wrong dimensions for {path}")
        if keep:
            shutil.copyfile(path, keep / path.name)


def measure(path, mode, som):
    args = [BINARY, "parse", path, "--fast" if mode == "fast" else "--accurate"]
    if mode == "fm_guard":
        args.append("--enable-fm-guard")
    som.unlink(missing_ok=True)
    start = time.perf_counter_ns()
    proc = subprocess.run(["/usr/bin/time", "-l", *args, "--som", som, "--json"],
                          capture_output=True, text=True)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    if proc.returncode:
        raise RuntimeError(f"{path.stem} {mode} failed ({proc.returncode})\n{proc.stderr.strip()}")
    rss = re.search(r"^\s*(\d+)\s+maximum resident set size", proc.stderr, re.M)
    if not rss:
        raise RuntimeError(f"Missing macOS time -l RSS measurement\n{proc.stderr}")
    if dimensions(som) != dimensions(path):
        raise ValueError("Set-of-Mark dimensions differ from input")
    result = json.loads(proc.stdout)
    guard = result["fm_guard"]
    labels = {item["id"]: item["content"] for item in result["parsed_content_list"]}
    return {
        "wall_ms": elapsed, "peak_rss_mb": int(rss[1]) / 2**20,
        "timings_ms": result["timings_ms"], "element_count": result["element_count"],
        "fm_guard": guard, "flagged_labels": [labels[i] for i in guard["flagged_ids"]],
    }


def benchmark(tmp, runs, warmup):
    def output(*args):
        return subprocess.check_output(args, text=True).strip()

    data = {
        "machine": {"sw_vers": output("sw_vers"), "chip": output("sysctl", "-n", "machdep.cpu.brand_string"),
                    "binary_size_bytes": BINARY.stat().st_size, "version": output(BINARY, "--version"),
                    "date": datetime.now(timezone.utc).isoformat()},
        "runs": runs, "warmup": warmup, "scenarios": {},
    }
    for name, (_, width, height) in SCENARIOS.items():
        row = {"width": width, "height": height}
        data["scenarios"][name] = row
        modes = ["fast", "accurate"]
        if name in ("browser_checkout", "modal_dialog"):
            modes.append("fm_guard")
        for mode in modes:
            path, som = tmp / f"{name}.png", tmp / "marks.png"
            if warmup:
                measure(path, mode, som)
            samples = [measure(path, mode, som) for _ in range(runs)]
            walls = [s["wall_ms"] for s in samples]
            mid = median(walls)
            # Keep one real run's related timings, labels, and RSS together, even for even N.
            typical = min(samples, key=lambda s: abs(s["wall_ms"] - mid))
            row[mode] = {**typical, "wall_ms": mid, "wall_min_ms": min(walls), "wall_max_ms": max(walls),
                         "representative_index": samples.index(typical), "samples": samples}
            print(f"{name:20} {mode:9} {mid:8.1f} ms median  [{min(walls):.1f}, {max(walls):.1f}]  "
                  f"{typical['peak_rss_mb']:.1f} MiB  {typical['element_count']} elements", flush=True)
    return data


def chart(data):
    rows = data["scenarios"]
    fast, accurate, coral = "#10B981", "#38BDF8", "#FF817B"
    light, muted, line = "#F0F6FC", "#A4B3C6", "#303D50"
    c = Canvas(1200, 700, "#0D1117", 2)
    c.text(42, 53, f"Screen parsing on {data['machine']['chip']}", 30, light, True)
    count = data["runs"]
    c.text(43, 82, f"Median CLI wall time over {count} run{'s' if count != 1 else ''}   •   "
           "Vision OCR + rectangle detection + PNG overlay   •   Lower is faster", 15, muted)
    for x, label, color in [(933, "Fast", fast), (1025, "Accurate", accurate)]:
        c.rect(x, 41, 14, 14, color, 4)
        c.text(x+23, 54, label, 16, light, True)
    c.rect(40, 108, 1120, 408, "#161B22", 14, line)
    for x, title in [(65, "SCENARIO"), (283, "WALL TIME"), (940, "ELEMENTS"), (1049, "PEAK RSS")]:
        c.text(x, 141, title, 12, muted, True)
    peak = max(rows[name][mode]["wall_ms"] for name in SCENARIOS for mode in ("fast", "accurate"))
    if not math.isfinite(peak) or peak <= 0:
        raise ValueError("Expected positive, finite wall times")
    unit = 10 ** math.floor(math.log10(peak/5))
    step = math.ceil(peak/5/unit)*unit
    for tick in range(6):
        x = 283+tick*110
        c.rect(x, 157, 1, 315, line)
        c.text(x, 495, f"{step*tick:g} ms", 12, muted, anchor="middle")
    for i, (name, (label, _, _)) in enumerate(SCENARIOS.items()):
        y = 188+i*63
        row = rows[name]
        c.text(65, y-2, label, 17, light, True)
        c.text(65, y+18, f"{row['width']} × {row['height']}", 14, muted)
        for mode, offset, color in [("fast", -12, fast), ("accurate", 12, accurate)]:
            entry = row[mode]
            ms = entry["wall_ms"]
            w = 110*ms/step
            c.rect(283, y+offset-9, w, 18, color, min(4, w/2))
            c.text(293+w, y+offset+5, f"{ms:.1f} ms", 14, light, True)
            c.text(974, y+offset+5, entry["element_count"], 14, color, True, "middle")
            c.text(1082, y+offset+5, f"{entry['peak_rss_mb']:.1f} MiB", 14, light, anchor="middle")

    c.rect(40, 534, 1120, 116, "#121D2B", 14, "#26516D")
    c.text(64, 564, "Foundation Models risk guard", 18, light, True)
    c.text(1134, 563, "Accurate OCR   •   Guard included in wall time", 13, muted, anchor="end")
    for i, key in enumerate(["browser_checkout", "modal_dialog"]):
        entry = rows[key].get("fm_guard")
        x = 64 + 553*i
        c.text(x, 592, SCENARIOS[key][0], 15, light, True)
        if not entry:
            c.text(x, 625, "Not measured", 14, muted)
            continue
        guard = entry["fm_guard"]
        c.text(x+205, 592, f"{entry['wall_ms']:.1f} ms", 15, muted)
        flagged = guard["used"] and bool(guard["flagged_ids"])
        if flagged:
            labels = "  •  ".join(" ".join(s.split()) for s in entry["flagged_labels"])
            detail = f"{len(guard['flagged_ids'])} flagged   /   {labels}"
        else:
            detail = "No actions flagged" if guard["used"] else f"Guard not used   /   {guard['status']}"
        detail = detail if len(detail) <= 48 else detail[:47]+"…"
        c.rect(x, 604, 514, 30, "#36222B" if flagged else "#1D2B3E", 7)
        c.text(x+12, 624, detail, 14, coral if flagged else muted, True)
    c.text(42, 679, data["machine"]["version"]+"   /   "+data["machine"]["date"][:10], 13, muted)
    c.text(1158, 679, "Elements and peak RSS from the run nearest the median   •   Synthetic macOS screens",
           13, muted, anchor="end")
    return c


def render_chart(data, tmp):
    svg = tmp / "chart.svg"
    png = svg.with_suffix(".png")
    chart(data).save(svg)
    commands = []
    if CHROME.exists():
        commands.append([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars",
                         "--no-first-run", "--disable-background-networking", "--force-device-scale-factor=1",
                         f"--user-data-dir={tmp / 'chrome'}", "--window-size=2400,1400",
                         f"--screenshot={png}", svg.as_uri()])
    if shutil.which("rsvg-convert"):
        commands.append(["rsvg-convert", "-o", png, svg])
    for command in commands:
        try:
            subprocess.run(command, check=True, capture_output=True, timeout=30)
            if dimensions(png) == (2400, 1400):
                break
        except (OSError, subprocess.SubprocessError, ValueError) as error:
            print(f"Chart renderer {command[0]} failed ({type(error).__name__}). Trying fallback.",
                  file=sys.stderr)
    else:
        subprocess.run([native_renderer(tmp), svg], check=True)
    if dimensions(png) != (2400, 1400):
        raise ValueError("Unexpected chart dimensions")
    CHART.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(png, CHART)
    print(f"Saved {CHART}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=3, help="measured runs per scenario and mode (default 3)")
    parser.add_argument("--warmup", action="store_true", help="discard one initial run per scenario and mode")
    parser.add_argument("--keep-images", type=Path, metavar="DIR", help="copy the five input PNGs to DIR")
    parser.add_argument("--from-json", nargs="?", type=Path, const=RESULTS, metavar="FILE",
                        help="only render the chart from saved results (default benchmarks/m4_ane_benchmark.json)")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    with tempfile.TemporaryDirectory(prefix="noca-bench-") as directory:
        tmp = Path(directory).resolve()
        if args.from_json:
            data = json.loads(args.from_json.read_text(encoding="utf-8"))
        else:
            if not BINARY.is_file():
                parser.error("Build the CLI first with swift build -c release")
            fixtures(tmp, args.keep_images)
            data = benchmark(tmp, args.runs, args.warmup)
            RESULTS.parent.mkdir(parents=True, exist_ok=True)
            RESULTS.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            print(f"Saved {RESULTS}")
        render_chart(data, tmp)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as exc:
        sys.exit(f"Benchmark failed: {exc}")
