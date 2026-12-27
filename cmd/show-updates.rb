# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "json"
require "utils/curl"

module Homebrew
  module Cmd
    class ShowUpdates < AbstractCommand
      URL = "https://formulae.brew.sh/api/formula.json"
      LIST_NAME = /\Aformula-(\d+)\.lst\z/
      MAX_AGE = T.let(2 * 24 * 60 * 60, Integer)
      NOTHING_NEW = 2

      cmd_args do
        usage_banner "`show-updates` [`--fetch-only`|`--compare` [<old> <new>]]"
        description <<~EOS
          Show which formulae were added, removed or changed since the last
          run: download the formula list if the server has a newer one, compare
          it to the previous one, and then delete snapshots older than two days.
          Removed formulae are shown in red, new ones in green, and changed
          ones in blue, with the old and new values of what changed.

          Snapshots are kept in `~/.local/state/brew-show-updates`.

          Exits with 0 if there is something new, and with 2 if there is not.
        EOS
        switch "--fetch-only",
               description: "Only download a new snapshot, if the server has a newer formula list."
        switch "--compare",
               description: "Only compare two snapshots: <old> and <new>, or by default the two newest."

        conflicts "--fetch-only", "--compare"
        named_args :file, max: 2
      end

      sig { override.void }
      def run
        named = args.named
        raise UsageError, "<old> and <new> require `--compare`." if named.any? && !args.compare?
        raise UsageError, "Give both <old> and <new>, or neither." if named.length == 1

        something_new = if args.fetch_only?
          fetch
        elsif args.compare?
          compare(*named.map { Pathname(it) })
        else
          # Clean up only after a download that changed the list: cleaning up
          # otherwise would eventually leave nothing to compare to.
          fetch && compare && cleanup
        end
        exit NOTHING_NEW unless something_new
      end

      private

      # Not `$XDG_STATE_HOME`: `brew` doesn't pass it on to commands.
      sig { returns(Pathname) }
      def snapshot_dir
        Pathname(Dir.home)/".local/state/brew-show-updates"
      end

      # All snapshots, oldest first.
      sig { returns(T::Array[Pathname]) }
      def lists
        snapshot_dir.glob("formula-*.lst")
                    .select { LIST_NAME.match?(it.basename.to_s) }
                    .sort_by { timestamp(it) }
      end

      sig { params(list: Pathname).returns(Integer) }
      def timestamp(list)
        match = LIST_NAME.match(list.basename.to_s)
        odie "Snapshot file name \"#{list}\" has wrong format!" unless match

        Integer(match[1], 10)
      end

      sig { returns(T::Boolean) }
      def fetch
        latest = lists.last
        list = snapshot_dir/"formula-#{Time.now.to_i}.lst"
        json = snapshot_dir/"formula.json.download"

        curl_args = ["--compressed"]
        curl_args += ["--time-cond", latest.to_s] if latest
        ohai "Downloading #{URL}"
        Utils::Curl.curl_download(*curl_args, URL, to: json)
        unless json.exist?
          puts "No newer formula list available, #{latest&.basename} is current."
          return false
        end

        formulae = JSON.parse(json.read)
        # The list is written atomically, so no broken list can become the
        # base of the next comparison.
        list.atomic_write(formulae.map { "#{it["name"]}\t#{it["desc"]}\t#{it["homepage"]}\n" }.join)
        puts "#{formulae.length} formulae listed."
        true
      ensure
        FileUtils.rm_f(json) if json
      end

      sig { params(old: T.nilable(Pathname), new: T.nilable(Pathname)).returns(T::Boolean) }
      def compare(old = nil, new = nil)
        unless old && new
          old, new = lists.last(2)
          unless old && new
            puts "Not enough snapshots to compare yet."
            return false
          end
        end
        [old, new].each { odie "Snapshot \"#{it}\" not readable!" unless it.readable? }

        puts "Comparing: #{Time.at(timestamp(old))} -> #{Time.at(timestamp(new))}:"
        before = read_list(old)
        after = read_list(new)
        changes = (before.keys | after.keys).sort.filter_map do |name|
          old_line = before[name]
          new_line = after[name]
          if old_line.nil?
            ["+", new_line, nil]
          elsif new_line.nil?
            ["-", old_line, nil]
          elsif old_line != new_line
            ["~", new_line, old_line]
          end
        end
        if changes.empty?
          puts "Formula list did not change."
          return false
        end

        changes.each { |sign, line, old_line| print_change(sign, line, old_line) }
        true
      end

      # The lines of a snapshot, by formula name.
      sig { params(list: Pathname).returns(T::Hash[String, String]) }
      def read_list(list)
        list.readlines(chomp: true).to_h { [it.split("\t", 2).fetch(0), it] }
      end

      # For a changed formula, `old_line` is its old line: show the old and
      # the new value of every field that changed.
      sig { params(sign: String, line: String, old_line: T.nilable(String)).void }
      def print_change(sign, line, old_line)
        name, desc, homepage = line.split("\t", 3)
        _, old_desc, old_homepage = old_line&.split("\t", 3)
        color = case sign
        when "-" then Tty.red
        when "+" then Tty.green
        else Tty.blue
        end

        desc = "#{old_desc} → #{desc}" if old_line && old_desc != desc
        homepages = if old_line && old_homepage != homepage
          "#{link(old_homepage)} → #{link(homepage)}"
        elsif homepage.present?
          link(homepage)
        end
        puts "#{sign} #{color}#{name}#{Tty.reset}: #{desc}#{" #{homepages}" if homepages}"
      end

      sig { params(url: T.nilable(String)).returns(String) }
      def link(url)
        if url.blank?
          "<none>"
        elsif Tty.color?
          "<\e]8;;#{url}\e\\#{url}\e]8;;\e\\>"
        else
          "<#{url}>"
        end
      end

      sig { returns(TrueClass) }
      def cleanup
        oldest = Time.now - MAX_AGE
        lists.select { Time.at(timestamp(it)) < oldest }.each do |list|
          puts "Removing old snapshot #{list.basename}"
          list.unlink
        end
        true
      end
    end
  end
end
