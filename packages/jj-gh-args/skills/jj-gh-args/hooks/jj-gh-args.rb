#!/usr/bin/env ruby
# frozen_string_literal: true

# PreToolUse(Bash): jj, gh, and the `claude agents` and scripts the config names run outside the
# sandbox, so the hook checks how each is called; jj and gh also need allowlisted subcommands.
# Denies by printing JSON; the test file is the spec. Usage: jj-gh-args.rb CONFIG < payload

require "json"
require_relative "main-protected"

module JjGhArgs
  class Deny < StandardError; end
  class ParseError < StandardError; end
  class ConfigError < StandardError; end

  Config = Struct.new(:name, :workspace_hint, :workspaces_dir, :claude_agents, :scripts_dir, :scripts_names,
                      :scripts_checkout_flag, :scripts_checkout_dirs, :scripts_permission_mode_flag,
                      :scripts_permission_modes, keyword_init: true)
  Config::DEFAULT = Config.new(name: nil, workspace_hint: "tmp/", workspaces_dir: nil, claude_agents: false,
                               scripts_dir: nil, scripts_names: [].freeze, scripts_checkout_flag: [].freeze,
                               scripts_checkout_dirs: [].freeze, scripts_permission_mode_flag: [].freeze,
                               scripts_permission_modes: [].freeze).freeze

  Word = Struct.new(:text, :expand, :glob, :brace, :tilde, :substs, :quoted, keyword_init: true) do
    def plain?
      !expand && !glob && !brace && substs.empty?
    end
  end
  Subst = Struct.new(:segments, :dquoted, :procsubst, keyword_init: true)
  Op = Struct.new(:op, :heredoc, keyword_init: true)
  Heredoc = Struct.new(:quoted, :strip, :delim, :body, keyword_init: true)
  Redir = Struct.new(:op, :target, :heredoc, keyword_init: true)
  Segment = Struct.new(:words, :redirs, keyword_init: true)

  CONTROL = ["\n", ";", ";;", "&", "&&", "||", "|", "|&", "(", ")"].freeze
  OPERATORS = ["&&", "||", ";;", "|&", "&>>", "&>", "<<<", "<<-", "<<", "<>", "<&", ">&", ">>", ">|",
               ";", "&", "|", "(", ")", "<", ">"].freeze
  REDIRECTS = ["&>>", "&>", "<<<", "<<-", "<<", "<>", "<&", ">&", ">>", ">|", "<", ">"].freeze
  KEYWORDS = %w[{ } ! if then else elif fi do done while until coproc esac].freeze
  # Shell state these set lasts for the rest of the command, including a later jj or gh.
  SESSION_STATE = %w[function alias export declare typeset local readonly set source . unset shopt enable hash
                     trap read mapfile readarray getopts for select].freeze
  BASE_TOOLS = %w[jj gh].freeze
  ASSIGNMENT = /\A[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?=/

  # --- shell lexer ---------------------------------------------------------------

  class Lexer
    def initialize(src, tools: BASE_TOOLS)
      @s = src
      @i = 0
      @tools = tools
    end

    # Returns [items, index]; stops at an unmatched ")" when nested.
    def lex(nested: false)
      items = []
      pending = []
      depth = 0
      loop do
        c = @s[@i]
        if c.nil?
          raise ParseError, "unclosed substitution" if nested

          break
        end
        if c == " " || c == "\t"
          @i += 1
        elsif c == "\\" && @s[@i + 1] == "\n"
          @i += 2
        elsif c == "#"
          @i += 1 while @s[@i] && @s[@i] != "\n"
        elsif c == "\n"
          @i += 1
          items << Op.new(op: "\n")
          pending.each { |h| read_heredoc(h) }
          pending.clear
        elsif c == ")" && nested && depth.zero?
          raise ParseError, "heredoc inside a substitution must end before its )" unless pending.empty?

          @i += 1
          return items
        elsif c == "(" && @s[@i + 1] == "("
          start = @i
          @i = skip_balanced(@i, "(", ")")
          arithmetic_only!(@s[start...@i])
          items << Word.new(text: "((", expand: true, glob: false, brace: false, tilde: false, substs: [],
                            quoted: false)
        elsif (c == "<" || c == ">") && @s[@i + 1] == "("
          @i += 2
          inner = Lexer.new(@s, tools: @tools)
          inner.instance_variable_set(:@i, @i)
          segs = Segmenter.split(inner.lex(nested: true))
          @i = inner.instance_variable_get(:@i)
          items << Word.new(text: "", expand: false, glob: false, brace: false, tilde: false,
                            substs: [Subst.new(segments: segs, dquoted: false, procsubst: true)], quoted: false)
        elsif (op = operator_at)
          @i += op.length
          depth += 1 if op == "("
          depth -= 1 if op == ")" && depth.positive?
          o = Op.new(op: op)
          if op == "<<" || op == "<<-"
            o.heredoc = Heredoc.new(strip: op == "<<-")
            pending << o.heredoc
          end
          items << o
          if o.heredoc
            skip_blanks
            w = read_word
            raise ParseError, "heredoc without delimiter" unless w
            raise ParseError, "expansion in a heredoc delimiter" if w.expand || !w.substs.empty?

            o.heredoc.delim = w.text
            o.heredoc.quoted = w.quoted
            items << w
          end
        else
          w = read_word
          if w.nil?
            @i += 1
            next
          end
          if @s[@i] && "<>".include?(@s[@i]) && w.text.match?(/\A\d+\z/) && !w.quoted
            next
          end

          items << w
        end
      end
      raise ParseError, "unterminated heredoc" unless pending.empty? || pending.all?(&:body)

      [items, @i]
    end

    def lex_top
      items, = lex
      items
    end

    private

    def skip_blanks
      @i += 1 while @s[@i] == " " || @s[@i] == "\t"
    end

    def operator_at
      OPERATORS.find { |op| @s[@i, op.length] == op }
    end

    def read_heredoc(h)
      body = +""
      loop do
        raise ParseError, "unterminated heredoc" if @i >= @s.length

        nl = @s.index("\n", @i) || @s.length
        line = @s[@i...nl]
        @i = nl + 1
        check = h.strip ? line.sub(/\A\t+/, "") : line
        break if check == h.delim

        body << line << "\n"
      end
      h.body = body
    end

    WORD_END = " \t\n;&|()<>"

    def read_word
      w = Word.new(text: +"", expand: false, glob: false, brace: false, tilde: false, substs: [], quoted: false)
      start = @i
      while (c = @s[@i])
        break if WORD_END.include?(c)

        case c
        when "\\"
          nxt = @s[@i + 1]
          raise ParseError, "trailing backslash" if nxt.nil?

          @i += 2
          w.quoted = true
          w.text << nxt unless nxt == "\n"
        when "'"
          close = @s.index("'", @i + 1) or raise ParseError, "unclosed quote"
          w.text << @s[(@i + 1)...close]
          w.quoted = true
          @i = close + 1
        when '"'
          @i += 1
          w.quoted = true
          read_dquoted(w)
        when "$"
          read_dollar(w, false)
        when "`"
          read_backtick(w, false)
        else
          w.glob = true if "*?[".include?(c)
          w.brace = true if c == "{" && brace_expansion_at?
          w.tilde = true if c == "~" && @i == start
          w.text << c
          @i += 1
        end
      end
      return nil if @i == start
      # @(...), +(...) and !(...) are extglob patterns, a syntax error without extglob.
      raise ParseError, "extglob pattern" if @s[@i] == "(" && !w.quoted && w.text.end_with?("@", "+", "!", "?", "*")

      w
    end

    # Only {a,b} and {1..3} expand; gh's {owner} placeholders do not.
    def brace_expansion_at?
      rest = @s[@i..]
      stop = rest.index(/[ \t\r\n;&|()<>]/) || rest.length
      inner = rest[0...stop]
      inner.include?("}") && inner.match?(/,|\.\./)
    end

    def read_dquoted(w)
      loop do
        c = @s[@i] or raise ParseError, "unclosed quote"
        case c
        when '"'
          @i += 1
          return
        when "\\"
          nxt = @s[@i + 1]
          if nxt && "$`\"\\\n".include?(nxt)
            w.text << nxt unless nxt == "\n"
            @i += 2
          else
            w.text << c
            @i += 1
          end
        when "$"
          read_dollar(w, true)
        when "`"
          read_backtick(w, true)
        else
          w.text << c
          @i += 1
        end
      end
    end

    def read_dollar(w, dquoted)
      nxt = @s[@i + 1]
      if nxt == "'" && !dquoted
        @i += 2
        w.quoted = true
        w.text << read_ansi_c
      elsif nxt == '"' && !dquoted
        @i += 2
        w.quoted = true
        read_dquoted(w)
      elsif nxt == "(" && @s[@i + 2] == "("
        w.expand = true
        start = @i + 1
        @i = skip_balanced(start, "(", ")")
        arithmetic_only!(@s[start...@i])
      elsif nxt == "("
        inner = Lexer.new(@s, tools: @tools)
        inner.instance_variable_set(:@i, @i + 2)
        items = inner.lex(nested: true)
        @i = inner.instance_variable_get(:@i)
        w.substs << Subst.new(segments: Segmenter.split(items), dquoted: dquoted, procsubst: false)
        w.text << "\u0000"
      elsif nxt == "{"
        w.expand = true
        @i = skip_balanced(@i + 1, "{", "}")
      elsif nxt && nxt.match?(/[A-Za-z0-9_@*#?$!-]/)
        w.expand = true
        @i += 2
        @i += 1 while nxt.match?(/[A-Za-z_]/) && @s[@i]&.match?(/[A-Za-z0-9_]/)
      else
        w.text << "$"
        @i += 1
      end
    end

    # Bash re-reads a ((...)) that is not arithmetic as nested subshells, so it may hold commands.
    def arithmetic_only!(text)
      return unless text.match?(/[;&|\n]/) || JjGhArgs.mentions_tool?(text, @tools)

      raise ParseError, "((...)) that may hold commands"
    end

    # Quotes and nested expansions inside ${...} or ((...)) change where they end; refuse them.
    def skip_balanced(i, open, close)
      depth = 0
      while i < @s.length
        if "'\"`\\".include?(@s[i]) || (@s[i] == "$" && "({".include?(@s[i + 1].to_s))
          raise ParseError, "quote or nested expansion inside #{open}...#{close}"
        end

        depth += 1 if @s[i] == open
        if @s[i] == close
          depth -= 1
          return i + 1 if depth.zero?
        end
        i += 1
      end
      raise ParseError, "unbalanced #{open}"
    end

    def read_backtick(w, dquoted)
      j = @i + 1
      raw = +""
      while j < @s.length && @s[j] != "`"
        if @s[j] == "\\" && j + 1 < @s.length
          raw << @s[j + 1]
          j += 2
        else
          raw << @s[j]
          j += 1
        end
      end
      raise ParseError, "unclosed backtick" if j >= @s.length

      @i = j + 1
      w.substs << Subst.new(segments: Segmenter.split(Lexer.new(raw, tools: @tools).lex_top), dquoted: dquoted,
                            procsubst: false)
      w.text << "\u0000"
    end

    ANSI = { "n" => "\n", "t" => "\t", "r" => "\r", "a" => "\a", "b" => "\b", "e" => "\e", "E" => "\e",
             "f" => "\f", "v" => "\v", "\\" => "\\", "'" => "'", '"' => '"', "?" => "?" }.freeze

    def read_ansi_c
      out = +""
      loop do
        c = @s[@i] or raise ParseError, "unclosed $'"
        @i += 1
        return out if c == "'"

        if c != "\\"
          out << c
          next
        end
        e = @s[@i] or raise ParseError, "unclosed $'"
        @i += 1
        if ANSI.key?(e)
          out << ANSI[e]
        elsif e == "x" && (m = @s[@i..].match(/\A[0-9A-Fa-f]{1,2}/))
          out << m[0].to_i(16).chr
          @i += m[0].length
        elsif (e == "u" || e == "U") && (m = @s[@i..].match(e == "u" ? /\A[0-9A-Fa-f]{1,4}/ : /\A[0-9A-Fa-f]{1,8}/))
          out << [m[0].to_i(16)].pack("U")
          @i += m[0].length
        elsif e.match?(/[0-7]/)
          m = @s[(@i - 1)..].match(/\A[0-7]{1,3}/)
          out << (m[0].to_i(8) & 0xff).chr
          @i += m[0].length - 1
        elsif e == "c" && @s[@i]
          out << (@s[@i].ord & 0x1f).chr
          @i += 1
        else
          out << "\\" << e
        end
      end
    end
  end

  module Segmenter
    module_function

    # { and } are reserved words only where a command starts; elsewhere they are arguments.
    def command_position?(words)
      return true if words.all? { |w| KEYWORDS.include?(w.text) || %w[time -p].include?(w.text) }

      words.length == 2 && words.first.text == "coproc"
    end

    def split(items)
      segs = []
      cur = Segment.new(words: [], redirs: [])
      i = 0
      while i < items.length
        it = items[i]
        group = it.is_a?(Word) && !it.quoted && %w[{ }].include?(it.text) && command_position?(cur.words)
        if group || (it.is_a?(Op) && CONTROL.include?(it.op))
          segs << cur unless cur.words.empty? && cur.redirs.empty?
          cur = Segment.new(words: [], redirs: [])
        elsif it.is_a?(Op)
          target = items[i + 1].is_a?(Word) ? items[i + 1] : nil
          i += 1 if target
          cur.redirs << Redir.new(op: it.op, target: target, heredoc: it.heredoc)
        else
          cur.words << it
        end
        i += 1
      end
      segs << cur unless cur.words.empty? && cur.redirs.empty?
      segs
    end
  end

  # --- paths -----------------------------------------------------------------------

  module_function

  # Physical resolution: ".." after a symlink climbs from the link's target.
  def soft_realpath(path, base = Dir.pwd)
    resolved = "/"
    absolute = path.start_with?("/") ? path : "#{base}/#{path}"
    rest = absolute.split("/").reject(&:empty?)
    hops = 0
    until rest.empty?
      name = rest.shift
      next if name == "."

      if name == ".."
        resolved = File.dirname(resolved)
        next
      end
      candidate = File.join(resolved, name)
      if File.symlink?(candidate)
        hops += 1
        raise Deny, "A symlink loop in #{path}." if hops > 40

        target = File.readlink(candidate)
        rest = target.split("/").reject(&:empty?) + rest
        resolved = "/" if target.start_with?("/")
      else
        resolved = candidate
      end
      # /proc/self and /dev/fd resolve against this hook's process, not jj's or gh's.
      raise Deny, "#{path} goes through /proc or /dev/fd; write a plain path." if resolved.match?(%r{\A/(proc|dev/fd)(/|\z)})
    end
    resolved
  end

  def expand_tilde(value)
    return value unless value.start_with?("~")

    i = value.index("/") || value.length
    user = value[1...i]
    raise Deny, "#{value} depends on the shell's working directory history; write the path out." if user.start_with?("+", "-")

    home = user.empty? ? (ENV["HOME"] || Dir.home) : Dir.home(user)
    home + value[i..]
  rescue ArgumentError
    value
  end

  def inside?(value, ctx)
    path = soft_realpath(expand_tilde(value), ctx[:cwd])
    path == ctx[:root] || path.start_with?("#{ctx[:root]}/")
  end

  def check_path!(value, ctx, what)
    return if value.nil? || value == "-"
    return if inside?(value, ctx)

    raise Deny, "#{what} #{value} resolves outside #{ctx[:name]} (#{ctx[:root]}). jj and gh run outside the " \
                "sandbox, so their paths must stay inside #{ctx[:name]}: use a path under it, such as " \
                "#{work_dirs(ctx)}."
  end

  def check_write_dest!(value, ctx, what)
    return if value.nil? || value == "-"

    path = soft_realpath(expand_tilde(value), ctx[:cwd])
    return unless path == ctx[:root] || MainProtected.touches_protected?(path, ctx[:root])

    raise Deny, "#{what} #{value} is, holds or sits in a protected path of the main checkout " \
                "(.claude/settings.json, hooks, skills, .git, .jj, ...). Write under #{work_dirs(ctx)} instead."
  end

  def work_dirs(ctx)
    hint = ctx[:config].workspace_hint
    hint == "tmp/" ? hint : "tmp/ or #{hint}"
  end

  # Without CLAUDE_PROJECT_DIR, the config's .claude/hooks folder names the root.
  def root_dir(config, config_dir)
    dir = ENV["CLAUDE_PROJECT_DIR"].to_s
    dir = File.expand_path("../..", config_dir) if dir.empty?
    dir = soft_realpath(dir)
    return dir unless config.workspaces_dir

    parent = File.dirname(dir)
    File.basename(parent) == config.workspaces_dir ? File.dirname(parent) : dir
  end

  # --- config ----------------------------------------------------------------------------

  CONFIG_KEYS = %w[name workspace_hint workspaces_dir claude_agents scripts].freeze
  SCRIPTS_KEYS = %w[dir names checkout_flag checkout_dirs permission_mode_flag permission_modes].freeze
  SCRIPT_NAME = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/
  PERMISSION_MODE = /\A[A-Za-z]+\z/
  NEVER_MODE = "bypassPermissions"

  def tools(config)
    BASE_TOOLS + (config.claude_agents ? ["claude"] : []) + config.scripts_names
  end

  def load_config(path)
    raise ConfigError, "no config path was given; the hook's .sh is older than its .rb" if path.to_s.empty?

    begin
      text = File.read(path, encoding: "UTF-8")
      raise ConfigError, "not valid UTF-8" unless text.valid_encoding?

      config_from(JSON.parse(text))
    rescue Errno::ENOENT
      raise ConfigError, "#{path}: the file is missing"
    rescue SystemCallError, IOError => e
      raise ConfigError, "#{path}: cannot be read (#{e.message})"
    rescue JSON::ParserError
      raise ConfigError, "#{path}: not valid JSON"
    rescue ConfigError => e
      raise ConfigError, "#{path}: #{e.message}"
    end
  end

  def config_from(data)
    raise ConfigError, "the top level must be a JSON object" unless data.is_a?(Hash)

    unknown!(data, CONFIG_KEYS, "")
    scripts = data.fetch("scripts", {})
    raise ConfigError, "scripts must be an object" unless scripts.is_a?(Hash)

    unknown!(scripts, SCRIPTS_KEYS, "scripts.")
    d = Config::DEFAULT
    names = string_list(scripts, "names", "scripts.names")
    names.each do |n|
      raise ConfigError, "scripts.names entry #{n.inspect} must match #{SCRIPT_NAME.source}" unless SCRIPT_NAME.match?(n)
      raise ConfigError, "scripts.names entry #{n} is a built-in tool" if (BASE_TOOLS + ["claude"]).include?(n)
    end
    dir = scripts.key?("dir") ? relative_dir(scripts["dir"], "scripts.dir") : nil
    raise ConfigError, "scripts.names needs scripts.dir" if !names.empty? && dir.nil?

    %w[checkout_flag permission_mode_flag].each do |key|
      stray = string_list(scripts, key, "scripts.#{key}") - names
      raise ConfigError, "scripts.#{key} names #{stray.join(", ")}, which scripts.names lacks" unless stray.empty?
    end
    modes = string_list(scripts, "permission_modes", "scripts.permission_modes")
    modes.each do |m|
      raise ConfigError, "scripts.permission_modes entry #{m.inspect} is not a mode" unless PERMISSION_MODE.match?(m)
      raise ConfigError, "scripts.permission_modes may never list #{NEVER_MODE}" if m.casecmp?(NEVER_MODE)
    end
    workspaces_dir = data.key?("workspaces_dir") ? relative_dir(data["workspaces_dir"], "workspaces_dir") : nil
    raise ConfigError, "workspaces_dir must be one folder name" if workspaces_dir&.include?("/")

    claude = data.fetch("claude_agents", d.claude_agents)
    raise ConfigError, "claude_agents must be true or false" unless [true, false].include?(claude)

    Config.new(
      name: data.key?("name") ? line(data["name"], "name") : d.name,
      workspace_hint: data.key?("workspace_hint") ? line(data["workspace_hint"], "workspace_hint") : d.workspace_hint,
      workspaces_dir: workspaces_dir, claude_agents: claude, scripts_dir: dir, scripts_names: names.freeze,
      scripts_checkout_flag: string_list(scripts, "checkout_flag", "").freeze,
      scripts_checkout_dirs: string_list(scripts, "checkout_dirs", "scripts.checkout_dirs")
        .map { |c| relative_dir(c, "scripts.checkout_dirs entry") }.freeze,
      scripts_permission_mode_flag: string_list(scripts, "permission_mode_flag", "").freeze,
      scripts_permission_modes: modes.freeze
    ).freeze
  end

  def unknown!(hash, keys, prefix)
    extra = hash.keys - keys
    raise ConfigError, "unknown key #{prefix}#{extra.first}" unless extra.empty?
  end

  def string_list(hash, key, what)
    list = hash.fetch(key, [])
    raise ConfigError, "#{what} must be an array of strings" unless list.is_a?(Array) && list.all?(String)

    list.map { |s| s.dup.freeze }
  end

  def line(value, what)
    raise ConfigError, "#{what} must be a non-empty single-line string" unless value.is_a?(String) && !value.empty? &&
                                                                               !value.match?(/[[:cntrl:]]/)

    value.dup.freeze
  end

  def relative_dir(value, what)
    v = line(value, what)
    segments = v.split("/", -1)
    if v.start_with?("/") || segments.any? { |s| s.empty? || s == "." || s == ".." }
      raise ConfigError, "#{what} #{v.inspect} must be a relative path without empty, . or .. segments"
    end

    v
  end

  # --- invocations -------------------------------------------------------------------

  WRAPPERS = %w[env timeout nice nohup time stdbuf command exec builtin ionice setsid sudo doas].freeze
  WRAPPER_VALUE_OPTS = {
    "timeout" => %w[-s --signal -k --kill-after], "nice" => %w[-n --adjustment],
    "stdbuf" => %w[-i -o -e], "ionice" => %w[-c -n -p], "exec" => %w[-a], "time" => %w[-f -o],
    "env" => %w[-u --unset -C --chdir -S --split-string]
  }.freeze

  def all_segments(segs, out = [])
    segs.each do |seg|
      out << seg
      (seg.words + seg.redirs.map(&:target).compact).each do |w|
        w.substs.each { |s| all_segments(s.segments, out) }
      end
    end
    out
  end

  def tool_of(word, names)
    return nil unless word

    name = File.basename(word.text)
    return (names.include?(name) ? name : nil) if word.plain? && !word.tilde

    # {jj,} or j[j] may expand to jj: treat such a command word as that tool.
    bare = word.text.delete("{},*?[]\u0000")
    bare[%r{(?:\A|/)(#{Regexp.union(names).source})\z}, 1]
  end

  # Returns nil or { tool:, args:, assign:, env_opt: }.
  def invocation(words, config = Config::DEFAULT)
    names = tools(config)
    i = 0
    i += 1 while i < words.length && KEYWORDS.include?(words[i].text) && !words[i].quoted
    assign = false
    env_opt = false
    wrapped = false
    while i < words.length
      w = words[i]
      if ASSIGNMENT.match?(w.text)
        assign = true
        i += 1
        next
      end
      name = File.basename(w.text)
      break unless WRAPPERS.include?(name) && w.plain?

      wrapped = true
      i += 1
      if name == "command" && words[i] && %w[-v -V].include?(words[i].text)
        return nil
      end

      while i < words.length && words[i].text.start_with?("-") && words[i].text != "-"
        env_opt = true if name == "env"
        takes = WRAPPER_VALUE_OPTS.fetch(name, []).include?(words[i].text)
        i += takes ? 2 : 1
      end
      i += 1 if name == "timeout" && i < words.length
    end
    tool = tool_of(words[i], names)
    if tool.nil? && env_opt
      hidden = words.map(&:text).join(" ")[%r{(?:\A|[\s/])(#{Regexp.union(names).source})(?:\s|\z)}, 1]
      return { tool: hidden, args: [], assign: assign, env_opt: true } if hidden
    end
    if tool.nil? && wrapped
      j = (i...words.length).find { |k| tool_of(words[k], names) }
      return nil unless j

      i = j
      tool = tool_of(words[j], names)
    end
    return nil unless tool

    { tool: tool, word: words[i], args: words[(i + 1)..], assign: assign, env_opt: env_opt }
  end

  # --- shared argument rules -----------------------------------------------------------

  def check_words!(inv, ctx)
    tool = inv[:tool]
    if inv[:assign]
      raise Deny, "Drop the VAR=value before #{tool}: an environment variable (JJ_CONFIG, GH_PAGER, PATH, ...) " \
                  "can make #{tool} run another program outside the sandbox."
    end
    raise Deny, "Run #{tool} without env options: env -S, -C, -u or -i change what runs or where." if inv[:env_opt]

    inv[:args].each do |w|
      if w.expand
        raise Deny, "Write the value out instead of a shell variable or expansion (#{w.text.delete("\u0000")}): " \
                    "#{tool} runs outside the sandbox and the hook cannot check a value it cannot see."
      end
      if w.glob || w.brace
        raise Deny, "Quote #{w.text}: an unquoted glob or brace in a #{tool} argument can expand to other " \
                    "flags or paths, which the hook cannot check."
      end
      next if w.substs.empty?

      raise Deny, "Drop the $(...) from this #{tool} call: write the value out, or use --body-file / a file path " \
                  "inside #{ctx[:name]}. A multi-line jj message is one single-quoted -m '...' (an apostrophe is '\\''); " \
                  "$(...) runs the command in the sandbox, which cannot write the main repo's .jj."
    end
  end

  def deny_unknown!(tool, words, why)
    raise Deny, "#{tool} #{words.join(" ")} is not allowed: #{why} jj and gh run outside the sandbox, so the " \
                "jj-gh-args hook allows only known subcommands. Run it yourself with `! #{tool} ...` if it is needed."
  end

  # --- jj ------------------------------------------------------------------------------

  JJ_FORBIDDEN = %w[--config --config-file --config-toml --tool].freeze
  JJ_GLOBAL_VALUE = %w[-R --repository --at-operation --at-op --color --config --config-file --config-toml].freeze
  ANY = :any
  LEAF = true
  JJ_TREE = {
    "abandon" => LEAF, "absorb" => LEAF, "arrange" => LEAF, "commit" => LEAF, "ci" => LEAF,
    "describe" => LEAF, "desc" => LEAF, "diff" => LEAF, "diffedit" => LEAF, "duplicate" => LEAF,
    "edit" => LEAF, "evolog" => LEAF, "evolution-log" => LEAF, "help" => LEAF, "interdiff" => LEAF,
    "log" => LEAF, "metaedit" => LEAF, "new" => LEAF, "next" => LEAF, "parallelize" => LEAF,
    "prev" => LEAF, "rebase" => LEAF, "redo" => LEAF, "resolve" => LEAF, "restore" => LEAF,
    "revert" => LEAF, "root" => LEAF, "show" => LEAF, "sign" => LEAF, "simplify-parents" => LEAF, "split" => LEAF,
    "squash" => LEAF, "status" => LEAF, "st" => LEAF, "undo" => LEAF, "version" => LEAF,
    "bookmark" => ANY, "b" => ANY, "operation" => ANY, "op" => ANY, "tag" => ANY,
    "config" => %w[get g list l].to_h { |s| [s, LEAF] },
    "file" => %w[show list annotate search chmod track untrack].to_h { |s| [s, LEAF] },
    "git" => {
      "fetch" => LEAF, "push" => LEAF, "import" => LEAF, "export" => LEAF, "root" => LEAF,
      "remote" => { "list" => LEAF }, "colocation" => { "status" => LEAF }
    },
    "sparse" => %w[list set reset].to_h { |s| [s, LEAF] },
    "workspace" => { "add" => :workspace_add, "forget" => LEAF, "list" => LEAF, "rename" => LEAF,
                     "root" => LEAF, "update-stale" => LEAF }
  }.freeze
  JJ_WS_ADD_VALUE = %w[--name -r --revision -m --message --sparse-patterns].freeze

  def jj_next_positional(texts, i)
    while i < texts.length
      t = texts[i]
      return i + 1 if t == "--" && i + 1 < texts.length
      return nil if t == "--"
      return i unless t.start_with?("-") && t != "-"

      i += JJ_GLOBAL_VALUE.include?(t) || t.match?(/\A-[^-]*R\z/) ? 2 : 1
    end
    nil
  end

  def check_jj!(texts, ctx)
    repos = []
    positional_only = false
    texts.each_with_index do |t, k|
      if JJ_FORBIDDEN.any? { |f| t == f || t.start_with?("#{f}=") }
        raise Deny, "jj #{t.split("=").first} is not allowed: it can make jj run another program outside the " \
                    "sandbox. Use jj's configured tools; the user changes jj config."
      end
      # After a bare -- jj reads every word, -R included, as a positional.
      positional_only ||= t == "--"
      next if positional_only

      if t == "--repository"
        repos << texts[k + 1]
        check_path!(texts[k + 1], ctx, "jj --repository")
      elsif t.start_with?("--repository=")
        repos << t.delete_prefix("--repository=")
        check_path!(repos.last, ctx, "jj --repository")
      elsif t.start_with?("-R")
        rest = t[2..].delete_prefix("=")
        repos << (rest.empty? ? texts[k + 1] : rest)
        check_path!(repos.last, ctx, "jj -R")
      elsif t.match?(/\A-[^-]/) && t.include?("R")
        # clap reads -mR/x as -m "R/x", so only a word that starts with -R names the repository.
        raise Deny, "Write -R as its own word (#{t} is ambiguous): the hook must see which checkout jj acts on."
      end
    end
    if repos.empty? && !ctx[:cwd_inside]
      raise Deny, "The working directory #{ctx[:cwd]} is outside #{ctx[:name]} and jj would act on it: pass " \
                  "jj -R <path inside #{ctx[:name]}>."
    end

    node = JJ_TREE
    path = []
    words = []
    i = 0
    loop do
      break if node == LEAF || node == ANY

      if node == :workspace_add
        jj_workspace_add!(texts, i, ctx)
        break
      end
      p = jj_next_positional(texts, i)
      break if p.nil?

      name = texts[p]
      path << name
      words << p
      if path == ["config", "path"] || path == ["config", "p"]
        raise Deny, "jj config #{name} is not allowed: with --repo or --workspace it creates config files and " \
                    "folders. Read config with `jj config list` or `jj config get`, or ask the user to run it " \
                    "with `! jj ...`."
      end
      if path == ["unsign"]
        raise Deny, "jj unsign is not allowed: it drops commit signatures. Ask the user to run it with `! jj ...`."
      end
      unless node.key?(name)
        why = path.length == 1 ? "it is not a known jj subcommand (a user alias can expand to anything; spell out the command)." : "only #{node.keys.join(", ")} are allowed here."
        deny_unknown!("jj", path, why)
      end
      node = node[name]
      i = p + 1
    end
    check_sign!(texts) if path == ["sign"]
    targets = (repos.empty? ? [ctx[:cwd]] : repos).map { |r| jj_target(r, ctx) }
    check_main!(texts, path, words, ctx) if targets.include?(:main)
  end

  # Checks every word, after a bare -- too: denying more than clap would read is safe.
  def check_sign!(texts)
    texts.each do |t|
      if t == "--key" || t.start_with?("--key=")
        raise Deny, "jj sign --key is not allowed: signing uses the key set in jj config, which the user chooses. " \
                    "Run `jj sign -r <revs>` without --key."
      end
      next unless t == "--ignore-immutable" || t.start_with?("--ignore-immutable=")

      raise Deny, "jj sign --ignore-immutable is not allowed: it would re-sign commits already on the default " \
                  "branch or pushed. Sign only your own mutable commits, such as -r 'trunk()..<bookmark>'."
    end
  end

  # --- jj on the main checkout ---------------------------------------------------------

  def jj_workspace_root(path)
    dir = path
    loop do
      return dir if File.directory?(File.join(dir, ".jj"))
      return nil if dir == "/"

      dir = File.dirname(dir)
    end
  end

  # :main for the main checkout, :free for a workspace or project; a protected folder is denied.
  def jj_target(value, ctx)
    path = soft_realpath(expand_tilde(value.to_s), ctx[:cwd])
    w = jj_workspace_root(path)
    return :main if w.nil? || w == ctx[:root]

    if MainProtected.touches_protected?(w, ctx[:root])
      raise Deny, "jj would treat #{w} as a workspace, and it holds or sits in a protected path of the main " \
                  "checkout (.claude/settings.json, hooks, skills, .git, .jj, ...). Use a workspace under " \
                  "#{ctx[:config].workspace_hint}."
    end
    # A symlinked .jj borrows another workspace's state, such as the main checkout's.
    [".jj", ".jj/working_copy"].each do |rel|
      own = File.join(w, rel)
      next if soft_realpath(own) == own

      raise Deny, "#{own} is a symlink; jj would run another workspace's state from #{w}. Use a real workspace."
    end
    :free
  end

  MAIN_READ = ["", "log", "show", "diff", "status", "st", "evolog", "evolution-log", "interdiff", "help", "version",
               "root", "file show", "file list", "file annotate", "file search", "config get", "config g",
               "config list", "config l", "op log", "op show", "op diff",
               "operation log", "operation show", "operation diff", "sparse list", "workspace list",
               "workspace root", "git root", "git remote list", "git colocation status"].freeze
  MAIN_KEEP = ["describe", "desc", "commit", "ci", "metaedit", "git fetch", "git push", "git import", "git export",
               "workspace add", "workspace forget", "workspace rename"].freeze
  MAIN_POINTERS = %w[bookmark b tag].freeze
  JJ_GLOBAL_FLAGS = %w[-R --repository --color --no-pager --quiet --debug --ignore-working-copy].freeze
  MAIN_VALUE_FLAGS = %w[-R --repository --color --at-op --at-operation -m --message -o -r -d -A -B -s -b --onto
                        --destination --revision --revisions --source --branch --insert-after --insert-before
                        --after --before].freeze

  def main_kind(path)
    key = path.join(" ")
    return :read if MAIN_READ.include?(key)
    return :keep if MAIN_KEEP.include?(key) || MAIN_POINTERS.include?(path.first)

    { "new" => :new, "rebase" => :rebase, "squash" => :squash, "sign" => :sign }[key]
  end

  # Flags and positionals after the subcommand words, as [name or nil, value] pairs.
  def jj_main_opts(texts, words)
    out = []
    i = 0
    rest = false
    while i < texts.length
      t = texts[i]
      if words.include?(i)
        i += 1
        next
      end
      if rest || !t.start_with?("-") || t == "-"
        out << [nil, t]
      elsif t == "--"
        rest = true
      elsif t.start_with?("--")
        name, eq, value = t.partition("=")
        if !eq.empty?
          out << [name, value]
        elsif MAIN_VALUE_FLAGS.include?(name)
          out << [name, texts[i + 1]]
          i += 1
        else
          out << [name, nil]
        end
      else
        name = t[0, 2]
        tail = t[2..]
        if MAIN_VALUE_FLAGS.include?(name)
          if tail.empty?
            out << [name, texts[i + 1]]
            i += 1
          else
            out << [name, tail.delete_prefix("=")]
          end
        else
          out << [tail.empty? ? name : t, nil]
        end
      end
      i += 1
    end
    out
  end

  class MainDeny < StandardError; end

  # check_main! turns this into a Deny that names the workspace hint.
  def main_deny!(path, why = nil)
    raise MainDeny, "jj #{path.join(" ")} #{why || "is not allowed on the main checkout"}"
  end

  def check_main!(texts, path, words, ctx)
    if %w[op operation].include?(path.first) && path.length == 1 && (p = jj_next_positional(texts, words.last + 1))
      path += [texts[p]]
      words += [p]
    end
    kind = main_kind(path) or main_deny!(path)
    opts = jj_main_opts(texts, words)
    names = opts.map(&:first).compact
    main_deny!(path, "with --ignore-immutable is not allowed") if names.include?("--ignore-immutable")
    if kind != :read && (names & %w[--at-op --at-operation]).any?
      main_deny!(path, "with --at-op is not allowed")
    end
    revs = case kind
           when :new then main_new_revs(opts, path)
           when :rebase then main_rebase_revs(opts, path)
           when :squash then main_squash!(opts, path)
           when :sign then main_sign!(opts, path)
           end
    runner = MainProtected::Runner.new(ctx[:root])
    MainProtected.check_at(ctx[:root], runner)
    main_rev!(revs.first, kind, runner, ctx) if revs && !revs.empty?
  rescue MainDeny => e
    raise Deny, "#{e.message}: it can load another revision's files into the main checkout, where " \
                ".claude/settings.json and the hooks live. Do it in a workspace under " \
                "#{ctx[:config].workspace_hint}, or ask the user to run it with `! jj ...`."
  rescue MainProtected::Mismatch => e
    raise Deny, "#{e.message} jj would write them into the main checkout, so the hook stops it."
  rescue MainProtected::Error => e
    raise Deny, "The hook could not check the main checkout's protected files (#{e.message}), so this jj call " \
                "on the main checkout is blocked."
  end

  def main_only!(opts, allowed, path)
    opts.each do |name, _|
      next if name.nil? || allowed.include?(name) || JJ_GLOBAL_FLAGS.include?(name)

      main_deny!(path, "with #{name} is not allowed")
    end
  end

  def main_new_revs(opts, path)
    main_only!(opts, %w[-m --message --no-edit -o -r -d --onto --destination --revisions], path)
    revs = opts.filter_map { |name, value| value if name.nil? || %w[-o -r -d --onto --destination --revisions].include?(name) }
    main_deny!(path, "with several parents is not allowed") if revs.length > 1
    revs
  end

  def main_rebase_revs(opts, path)
    main_only!(opts, %w[-r --revision --revisions -o -d --onto --destination --skip-emptied --keep-divergent], path)
    main_deny!(path, "takes no positional revisions") if opts.any? { |name, _| name.nil? }
    sources = opts.filter_map { |name, value| value if %w[-r --revision --revisions].include?(name) }
    dests = opts.filter_map { |name, value| value if %w[-o -d --onto --destination].include?(name) }
    unless sources == ["@"] && dests.length == 1
      main_deny!(path, "is allowed only as `rebase -r @ -o 'commit_id(<hex>)'`, which is not")
    end
    dests
  end

  def main_squash!(opts, path)
    main_only!(opts, %w[-m --message -u --use-destination-message -k --keep-emptied], path)
    nil
  end

  # Signing never changes a tree, and descendants rebased onto a re-signed parent keep theirs.
  def main_sign!(opts, path)
    main_only!(opts, %w[-r --revision --revisions], path)
    nil
  end

  def main_rev!(rev, kind, runner, ctx)
    base = kind == :new ? "@" : "@-"
    hex = rev.to_s[MainProtected::COMMIT_ID, 1]
    if hex
      MainProtected.check_target(runner, base, hex)
      return
    end
    commit = runner.resolve(rev.to_s)
    hex = commit.id
    command = kind == :new ? "jj -R #{ctx[:root]} new 'commit_id(#{hex})'" : "jj -R #{ctx[:root]} rebase -r @ -o 'commit_id(#{hex})'"
    begin
      MainProtected.check_target(runner, base, hex)
    rescue MainProtected::Mismatch => e
      raise Deny, "#{rev} resolves to #{hex}. #{e.message} Moving the main checkout there writes them, so the user runs it: " \
                  "`! #{command}`."
    end
    raise Deny, "On the main checkout, name the revision by its full commit id, which no bookmark or tag can " \
                "shadow. #{rev} resolves to #{hex} and its protected files match; run: #{command}"
  end

  def jj_workspace_add!(texts, i, ctx)
    rest_positional = false
    while i < texts.length
      t = texts[i]
      if !rest_positional && t == "--"
        rest_positional = true
      elsif !rest_positional && t.start_with?("-") && t != "-"
        i += 1 if JJ_WS_ADD_VALUE.include?(t) || JJ_GLOBAL_VALUE.include?(t) || t.match?(/\A-[^-]*R\z/)
      else
        check_path!(t, ctx, "jj workspace add destination")
        check_write_dest!(t, ctx, "jj workspace add destination")
      end
      i += 1
    end
  end

  # --- gh ------------------------------------------------------------------------------

  GH_TREE = {
    "pr" => %w[create edit view list ls checks diff merge comment review close reopen ready status],
    "issue" => %w[create edit view list ls comment close reopen status],
    "run" => %w[list ls view watch rerun cancel download],
    "workflow" => %w[list ls view run enable disable],
    "repo" => %w[view list ls], "release" => %w[list ls view], "label" => %w[list ls],
    "cache" => %w[list ls delete], "config" => %w[get list], "auth" => %w[status],
    "search" => ANY, "api" => ANY, "status" => ANY, "browse" => ANY, "help" => ANY, "version" => ANY
  }.freeze
  GH_BOOL = %w[--help -h --version].freeze
  GH_CONFIG_KEYS = %w[git_protocol editor pager browser prompt http_unix_socket].freeze
  GH_FILE_LONG = %w[--body-file --recover --input --dir --output].freeze
  GH_DEST_LONG = %w[--recover --dir --output].freeze
  GH_HOSTS = /\A(?:github\.com|[A-Za-z0-9.-]+\.github\.com)\z/i

  # Mirrors cobra's flag stripping when it looks up a subcommand: an unknown
  # "--x" or two-letter "-x" without "=" takes the next word as its value.
  def gh_next_positional(texts, i)
    while i < texts.length
      t = texts[i]
      return nil if t == "--"
      return i unless t.start_with?("-") && t != "-"

      i += if t.include?("=") || GH_BOOL.include?(t) || !(t.start_with?("--") || t.length == 2) then 1 else 2 end
    end
    nil
  end

  def check_host!(host, what)
    return if host.to_s.match?(GH_HOSTS)

    raise Deny, "gh #{what} names host #{host.inspect}; only github.com is allowed: gh runs outside the sandbox " \
                "and its network allowlist."
  end

  def check_url!(t)
    m = t.match(%r{\A[A-Za-z][A-Za-z0-9+.-]*://([^/?#]*)}) or return
    check_host!(m[1].sub(/\A[^@]*@/, "").sub(/:\d*\z/, ""), "URL")
  end

  def check_repo!(value)
    return if value.nil?

    if value.include?("://")
      check_url!(value)
      return
    end
    parts = value.split("/")
    case parts.length
    when 2 then nil
    when 3 then check_host!(parts.first, "--repo")
    else raise Deny, "gh --repo #{value} is not OWNER/REPO."
    end
  end

  def check_field!(value, ctx)
    return if value.nil?

    v = value.include?("=") ? value.split("=", 2)[1] : value
    return unless v.start_with?("@")

    check_path!(v.delete_prefix("@"), ctx, "gh --field file")
  end

  def gh_value(kind, value, ctx, group, sub)
    case kind
    when :file then check_path!(value, ctx, "gh file")
    when :dest
      check_path!(value, ctx, "gh output")
      check_write_dest!(value, ctx, "gh output")
    when :field then check_field!(value, ctx)
    when :repo then check_repo!(value)
    when :host then check_host!(value, "--hostname")
    when :token then raise Deny, "gh #{group} #{sub} --show-token prints the token; it is not allowed."
    end
  end

  def check_gh!(texts, ctx)
    g = gh_next_positional(texts, 0)
    texts[0...(g || texts.length)].each do |t|
      next if GH_BOOL.include?(t)

      raise Deny, "Put gh flags after the subcommand (#{t} before it is not allowed)."
    end
    return if g.nil?

    group = texts[g]
    deny_unknown!("gh", [group], "it is not an allowed gh command (aliases and extensions run other programs).") unless GH_TREE.key?(group)
    sub = nil
    unless GH_TREE[group] == ANY
      s = gh_next_positional(texts, g + 1)
      k = g + 1
      while k < (s || texts.length)
        t = texts[k]
        if %w[-R --repo].include?(t)
          k += 2
          next
        end
        unless GH_BOOL.include?(t) || t.start_with?("--repo=") || t.match?(/\A-R./)
          raise Deny, "Put gh flags after the subcommand (#{t} before it is not allowed)."
        end

        k += 1
      end
      if s
        sub = texts[s]
        unless GH_TREE[group].include?(sub)
          deny_unknown!("gh", [group, sub], "only #{GH_TREE[group].join(", ")} are allowed under gh #{group}.")
        end
      end
    end

    if group == "config" && sub == "get"
      key = texts[(texts.index("get") + 1)..].find { |t| !t.start_with?("-") }
      unless GH_CONFIG_KEYS.include?(key)
        raise Deny, "gh config get #{key} is not allowed: only #{GH_CONFIG_KEYS.join(", ")} (hosts.yml can hold the token)."
      end
    end
    field = %w[api].include?(group) || (group == "workflow" && sub == "run")
    short = { "F" => field ? :field : :file, "T" => :file, "D" => :dest, "O" => :dest, "R" => :repo }
    long = GH_FILE_LONG.to_h { |f| [f, GH_DEST_LONG.include?(f) ? :dest : :file] }
                       .merge("--repo" => :repo, "--hostname" => :host, "--field" => :field)
    long["--template"] = :file if group == "pr" && sub == "create"
    if group == "auth"
      short["h"] = :host
      short["t"] = :token
      long["--show-token"] = :token
    end

    texts.each_with_index do |t, k|
      check_url!(t)
      if t.start_with?("--")
        name, eq, value = t.partition("=")
        kind = long[name] or next
        gh_value(kind, eq.empty? ? texts[k + 1] : value, ctx, group, sub)
      elsif t.match?(/\A-[^-]/)
        t[1..].each_char.with_index do |ch, idx|
          kind = short[ch] or next
          rest = t[(idx + 2)..].delete_prefix("=")
          gh_value(kind, rest.empty? ? texts[k + 1] : rest, ctx, group, sub)
          break
        end
      end
    end
  end

  # --- exempt scripts --------------------------------------------------------------------

  def check_script!(inv, ctx)
    config = ctx[:config]
    name = inv[:tool]
    word = inv[:word]
    dir = config.scripts_dir
    own = "#{ctx[:root]}/#{dir}/#{name}"
    unless word.plain? && !word.tilde && word.text.include?("/") && soft_realpath(word.text, ctx[:cwd]) == own
      raise Deny, "Run #{ctx[:name]}'s own script as #{dir}/#{name} from #{ctx[:root]}: it runs outside the " \
                  "sandbox, so the hook allows only #{own}, never a copy in a workspace, tmp/ or PATH that " \
                  "sandboxed Bash can edit."
    end
    modes = config.scripts_permission_modes.reject { |m| m.casecmp?(NEVER_MODE) }
    texts = inv[:args].map(&:text)
    texts.each_with_index do |t, k|
      value = t.start_with?("-") ? t.partition("=")[2] : t
      check_script_path!(value, ctx, name) unless value.empty?
      if t == "-C" && config.scripts_checkout_flag.include?(name)
        check_checkout!(texts[k + 1], ctx, name)
      elsif t.start_with?("--permission-mode") && config.scripts_permission_mode_flag.include?(name)
        mode = t.include?("=") ? t.partition("=")[2] : texts[k + 1]
        unless modes.include?(mode)
          raise Deny, "#{name} --permission-mode #{mode} is not allowed: only #{modes.join(", ")}, so " \
                      "the session keeps its permission prompts."
        end
      end
    end
  end

  # `claude agents *` is excluded from the sandbox; any flag after it would ride along.
  def check_claude!(texts)
    return unless texts.first == "agents"
    return if texts.length == 1 || texts[1..] == ["--json"]

    raise Deny, "claude #{texts.join(" ")} is not allowed: claude agents runs outside the sandbox, so only " \
                "`claude agents` and `claude agents --json` are."
  end

  # A value that names an existing path, or looks like an absolute one, must stay inside the root.
  def check_script_path!(value, ctx, name)
    path = soft_realpath(expand_tilde(value), ctx[:cwd])
    return unless value.start_with?("/", "~") || File.exist?(path)
    return if path == ctx[:root] || path.start_with?("#{ctx[:root]}/")

    raise Deny, "#{name} argument #{value} resolves outside #{ctx[:name]} (#{path}). #{name} runs outside the " \
                "sandbox, so its files must stay inside #{ctx[:name]}: write them under tmp/."
  end

  def check_checkout!(value, ctx, name)
    dirs = ctx[:config].scripts_checkout_dirs
    path = value && soft_realpath(expand_tilde(value), ctx[:cwd])
    return if path == ctx[:root] || (path && dirs.any? { |d| File.dirname(path) == "#{ctx[:root]}/#{d}" })

    under = dirs.empty? ? "" : " or a folder directly under #{dirs.map { |d| "#{d}/" }.join(" or ")}"
    raise Deny, "#{name} -C #{value} is not allowed: only #{ctx[:name]}'s main checkout#{under}. A session or git " \
                "run in another folder loads that folder's settings and hooks outside the sandbox."
  end

  # --- entry -----------------------------------------------------------------------------

  def function_definition?(items)
    items.each_cons(3).any? do |a, b, c|
      a.is_a?(Word) && b.is_a?(Op) && b.op == "(" && c.is_a?(Op) && c.op == ")"
    end
  end

  def state_setter?(seg)
    words = seg.words.drop_while { |w| KEYWORDS.include?(w.text) }
    return false if words.empty?
    return true if words.all? { |w| ASSIGNMENT.match?(w.text) }
    return true if words.first.text == "printf" && words.any? { |w| w.text.start_with?("-v") }

    SESSION_STATE.include?(words.first.text)
  end

  # Such as "jj, gh, claude or a bin script".
  def tool_list(config)
    parts = BASE_TOOLS.dup
    parts << "claude" if config.claude_agents
    parts << "a #{config.scripts_dir} script" unless config.scripts_names.empty?
    "#{parts[0..-2].join(", ")} or #{parts.last}"
  end

  def check_command(command, ctx)
    config = ctx[:config]
    items = Lexer.new(command, tools: tools(config)).lex_top
    top = Segmenter.split(items)
    segs = all_segments(top)
    invs = segs.filter_map { |seg| (inv = invocation(seg.words, config)) && [seg, inv] }
    return if invs.empty?

    if function_definition?(items) || top.any? { |seg| state_setter?(seg) }
      raise Deny, "This command defines a function, alias or variable, or changes shell options, next to a call " \
                  "that runs outside the sandbox (#{tool_list(config)}), which could change what " \
                  "it runs. Run that call alone."
    end
    moved = false
    segs.each do |seg|
      inv = invocation(seg.words, config)
      unless inv
        moved = true if seg.words.any? { |w| %w[cd pushd popd eval].include?(w.text) }
        next
      end
      if moved
        instead = { "jj" => "jj -R <absolute path>", "gh" => "gh -R owner/repo" }
                  .fetch(inv[:tool], "absolute paths from #{ctx[:name]}'s root")
        raise Deny, "A cd, pushd or popd runs before this #{inv[:tool]} call, so the hook cannot resolve its " \
                    "paths. Drop it and use #{instead}."
      end
      if seg.redirs.any? { |r| r.target && !r.target.substs.empty? }
        raise Deny, "Drop the process or command substitution from this #{inv[:tool]} call's redirect."
      end
      if inv[:tool] == "gh" && !ctx[:cwd_inside]
        raise Deny, "The working directory #{ctx[:cwd]} is outside #{ctx[:name]}, and gh runs git there outside " \
                    "the sandbox."
      end
      check_words!(inv, ctx)
      texts = inv[:args].map(&:text)
      case inv[:tool]
      when "jj" then check_jj!(texts, ctx)
      when "gh" then check_gh!(texts, ctx)
      when "claude" then check_claude!(texts)
      else check_script!(inv, ctx)
      end
    end
  end

  # Keep in step with the fast path in jj-gh-args.sh.
  def mentions_tool?(command, names)
    command.include?("$'") || command.delete("\\'\"$\n\r{},*?[]").match?(Regexp.union(names))
  end

  def deny_json(reason)
    JSON.generate({ hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny",
                                          permissionDecisionReason: "jj-gh-args: #{reason}" } })
  end

  def main(raw, config_path)
    begin
      config = load_config(config_path)
    rescue ConfigError => e
      puts deny_json("Bad config (#{e.message}), so every command is blocked: without a valid config the hook " \
                     "cannot tell which commands run outside the sandbox. Ask the user to fix the file.")
      return
    end
    payload = JSON.parse(raw)
    command = payload.is_a?(Hash) ? payload.dig("tool_input", "command") : nil
    unless command.is_a?(String)
      puts deny_json("The payload has no command string to check.")
      return
    end

    cwd = payload["cwd"].is_a?(String) && !payload["cwd"].empty? ? payload["cwd"] : Dir.pwd
    begin
      root = root_dir(config, File.dirname(File.expand_path(config_path)))
      cwd = soft_realpath(cwd)
      ctx = { root: root, cwd: cwd, cwd_inside: cwd == root || cwd.start_with?("#{root}/"), config: config,
              name: config.name || File.basename(root) }
      check_command(command, ctx)
    rescue Deny => e
      puts deny_json(e.message)
    rescue ParseError => e
      return unless mentions_tool?(command, tools(config))

      puts deny_json("The hook could not parse this command (#{e.message}), and it names #{tool_list(config)}, " \
                     "which run outside the sandbox. Simplify the quoting.")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  raw = $stdin.read.force_encoding(Encoding::UTF_8)
  exit 1 unless raw.valid_encoding?
  JjGhArgs.main(raw, ARGV[0])
end
