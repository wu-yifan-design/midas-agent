cask "midas" do
  version "0.1.0"
  sha256 "7618a7e57ce028fd3ab4af52cb5b29fd6ffd08f8b4b2056c3351e4f4a68c2260"

  url "https://github.com/wu-yifan-design/midas-agent/releases/download/v#{version}/Midas-#{version}.dmg"
  name "Midas"
  desc "Window agent that carries out spoken commands in the window you point at"
  homepage "https://github.com/wu-yifan-design/midas-agent"

  depends_on macos: :sonoma

  app "Midas.app"

  uninstall quit: "com.midas.prototype"

  caveats <<~EOS
    Midas is ad-hoc signed and not notarized. Homebrew leaves the download
    quarantine in place, so macOS may block the first launch. If it does, open
    System Settings → Privacy & Security and choose Open Anyway
    (macOS may ask for an administrator password), or run:
      xattr -cr "#{appdir}/Midas.app"
  EOS
end
