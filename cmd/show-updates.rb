# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "json"
require "utils/curl"

module Homebrew
  module Cmd
    class ShowUpdates < AbstractCommand
      # The field that holds the name of a formula or cask, and how to call
      # several of them.
      TYPES = T.let({
        "formula" => { key: "name", plural: "formulae" },
        "cask"    => { key: "token", plural: "casks" },
      }.freeze, T::Hash[String, T::Hash[Symbol, String]])
      LIST_NAME = /\A(formula|cask)-(\d+)\.lst\z/
      MAX_AGE = T.let(2 * 24 * 60 * 60, Integer)
      NOTHING_NEW = 2

      cmd_args do
        usage_banner "`show-updates` [`--formula`|`--cask`] [`--fetch-only`|`--compare` [<old> <new>]]"
        description <<~EOS
          Show which formulae and casks were added, removed or changed since the
          last run: download their lists if the server has newer ones, compare
          them to the previous ones, and then delete snapshots older than two
          days. Removed packages are shown in red, new ones in green, and
          changed ones in blue, with the old and new values of what changed.

          Snapshots are kept in `~/.local/state/brew-show-updates`.

          Exits with 0 if there is something new, and with 2 if there is not.
        EOS
        switch "--formula", "--formulae",
               description: "Only show formulae."
        switch "--cask", "--casks",
               description: "Only show casks."
        switch "--fetch-only",
               description: "Only download new snapshots, if the server has newer lists."
        switch "--compare",
               description: "Only compare snapshots: <old> and <new>, or by default the two newest of each type."

        conflicts "--formula", "--cask"
        conflicts "--fetch-only", "--compare"
        named_args :file, max: 2
      end

      sig { override.void }
      def run
        named = args.named
        raise UsageError, "<old> and <new> require `--compare`." if named.any? && !args.compare?
        raise UsageError, "Give both <old> and <new>, or neither." if named.length == 1

        if named.any?
          if args.formula? || args.cask?
            raise UsageError, "<old> and <new> can't be combined with `--formula` or `--cask`."
          end

          old, new = named.map { Pathname(it) }
          types = [old, new].map { list_type(T.must(it)) }.uniq
          raise UsageError, "<old> and <new> must be snapshots of the same type." if types.length > 1

          something_new = compare(types.fetch(0), old, new)
        else
          types = if args.formula?
            ["formula"]
          elsif args.cask?
            ["cask"]
          else
            TYPES.keys
          end
          # No `any?`: every type has to run, even after one had news.
          something_new = types.map { run_type(it) }.any?
        end
        exit NOTHING_NEW unless something_new
      end

      private

      sig { params(type: String).returns(T::Boolean) }
      def run_type(type)
        if args.fetch_only?
          fetch(type)
        elsif args.compare?
          compare(type)
        else
          # Clean up only after a download that changed the list: cleaning up
          # otherwise would eventually leave nothing to compare to.
          fetch(type) && compare(type) && cleanup(type)
        end
      end

      # Not `$XDG_STATE_HOME`: `brew` doesn't pass it on to commands.
      sig { returns(Pathname) }
      def snapshot_dir
        Pathname(Dir.home)/".local/state/brew-show-updates"
      end

      # All snapshots of a type, oldest first.
      sig { params(type: String).returns(T::Array[Pathname]) }
      def lists(type)
        snapshot_dir.glob("#{type}-*.lst")
                    .select { LIST_NAME.match?(it.basename.to_s) }
                    .sort_by { timestamp(it) }
      end

      sig { params(list: Pathname).returns(MatchData) }
      def parse_name(list)
        match = LIST_NAME.match(list.basename.to_s)
        odie "Snapshot file name \"#{list}\" has wrong format!" unless match

        match
      end

      sig { params(list: Pathname).returns(String) }
      def list_type(list) = T.must(parse_name(list)[1])

      sig { params(list: Pathname).returns(Integer) }
      def timestamp(list) = Integer(parse_name(list)[2], 10)

      sig { params(type: String).returns(String) }
      def plural(type) = TYPES.fetch(type).fetch(:plural)

      sig { params(type: String).returns(T::Boolean) }
      def fetch(type)
        latest = lists(type).last
        list = snapshot_dir/"#{type}-#{Time.now.to_i}.lst"
        json = snapshot_dir/"#{type}.json.download"
        url = "https://formulae.brew.sh/api/#{type}.json"

        curl_args = ["--compressed"]
        curl_args += ["--time-cond", latest.to_s] if latest
        ohai "Downloading #{url}"
        Utils::Curl.curl_download(*curl_args, url, to: json)
        unless json.exist?
          puts "No newer #{type} list available, #{latest&.basename} is current."
          return false
        end

        key = TYPES.fetch(type).fetch(:key)
        packages = JSON.parse(json.read)
        # The list is written atomically, so no broken list can become the
        # base of the next comparison.
        list.atomic_write(packages.map { "#{it[key]}\t#{it["desc"]}\t#{it["homepage"]}\n" }.join)
        puts "#{packages.length} #{plural(type)} listed."
        true
      ensure
        FileUtils.rm_f(json) if json
      end

      sig { params(type: String, old: T.nilable(Pathname), new: T.nilable(Pathname)).returns(T::Boolean) }
      def compare(type, old = nil, new = nil)
        unless old && new
          old, new = lists(type).last(2)
          unless old && new
            puts "Not enough #{type} snapshots to compare yet."
            return false
          end
        end
        [old, new].each { odie "Snapshot \"#{it}\" not readable!" unless it.readable? }

        puts "Comparing #{plural(type)}: #{Time.at(timestamp(old))} -> #{Time.at(timestamp(new))}:"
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
          puts "#{type.capitalize} list did not change."
          return false
        end

        changes.each { |sign, line, old_line| print_change(sign, line, old_line) }
        true
      end

      # The lines of a snapshot, by formula or cask name.
      sig { params(list: Pathname).returns(T::Hash[String, String]) }
      def read_list(list)
        list.readlines(chomp: true).to_h { [it.split("\t", 2).fetch(0), it] }
      end

      # For a changed formula or cask, `old_line` is its old line: show the old and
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

      sig { params(type: String).returns(TrueClass) }
      def cleanup(type)
        oldest = Time.now - MAX_AGE
        lists(type).select { Time.at(timestamp(it)) < oldest }.each do |list|
          puts "Removing old snapshot #{list.basename}"
          list.unlink
        end
        true
      end
    end
  end
end
