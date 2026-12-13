class Swiftoffice < Formula
  desc "Zero-dependency Swift 6 SDK and CLI for Word, Excel, PowerPoint, and ODF files"
  homepage "https://github.com/TKY-27/SwiftOffice"
  url "https://github.com/TKY-27/SwiftOffice/archive/refs/tags/v1.0.0.tar.gz"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"
  license "MIT"
  head "https://github.com/TKY-27/SwiftOffice.git", branch: "main"

  depends_on xcode: ["16.0", :build]
  uses_from_macos "swift" => :build
  uses_from_macos "zlib"

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release"
    bin.install ".build/release/swiftoffice"
    lib.install ".build/release/#{shared_library("SwiftOfficeC")}"
    include.install "Sources/SwiftOfficeC/include/swiftoffice.h"
    (bash_completion/"swiftoffice").write Utils.safe_popen_read(bin/"swiftoffice", "completions", "bash")
    (zsh_completion/"_swiftoffice").write Utils.safe_popen_read(bin/"swiftoffice", "completions", "zsh")
    (fish_completion/"swiftoffice.fish").write Utils.safe_popen_read(bin/"swiftoffice", "completions", "fish")
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/swiftoffice --version")
    assert_match "docx", shell_output("#{bin}/swiftoffice bench --json")
  end
end
