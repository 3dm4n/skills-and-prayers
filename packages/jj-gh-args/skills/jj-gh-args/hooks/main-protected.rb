#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares the main checkout's protected files across the disk, @ and a target commit, so jj
# never writes one of them there. Used by jj-gh-args.rb; also a CLI.
# Usage: main-protected.rb check-at ROOT | check-new ROOT HEX  (exit 0 match, 1 mismatch, 2 error)

require "digest"

module MainProtected
  class Error < StandardError; end

  class Mismatch < StandardError
    attr_reader :paths

    def initialize(message, paths = [])
      super(message)
      @paths = paths
    end
  end

  # The names Claude Code's sandbox write-protects in a project; list them with `ls -la` from a
  # sandboxed Bash, where a missing one shows as a /dev/null placeholder. Keep the two in step.
  PROTECTED = %w[
    .mcp.json .gitmodules .gitconfig .bashrc .bash_profile .profile .zshrc .zprofile .ripgreprc .idea .vscode
    .claude/settings.json .claude/settings.local.json .claude/hooks .claude/skills .claude/agents
    .claude/commands .claude/output-styles .claude/workflows .claude/routines .claude/launch.json
    .claude/loop.md .claude/scheduled_tasks.json
  ].freeze
  INTERNALS = %w[.git .jj].freeze
  HEX = /\A[0-9a-f]{40}\z/
  COMMIT_ID = /\Acommit_id\(([0-9a-f]{40})\)\z/
  RESOLVE_TEMPLATE = 'commit_id ++ " " ++ if(conflict, "c", "-") ++ "\n"'

  Commit = Struct.new(:id, :conflict)

  module_function

  def blob_id(bytes)
    Digest::SHA1.hexdigest("blob #{bytes.bytesize}\0#{bytes}")
  end

  # True when path equals, contains or sits inside a protected path or the repo internals.
  def touches_protected?(path, root)
    (PROTECTED + INTERNALS).any? do |rel|
      full = File.join(root, rel)
      path == full || path.start_with?("#{full}/") || full.start_with?("#{path}/")
    end
  end

  # A protected path tracked in the tree that differs on disk, or is missing or a placeholder there.
  def disk_mismatches(root, tree)
    tree.filter_map do |path, (mode, blob)|
      full = File.join(root, path)
      st = begin
        File.lstat(full)
      rescue SystemCallError
        next path
      end
      same = case mode
             when "120000" then st.symlink? && blob_id(File.readlink(full)) == blob
             when "100644", "100755"
               st.file? && st.mode.anybits?(0o100) == (mode == "100755") && blob_id(File.binread(full)) == blob
             else false
             end
      same ? nil : path
    end
  end

  def tree_mismatches(a, b)
    (a.keys | b.keys).reject { |k| a[k] == b[k] }.sort
  end

  EMPTY_BLOB = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
  PLACEHOLDER_HINT = " An empty file in @ is likely a sandbox placeholder that jj recorded: see \"jj and the " \
                     "sandbox's placeholder files\" in AGENTS.md."

  def placeholder_hint(paths, tree)
    paths.any? { |p| tree.dig(p, 1) == EMPTY_BLOB } ? PLACEHOLDER_HINT : ""
  end

  class Runner
    def initialize(root, budget: 4.0)
      @root = root
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + budget
    end

    def run(*argv)
      left = @deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Error, "out of time before #{argv.first}" if left <= 0

      reader, writer = IO.pipe
      pid = Process.spawn(*argv, chdir: @root, in: File::NULL, out: writer, err: File::NULL, pgroup: true)
      writer.close
      out = nil
      thread = Thread.new { out = reader.read }
      unless thread.join(left)
        Process.kill("KILL", -pid)
        Process.wait(pid)
        raise Error, "#{argv.first} timed out"
      end
      _, status = Process.wait2(pid)
      raise Error, "#{argv.first} #{argv[-1]} failed (exit #{status.exitstatus})" unless status.success?

      out
    rescue SystemCallError => e
      raise Error, "#{argv.first}: #{e.message}"
    ensure
      reader&.close
    end

    def resolve(revset)
      lines = run("jj", "--ignore-working-copy", "--no-pager", "--color=never", "-R", @root, "log", "--no-graph",
                  "--revisions=#{revset}", "-T", RESOLVE_TEMPLATE).split("\n").reject(&:empty?)
      raise Error, "#{revset} resolves to #{lines.length} commits, not one" unless lines.length == 1

      id, flag = lines.first.split(" ", 2)
      raise Error, "#{revset} resolved to #{lines.first.inspect}" unless HEX.match?(id) && %w[c -].include?(flag)

      Commit.new(id, flag == "c")
    end

    def tree(commit)
      out = run("git", "-C", @root, "--no-optional-locks", "ls-tree", "-r", "-z", "--full-tree", "--end-of-options",
                commit.id, "--", *PROTECTED)
      out.split("\0").to_h do |entry|
        meta, path = entry.split("\t", 2)
        mode, _type, blob = meta.split(" ")
        [path, [mode, blob]]
      end
    end
  end

  def unconflicted!(commit, what)
    raise Mismatch, "#{what} (#{commit.id[0, 12]}) has a conflict; jj would write conflict markers." if commit.conflict

    commit
  end

  # Check (a): the protected files on disk match @, so nothing is waiting to be written.
  def check_at(root, runner)
    at = unconflicted!(runner.resolve("@"), "@ in the main checkout")
    tree = runner.tree(at)
    bad = disk_mismatches(root, tree)
    return at if bad.empty?

    raise Mismatch.new("Protected files on disk differ from @ in the main checkout: #{bad.join(", ")}. If the " \
                       "user changed them, the user runs `! jj -R #{root} status` once." \
                       "#{placeholder_hint(bad, tree)}", bad)
  end

  # Check (b): the target has the same protected files as base (@ for new, @- for rebase -r @).
  def check_target(runner, base_revset, hex)
    base = unconflicted!(runner.resolve(base_revset), base_revset)
    target = unconflicted!(runner.resolve("commit_id(#{hex})"), "commit_id(#{hex})")
    raise Error, "commit_id(#{hex}) resolved to #{target.id}" unless target.id == hex

    base_tree = runner.tree(base)
    bad = tree_mismatches(base_tree, runner.tree(target))
    return if bad.empty?

    raise Mismatch.new("#{hex[0, 12]} changes protected files: #{bad.join(", ")}.#{placeholder_hint(bad, base_tree)}",
                       bad)
  end

  def cli(argv)
    cmd, root, hex = argv
    root = File.realpath(root.to_s)
    runner = Runner.new(root)
    case cmd
    when "check-at" then check_at(root, runner)
    when "check-new"
      raise Error, "check-new needs a 40-hex commit id" unless HEX.match?(hex.to_s)

      check_at(root, runner)
      check_target(runner, "@", hex)
    else raise Error, "usage: main-protected.rb check-at ROOT | check-new ROOT HEX"
    end
    0
  rescue Mismatch => e
    puts e.message
    1
  rescue Error, SystemCallError => e
    puts "main-protected: #{e.message}"
    2
  end
end

exit MainProtected.cli(ARGV) if $PROGRAM_NAME == __FILE__
