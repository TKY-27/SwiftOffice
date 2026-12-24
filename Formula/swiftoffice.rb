class Swiftoffice < Formula
  # The release workflow writes the version and the checksum. This copy installs only with --HEAD.
  RELEASE_SHA256 = "0000000000000000000000000000000000000000000000000000000000000000".freeze

  desc "Read, change, calculate and convert Word, Excel and PowerPoint files"
  homepage "https://github.com/TKY-27/SwiftOffice"
  url "https://github.com/TKY-27/SwiftOffice/archive/refs/tags/1.0.0.tar.gz"
  sha256 RELEASE_SHA256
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
    prefix.install "THIRD_PARTY_NOTICES.md"
    generate_completions_from_executable(bin/"swiftoffice", "completions")
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/swiftoffice --version")
    assert_match "xlsx_recalc_10k_dag", shell_output("#{bin}/swiftoffice bench --iterations 1 --json")

    (testpath/"test.c").write <<~C
      #include <swiftoffice.h>
      #include <stdio.h>
      int main(void) {
        printf("%s\\n", swiftoffice_version());
        return 0;
      }
    C
    system ENV.cc, "test.c", "-I#{include}", "-L#{lib}", "-Wl,-rpath,#{lib}", "-lSwiftOfficeC", "-o", "test"
    assert_match version.to_s, shell_output("./test")
  end
end
