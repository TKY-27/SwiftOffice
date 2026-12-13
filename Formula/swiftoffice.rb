class Swiftoffice < Formula
  desc "Zero-dependency Swift 6 SDK and CLI for Word, Excel, and PowerPoint files"
  homepage "https://github.com/TKY-27/SwiftOffice"
  url "https://github.com/TKY-27/SwiftOffice/archive/refs/tags/v1.0.0.tar.gz"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"
  license "MIT"
  head "https://github.com/TKY-27/SwiftOffice.git", branch: "main"

  depends_on xcode: ["16.0", :build]
  uses_from_macos "zlib"

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "swiftoffice"
    bin.install ".build/release/swiftoffice"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/swiftoffice --version")
    assert_match "docx", shell_output("#{bin}/swiftoffice bench --json")
  end
end
