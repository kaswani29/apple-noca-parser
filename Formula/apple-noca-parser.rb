class AppleNocaParser < Formula
  desc "Parse macOS screenshots with Apple Vision via CLI, MCP, or NOCA HTTP"
  homepage "https://github.com/kaswani29/apple-noca-parser"
  url "https://github.com/kaswani29/apple-noca-parser/archive/refs/tags/v0.2.0.tar.gz"
  # sha256 "TODO: replace with the v0.2.0 archive digest after tagging"
  license "Apache-2.0"
  head "https://github.com/kaswani29/apple-noca-parser.git", branch: "main"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  def install
    ENV["SDKROOT"] = Utils.safe_popen_read("xcrun", "--sdk", "macosx", "--show-sdk-path").strip
    system "swift", "build", "-c", "release", "--disable-sandbox"
    bin.install ".build/release/apple-noca-parser"
  end

  service do
    run [opt_bin/"apple-noca-parser", "--host", "127.0.0.1", "--port", "8095"]
    keep_alive true
    log_path var/"log/apple-noca-parser.log"
    error_log_path var/"log/apple-noca-parser.log"
  end

  test do
    assert_equal "apple-noca-parser 0.2.0", shell_output("#{bin}/apple-noca-parser --version").strip
    assert_match "Usage:", shell_output("#{bin}/apple-noca-parser --help")
    request = { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-11-25" } }
    reply = JSON.parse(pipe_output("#{bin}/apple-noca-parser mcp", "#{request.to_json}\n", 0))
    assert_equal "2025-11-25", reply.dig("result", "protocolVersion")
  end
end
