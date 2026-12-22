# frozen_string_literal: true

module Henitai
  # Represents an addressable unit of source code to be mutated.
  #
  # Subjects are expressed using a compact syntax:
  #   Foo::Bar#instance_method    — specific instance method
  #   Foo::Bar.class_method       — specific class method
  #   Foo::Bar                    — all methods on Foo::Bar itself
  #   Foo::Bar*                   — all methods on Foo::Bar and everything below it
  #
  # The Subject is resolved from the AST before mutation begins.
  # Test selection uses longest-prefix matching against example group
  # descriptions in the test suite.
  class Subject
    attr_reader :namespace, :method_name, :method_type, :source_file,
                :source_range, :ast_node, :lexical_scope

    # @param expression [String] subject expression, e.g. "Foo::Bar#method"
    def self.parse(expression)
      new(expression:)
    end

    # @param namespace   [String]  fully-qualified module/class name
    # @param method_name [String]  method name (nil for namespace subjects)
    # @param method_type [Symbol]  :instance or :class
    # @param source_location [Hash] file/range metadata for the subject source
    # @param lexical_scope [Array<String>, nil] the openers of the modules and
    #   classes around the method as written ("module Outer", "class Inner",
    #   "class << self", "Point.class_eval do"); nil when a scope cannot be
    #   reopened by name
    # The explicit keyword API matches the public call sites and keeps the
    # metadata fields discoverable without a single options hash.
    # rubocop:disable Metrics/ParameterLists
    def initialize(expression: nil, namespace: nil, method_name: nil,
                   method_type: :instance, source_location: nil, ast_node: nil, lexical_scope: nil)
      if expression
        parse_expression(expression)
      else
        @namespace   = namespace
        @method_name = method_name
        @method_type = method_type
        @recursive = method_name.nil?
      end
      @source_file  = source_location&.fetch(:file, nil)
      @source_range = source_location&.fetch(:range, nil)
      @ast_node = ast_node
      @lexical_scope = lexical_scope
    end
    # rubocop:enable Metrics/ParameterLists

    # Full addressable expression, e.g. "Foo::Bar#method"
    def expression
      return "#{@namespace}#{'*' if @recursive}" if @method_name.nil?

      sep = @method_type == :class ? "." : "#"
      "#{@namespace}#{sep}#{@method_name}"
    end

    # "Foo*": Foo and every namespace below it.
    def wildcard?
      @recursive
    end

    # "Foo": the class or module itself, without the namespaces below it.
    def exact_namespace?
      @method_name.nil? && !@recursive
    end

    # Whether this subject, used as a pattern, selects +other+.
    def selects?(other)
      return expression == other.expression unless @method_name.nil?
      return false unless other.namespace

      other.namespace == @namespace || (wildcard? && other.namespace.start_with?("#{@namespace}::"))
    end

    private

    def parse_expression(expr)
      if (m = expr.match(/\A([\w:]+)([#.])([^#.\s]+)\z/))
        @namespace   = m[1]
        @method_type = m[2] == "." ? :class : :instance
        @method_name = m[3]
        @recursive   = false
      else
        @namespace   = expr.delete_suffix("*")
        @recursive   = expr.end_with?("*")
        @method_name = nil
        @method_type = :instance
      end
    end
  end
end
