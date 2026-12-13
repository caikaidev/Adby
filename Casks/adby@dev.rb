cask "adby@dev" do
  version "0.0.1-dev.1"
  sha256 "7ddd58278971e264c80cac22c44a6705f45245d111df6eb9efad9514ee6d4611"

  url "https://github.com/caikaidev/Adby/releases/download/v#{version}/adby-#{version}-macos-arm64.zip"
  name "Adby"
  desc "Android development workbench with device mirroring, Logcat and agent sessions"
  homepage "https://github.com/caikaidev/Adby"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Adby.app"
  binary "#{appdir}/Adby.app/Contents/MacOS/Adby", target: "adby"

  caveats do
    <<~EOS
      For device access, use an existing Android SDK or install adb:
        brew install --cask android-platform-tools
    EOS
  end
end
