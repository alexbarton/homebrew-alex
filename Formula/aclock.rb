class Aclock < Formula
  desc "Analog clock for the terminal"
  homepage "https://github.com/tenox7/aclock"
  url "https://raw.githubusercontent.com/tenox7/aclock/master/sources/aclock-unix-curses.c"
  version "2.3"
  sha256 "2b098996409c4740f492fb8fd5a63cb5e3e15283c2f7e3f06c75d6a9ad916669"

  def install
    system ENV.cc, "aclock-unix-curses.c", "-o", "aclock", "-lcurses", "-lm"
    bin.install "aclock"
  end

  test do
    # aclock is an interactive curses program without any command line
    # options, so just make sure that it got installed.
    assert_predicate bin/"aclock", :executable?
  end
end
