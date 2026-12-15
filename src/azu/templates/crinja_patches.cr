# Every reopening of Crinja that Azu makes lives in this file. They target Crinja 0.9.0, which shard.yml pins
# (`~> 0.9.0`): check each one against Crinja's source before moving the pin.

class Fiber
  # :nodoc:
  # The Crinja contexts this fiber is rendering in, innermost last, each with its environment (see `Crinja#context`).
  property crinja_scopes : Array({Crinja, Crinja::Context})?
end

class Crinja
  # Crinja keeps the context of the render in progress on the environment, which every request shares: two renders
  # that overlap (a helper that yields the fiber, threads under preview_mt) read each other's variables, and one that
  # ends out of order leaves its context behind for every later render. Each fiber keeps its own instead, per
  # environment; outside a render a fiber sees the environment's global context.
  def context : Context
    if scopes = Fiber.current.crinja_scopes
      (scopes.size - 1).downto(0) do |index|
        env, current = scopes.unsafe_fetch(index)
        return current if env.same?(self)
      end
    end
    global_context
  end

  # Makes `ctx` this fiber's context in this environment while the block runs.
  def with_scope(ctx : Context, &)
    scopes = Fiber.current.crinja_scopes ||= [] of {Crinja, Context}
    scopes << {self, ctx}
    begin
      yield ctx
    ensure
      scopes.pop
    end
  end

  # As in Crinja, with autoescape set on this fiber's context rather than on the environment's.
  def evaluate(expression, bindings = nil) : String
    parsed = Parser::ExpressionParser.new(Parser::ExpressionLexer.new(config, expression)).parse
    context.autoescape = config.autoescape?
    stringify(evaluate(parsed, bindings))
  end
end

class Crinja::Template
  # A macro belongs to the render that defines it, not to the template every render shares (Crinja also kept it in
  # `#macros`): one request's macro, and the defaults it evaluated, would reach the next request that imports it.
  def register_macro(name, instance)
    env.context.macros[name] = instance
  end

  # A render never runs in the global context itself (`include ... without context` asks for it): a `set` there
  # would outlive the render and reach every later one.
  def render(io : IO, bindings : Context)
    scope = bindings.same?(env.global_context) ? Context.new(bindings) : bindings
    env.with_scope(scope) { render(io, env) }
  end

  # :nodoc:
  # Renders this template for `{% from %}` or `{% import %}` in a context of its own and returns it: it holds what
  # the import defined. A child of the importer's context, so the import sees the importer's variables with or without
  # context, as in Crinja. Its macros and top-level variables are then copied into the importer's context, where
  # Crinja put them (it rendered the import there), so an imported macro reaches its file's other macros and
  # variables when it is called; that context belongs to one render. The import's autoescape stays its own.
  # A file that imports itself, directly or through others, raises `Context::TagCycleException`; one file imported
  # twice by the same page does not.
  def render_for_import : Context
    importer = env.context
    importer.import_path_stack << name
    scope = Context.new(importer)
    begin
      render(scope)
    ensure
      importer.import_path_stack.pop
    end
    importer.macros.merge!(scope.macros)
    scope.scope.each { |key, value| importer[key] = value }
    scope
  end
end

# `{% from %}` and `{% import %}` read the macros of the import's own render (see `Template#render_for_import`).
class Crinja::Tag::From
  private def interpret(io : IO, renderer : Renderer, tag_node : TagNode)
    env = renderer.env
    source_expression, _, imports = Parser.new(tag_node.arguments, env.config).parse_from_tag
    template = env.get_template(env.evaluate(source_expression).to_s)
    scope = template.render_for_import

    imports.each do |from_name, import_name|
      if makro = scope.macros[from_name]?
        env.context.macros[import_name] = makro
      elsif scope.has_key?(from_name)
        env.context[import_name] = scope[from_name]
      else
        raise RuntimeError.new("Unknown import `#{from_name}` in #{template}").at(tag_node)
      end
    end
  end
end

class Crinja::Tag::Import
  private def interpret(io : IO, renderer : Renderer, tag_node : TagNode)
    env = renderer.env
    parser = ArgumentsParser.new(tag_node.arguments, env.config)
    name_expr = parser.parse_expression
    context_var = parser.if_identifier("as") { parser.next_token; parser.current_token.value }
    parser.close
    template = env.get_template(env.evaluate(name_expr).to_s)

    scope = template.render_for_import
    scope.macros.each { |key, value| env.context.macros["#{context_var}.#{key}"] = value } if context_var
  end
end

# ---------------------------------------------------------------------------------------------------------------
# Allocation patches. They change no output: each removes work Crinja repeats per expression or per loop iteration
# (measured with `benchmark/micro/hot_path.cr`, guarded by `spec/azu/allocation_budget_spec.cr`).
# ---------------------------------------------------------------------------------------------------------------

abstract class Crinja::Renderer::Output
  abstract def value(io : IO)
end

class Crinja::Renderer::OutputList
  # Crinja wrote `io << node.value`: every nested list (each loop iteration, each loop) was first built into a
  # string of its own.
  def value(io : IO)
    nodes.each &.value(io)
  end
end

class Crinja
  # The string a `{{ }}` prints. Crinja runs every value through a `String.build`; a string, a safe string and a
  # number are their own text.
  def stringify(object, pretty = false)
    escape = context.autoescape?
    raw = object.is_a?(Value) ? object.raw : object
    case raw
    when String
      escape ? Azu::Templates::CrinjaText.escape(raw) : raw
    when SafeString
      raw.to_s
    when Int, Float
      raw.to_s
    else
      @finalizer.stringify(object, escape)
    end
  end
end

module Azu
  class Templates
    # :nodoc:
    module CrinjaText
      # `HTML.escape`, in one string of the exact size, and the text itself when it has nothing to escape
      # (`HTML.escape` builds in a buffer that starts at 64 bytes and is then copied to size).
      def self.escape(text : String) : String
        extra = 0
        ascii = true
        text.each_byte do |byte|
          extra += escape_size(byte)
          ascii = false if byte >= 0x80
        end
        # `HTML.escape` reads characters: it replaces the bytes of an invalid encoding with U+FFFD
        return HTML.escape(text) unless ascii || text.valid_encoding?
        return text if extra == 0

        String.new(text.bytesize + extra) do |buffer|
          offset = 0
          text.each_byte do |byte|
            if entity = escape_entity(byte)
              entity.to_slice.copy_to(buffer + offset, entity.bytesize)
              offset += entity.bytesize
            else
              buffer[offset] = byte
              offset += 1
            end
          end
          {offset, 0}
        end
      end

      private def self.escape_entity(byte : UInt8) : String?
        case byte
        when 0x26 then "&amp;"
        when 0x3c then "&lt;"
        when 0x3e then "&gt;"
        when 0x22 then "&quot;"
        when 0x27 then "&#39;"
        end
      end

      # How many bytes longer the entity of `byte` is than the byte.
      private def self.escape_size(byte : UInt8) : Int32
        (entity = escape_entity(byte)) ? entity.bytesize - 1 : 0
      end

      # The key a feature library stores `name` under: lower case. Only a name with an upper case or non-ASCII
      # byte needs a new string.
      def self.fold(name : String) : String
        name.each_byte do |byte|
          return name.downcase if byte >= 0x80 || (byte >= 'A'.ord && byte <= 'Z'.ord)
        end
        name
      end
    end
  end
end

abstract class Crinja::FeatureLibrary(T)
  # As in Crinja, without a `downcase` string per lookup (every identifier in an expression is first looked up
  # among the functions, every filter among the filters).
  def [](lookup) : T
    lookup = Azu::Templates::CrinjaText.fold(lookup.to_s)
    lookup = @aliases.fetch(lookup, lookup)

    feature = @store[lookup]?

    if disabled.includes?(lookup)
      feature_name = feature.try(&.to_s) || lookup
      raise SecurityError.new("access to #{name} `#{feature_name}` is disabled.")
    end

    raise UnknownFeatureError.new(name, lookup) if feature.nil?

    feature
  end

  def has_key?(name)
    lookup = Azu::Templates::CrinjaText.fold(name.to_s)
    lookup = @aliases.fetch(lookup, lookup)
    @store.has_key?(lookup)
  end
end

struct Crinja::Value
  # The items of a list are values already: Crinja unwrapped each one and wrapped it again, which copies a
  # dictionary item on every iteration.
  def each
    if (object = @raw).is_a?(Array(Value))
      object.each
    else
      Iterator.new(raw_each)
    end
  end
end

class Crinja::AST::TagNode
  # :nodoc:
  # What `{% for %}` parsed from this tag's arguments, kept so a render does not parse them again.
  property azu_for_plan : Crinja::Tag::For::Plan?
end

class Crinja::Tag::For
  # :nodoc:
  class Plan
    getter item_vars : Array(String)
    getter collection : AST::ExpressionNode
    getter condition : AST::ExpressionNode?
    getter? recursive : Bool
    # Whether the iterations can share one context (see `Runner#run_loop`).
    getter? plain : Bool

    def initialize(@item_vars, @collection, @condition, @recursive, @plain)
    end
  end

  # The tags a loop body may hold and still share one context between its iterations: none of them keeps the
  # context after it has run. `block`, `macro`, `call`, `filter`, `include` and the rest keep the old path.
  PLAIN_TAGS = %w[if elif else endif for endfor set endset]

  # :nodoc:
  def self.plain?(nodes : Array(AST::TemplateNode)) : Bool
    nodes.all? do |node|
      case node
      when AST::TagNode        then PLAIN_TAGS.includes?(node.name) && plain?(node.block.children)
      when AST::NodeList       then plain?(node.children)
      when AST::PrintStatement then !super_call?(node)
      else                          true
      end
    end
  end

  # `{{ super() }}` renders the parent block in the iteration's context and moves that context's place in the
  # block chain (`Renderer#render_super`): it needs a context per iteration.
  protected def self.super_call?(node : AST::PrintStatement) : Bool
    expression = node.expression
    return false unless expression.is_a?(AST::CallExpression)
    identifier = expression.identifier
    identifier.is_a?(AST::IdentifierLiteral) && identifier.name == "super"
  end

  private def plan(tag_node : TagNode, config) : Plan
    tag_node.azu_for_plan ||= begin
      item_vars, collection, condition, recursive = Parser.new(tag_node.arguments, config).parse_for_tag
      Plan.new(item_vars, collection, condition, recursive, Tag::For.plain?(tag_node.block.children))
    end
  end

  def interpret_output(renderer : Renderer, tag_node : TagNode)
    env = renderer.env
    plan = plan(tag_node, env.config)

    runner = Runner.new(renderer, tag_node, plan.item_vars)
    runner.azu_shared_context = plan.plain?

    collection = env.evaluator.value(plan.collection)

    if if_expr = plan.condition
      collection = ConditionalIterator.new(collection.each, if_expr, env, plan.item_vars)
    end

    if plan.recursive?
      looper = ForLoop::Recursive.new runner, collection
    else
      looper = ForLoop.new collection
    end

    result = runner.run_loop(looper)

    if looper.index == 0
      # no items were processed, render else branch
      runner.render_else
    else
      result
    end
  end

  class Runner
    # The most nodes a loop's output list is sized for before its first iteration; a longer loop grows it.
    MAX_PRESIZE = 4096_i64

    # :nodoc:
    property? azu_shared_context : Bool = false

    # Crinja makes a context for every iteration: a scope hash, a copy of it, a macro table and four call stacks.
    # A body of plain tags never keeps the context of an iteration, so one context serves the loop, emptied
    # before each iteration. A recursive call (`loop(children)`) comes back here and gets a context of its own.
    def run_loop(looper)
      return previous_def unless azu_shared_context?

      env = @renderer.env
      shared : Context? = nil
      loop_value = Value.new(looper)

      # The iterations write into the loop's own list: a list per iteration only wrapped the same nodes.
      children = @tag_node.block.children
      length = looper.length
      Renderer::OutputList.sized(length > 0 ? Math.min(length.to_i64 * children.size, MAX_PRESIZE).to_i32 : 0).tap do |output|
        looper.each do |value|
          context = shared ||= Context.new(env.context)
          context.clear
          context[LOOP_VARIABLE] = loop_value
          env.with_scope(context) do
            context.unpack @item_vars, value
            children.each do |node|
              break if node.is_a?(TagNode) && "else" == node.name
              output << @renderer.render(node)
            end
          end
        end
      end
    end
  end
end

class Crinja::AST::FixedString
  # :nodoc:
  # This node's output for the trim settings it was last rendered with: the text between tags is the same in
  # every render and every loop iteration.
  property azu_output : Crinja::Renderer::FixedOutput?
end

class Crinja::Renderer
  # :nodoc:
  class FixedOutput
    getter output : RenderedOutput
    getter? trim_blocks : Bool
    getter? lstrip_blocks : Bool

    def initialize(@output, @trim_blocks, @lstrip_blocks)
    end
  end

  class OutputList
    # :nodoc:
    # A list that will hold `size` nodes, so its array does not grow three times on the way there.
    def self.sized(size : Int32) : self
      list = new
      list.nodes = Array(Output).new(size)
      list
    end
  end

  def render(nodes : Array(AST::TemplateNode))
    OutputList.sized(nodes.size).tap do |output|
      nodes.each do |node|
        output << render(node)
      end
    end
  end

  def render(node : AST::FixedString)
    trim_blocks = env.config.trim_blocks
    lstrip_blocks = env.config.lstrip_blocks
    cached = node.azu_output
    return cached.output if cached && cached.trim_blocks? == trim_blocks && cached.lstrip_blocks? == lstrip_blocks

    output = RenderedOutput.new Crinja::Renderer.trim_text(node, trim_blocks, lstrip_blocks)
    node.azu_output = FixedOutput.new(output, trim_blocks, lstrip_blocks)
    output
  rescue ex : Crinja::Error
    ex.at(node) unless ex.has_location?
    raise ex
  end

  # As in Crinja, with the template's extension worked out once per template (`Template#azu_extension`) and
  # without `macros.merge`, whose result Crinja discarded.
  def render(io : IO, template : Template)
    env.context.autoescape = Azu::Templates::CrinjaText.autoescape?(env.config.autoescape, template)

    output = render(template.nodes)

    @extend_parent_templates.each do |parent_template|
      output = render(parent_template.nodes)

      env.context.extend_path_stack.pop
    end

    resolve_block_stubs(output)

    output.value(io)
  end
end

class Crinja::Tag::For::Runner
  def render_children(else_branch = false)
    children = @tag_node.block.children
    Renderer::OutputList.sized(children.size).tap do |output|
      children.each do |node|
        if node.is_a?(TagNode) && "else" == node.name
          break unless else_branch
          else_branch = false
        end

        output << @renderer.render(node) unless else_branch
      end
    end
  end
end

class Crinja::Template
  @azu_extension : String?
  @azu_size = Atomic(Int32).new(0)

  # :nodoc:
  # The largest buffer a render starts with: one huge page does not make every later page reserve its size.
  MAX_SIZE_HINT = 1 << 20

  # :nodoc:
  # What `Config::Autoescape.match_extension?` compares with its lists: the lower case extension of the file
  # name without the dot, `.jinja` and `.j2` set aside; "" when there is none. A function of the name alone,
  # which Crinja worked out twice per render in a dozen strings.
  def azu_extension : String
    @azu_extension ||= begin
      name = filename.to_s.downcase
      extname = File.extname(name)
      extname = File.extname(name[0..(-extname.size - 1)]) if {".jinja", ".j2"}.includes?(extname)
      extname.size >= 1 ? extname[1..-1] : ""
    end
  end

  # As in Crinja, with the buffer sized from this template's last page: the page is not copied on each doubling
  # from 64 bytes up.
  def render(bindings = nil)
    page = String.build(Math.min(@azu_size.get(:relaxed), MAX_SIZE_HINT) + 64) do |io|
      render(io, bindings)
    end
    @azu_size.set(page.bytesize, :relaxed)
    page
  end
end

module Azu
  class Templates
    module CrinjaText
      # `Config::Autoescape#autoescape?(template.filename)`.
      def self.autoescape?(config : Crinja::Config::Autoescape, template : Crinja::Template) : Bool
        filename = template.filename
        return config.default_for_string if filename.nil? || filename.empty?

        extension = template.azu_extension
        if extension.empty?
          config.default
        elsif config.enabled_extensions.includes?(extension)
          true
        elsif config.disabled_extensions.includes?(extension)
          false
        else
          config.default
        end
      end
    end
  end
end

class Crinja
  # :nodoc:
  NO_DEFAULTS = Variables.new

  # As in Crinja, which made a table of defaults for every call and then replaced it with the callable's own.
  # A callable without defaults gets one shared empty table: nothing reads names from it.
  def execute_call(callable,
                   varargs : Array(Value) = [] of Value,
                   kwargs : Variables = Variables.new,
                   target : Value? = nil) : Value
    callable = resolve_callable!(callable)
    defaults = callable.responds_to?(:defaults) ? callable.defaults : NO_DEFAULTS
    Value.new callable.call(Arguments.new(self, varargs, kwargs, defaults, target))
  end
end

struct Crinja::SafeString
  # As in Crinja, without a copy of a text that has nothing to escape.
  def self.escape(string)
    new Azu::Templates::CrinjaText.escape(string.to_s)
  end
end

class Crinja::Renderer
  # :nodoc:
  # A number a `{{ }}` prints, written into the page when the page is written: no string in between
  # (a `Float64#to_s` is a 22 byte buffer copied to size).
  class NumberOutput < Output
    def initialize(@number : Int32 | Int64 | Float64)
    end

    def value : String
      @number.to_s
    end

    def value(io : IO)
      @number.to_s(io)
    end
  end

  def render(node : AST::PrintStatement)
    expr = node.expression
    if expr.is_a?(AST::CallExpression) &&
       (id = expr.identifier) && id.is_a?(AST::IdentifierLiteral) &&
       (id.as(AST::IdentifierLiteral)).name == "super"
      return render_super(expr.as(AST::CallExpression))
    end

    result = env.evaluate(expr)

    case raw = result.raw
    when Int32, Int64, Float64 then NumberOutput.new(raw)
    else                            RenderedOutput.new env.stringify(result)
    end
  rescue ex : Crinja::Error
    ex.at(node) unless ex.has_location?
    raise ex
  end
end
