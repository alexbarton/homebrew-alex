class AsipStatus < Formula
  desc "Query the status of AFP (Apple Filing Protocol) servers"
  homepage "https://netatalk.io/manual/en/asip-status.1"
  url "https://raw.githubusercontent.com/Netatalk/netatalk/refs/tags/netatalk-4-3-2/contrib/bin_utils/asip-status.pl"
  version "4.3.2"
  sha256 "c4ab5f6d94f93f672764247b4ce849b1c75531c82120f7621e66269d1d85d490"

  def install
    inreplace "asip-status.pl",
      "@PERL@", "/usr/bin/perl"
    inreplace "asip-status.pl",
      "@netatalk_version@", version.to_s
    bin.install "asip-status.pl"
  end

  test do
    # "--version" exits with status 255.
    assert_match "Netatalk #{version}", shell_output("#{bin}/asip-status.pl --version", 255)
  end
end
