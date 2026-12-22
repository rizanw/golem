# Template for Formula/golem.rb in rizanw/homebrew-tap.
# The release workflow's `formula` job fills in the version and SHA-256
# below and pushes the result.
class Golem < Formula
  desc "Keep an Apple Silicon Mac awake as an always-on home server"
  homepage "https://github.com/rizanw/golem"
  url "https://github.com/rizanw/golem/releases/download/v@VERSION@/golem-@VERSION@-arm64.tar.gz"
  sha256 "@SHA256@"
  license "Apache-2.0"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  # The tarball is the signed dist/ of a Release: golem, golemd, GolemAgent.app and the
  # launchd plists. `golem install` copies them from its own directory, so they stay together.
  def install
    libexec.install Dir["*"]
    bin.install_symlink libexec/"golem"
  end

  def caveats
    <<~EOS
      Golem is not running yet. Start it with:
        sudo #{HOMEBREW_PREFIX}/bin/golem install

      Then allow Input Monitoring once: open System Settings > Privacy & Security >
      Input Monitoring and turn on GolemAgent. Sit at the Mac or connect with
      Screen Sharing for this.

      After `brew upgrade golem`, run the install command again to start the new version.

      Before removing Golem, stop it and restore your Mac's settings:
        sudo golem uninstall
        brew uninstall golem
    EOS
  end

  # No test that runs the programs: running them must not change the keg.
end
