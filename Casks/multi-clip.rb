cask "multi-clip" do
  version "1.0.0"
  # Pin to dist/MultiClip-1.0.0.dmg.sha256 after publishing the v1.0.0 release.
  sha256 :no_check

  url "https://github.com/michaelbrewer/multi-clip/releases/download/v#{version}/MultiClip-#{version}.dmg"
  name "MultiClip"
  desc "Native clipboard manager and CLI with plain-text default and PII masking"
  homepage "https://github.com/michaelbrewer/multi-clip"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "MultiClip.app"
  binary "#{appdir}/MultiClip.app/Contents/MacOS/mclip"

  uninstall quit: "io.github.michaelbrewer.multi-clip"

  zap trash: [
    "~/Library/Application Support/MultiClip",
    "~/Library/Preferences/io.github.michaelbrewer.multi-clip.plist",
  ]

  caveats <<~EOS
    Ad-hoc signed releases are quarantined by macOS Gatekeeper. Clear the
    quarantine flag before opening the app:
      xattr -dr com.apple.quarantine #{appdir}/MultiClip.app

    On macOS 15.4+, grant MultiClip "Always Allow" for pasteboard access once
    in System Settings → Privacy & Security so background monitoring runs
    without prompts. No Accessibility permissions are required.

    Toggle the menu bar popover anywhere with ⌥⇧V, or use the `mclip` CLI.
    Your copied images folder (~/Pictures/MultiClip) is kept on uninstall.
  EOS
end
