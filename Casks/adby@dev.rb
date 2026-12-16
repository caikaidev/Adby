cask "adby@dev" do
  version "0.0.1-dev.2"
  sha256 "ff4c5be73d1ec2c26d8196a184631a580ed610c138fcbc98ecaf6a79dd0ad983"

  url "https://github.com/caikaidev/Adby/releases/download/v#{version}/adby-#{version}-macos-universal.zip"
  name "Adby"
  desc "Android development workbench with device mirroring, Logcat and agent sessions"
  homepage "https://github.com/caikaidev/Adby"

  depends_on macos: :sonoma

  app "Adby.app"
  binary "#{appdir}/Adby.app/Contents/MacOS/Adby", target: "adby"

  caveats do
    <<~EOS
      This preview is ad-hoc signed and not notarized.
      For device access, use an existing Android SDK or install adb:
        brew install --cask android-platform-tools
    EOS
  end
end
