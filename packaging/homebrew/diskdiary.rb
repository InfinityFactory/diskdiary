# Homebrew formula for diskdiary. gui/make-release.sh sets url and sha256 to
# the release's source tarball; copy the file to the tap repository
# (InfinityFactory/homebrew-tap, file Formula/diskdiary.rb). See
# docs/releasing.md.
class Diskdiary < Formula
  desc "Versioned backups of folders, disks and iPhones as plain dated folders"
  homepage "https://github.com/InfinityFactory/diskdiary"
  url "https://github.com/InfinityFactory/diskdiary/releases/download/v1.3.6/diskdiary-1.3.6-source.tar.gz"
  sha256 "1bc39569974f42e54e228f7f11537823775e5b4fccc2f092579b0b676702e6de"
  license "GPL-3.0-only"
  head "https://github.com/InfinityFactory/diskdiary.git", branch: "main"

  # diskdiary is a Swift program; it is built here with the Command Line
  # Tools (or Xcode) and needs macOS 26, like the app.
  depends_on macos: :tahoe
  depends_on "rsync"

  def install
    cd "gui" do
      system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "diskdiary-cli"
      bin_path = Utils.safe_popen_read("swift", "build", "-c", "release", "--show-bin-path").chomp
      bin.install "#{bin_path}/diskdiary-cli" => "diskdiary"
      rm_r ".build"
    end
    # The sources of the menu-bar app stay in share/diskdiary, so that
    # `diskdiary-app` can build it on this Mac. Note what this trusts: the
    # sha256 above vouches for the tarball only when brew downloads it.
    # Later, `diskdiary-app` builds whatever is in share/diskdiary then, and
    # signs it with your personal certificate; the Homebrew prefix belongs
    # to your user, so any program running as you could have changed those
    # sources first (as it could change other programs you run). Your
    # keychain asks before codesign may use the key: only allow it when you
    # started diskdiary-app yourself.
    pkgshare.install "gui", "install.sh"
    (bin/"diskdiary-app").write <<~SH
      #!/bin/zsh
      # Build the DiskDiary menu-bar app on this Mac and install it in /Applications.
      exec /bin/zsh "#{opt_pkgshare}/install.sh" --source "#{opt_pkgshare}" "$@"
    SH
  end

  def caveats
    <<~EOS
      To install the menu-bar app, run:
        diskdiary-app
      It is built and signed on this Mac, so macOS does not block it.
      Run it again after `brew upgrade diskdiary`.

      To get started with the command line tool, see:
        #{homepage}#quick-start
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/diskdiary --version")
    (testpath/"config").write <<~INI
      [job demo]
      source = #{testpath}/src
      dest = #{testpath}/dst
    INI
    (testpath/"src").mkpath
    assert_match "config OK", shell_output("#{bin}/diskdiary --config #{testpath}/config check 2>&1")
  end
end
