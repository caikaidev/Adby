class AdbyDev < Formula
  desc "Android development workbench with device mirroring, Logcat and agent sessions"
  homepage "https://github.com/caikaidev/Adby"
  license "MIT"
  head "https://github.com/caikaidev/Adby.git", branch: "codex/adby-2-workbench"

  depends_on :macos
  on_macos do
    depends_on macos: :sonoma
  end

  # SwiftPM fetches the dependencies pinned in Package.resolved.
  allow_network_access! :build

  def install
    ENV["HOME"] = buildpath/".brew-home"
    mkdir_p ENV.fetch("HOME")
    system "/bin/bash", "package.sh", "2.0.0", buildpath/"dist"
    libexec.install "dist/Adby.app"
    bin.install_symlink libexec/"Adby.app/Contents/MacOS/Adby" => "adby"
  end

  def caveats
    <<~EOS
      Launch with: open "#{opt_libexec}/Adby.app"
      For device access, use an existing Android SDK or install adb:
        brew install --cask android-platform-tools
      Quit Adby and uninstall adby-dev before switching to the release cask.
    EOS
  end

  test do
    assert_match "adby drive protocol", shell_output("#{bin}/adby --version")
    system "/usr/bin/codesign", "--verify", "--deep", "--strict", libexec/"Adby.app"
    assert_predicate libexec/"Adby.app/Contents/Resources/Adby_Adby.bundle/scrcpy/scrcpy-server", :file?
  end
end
