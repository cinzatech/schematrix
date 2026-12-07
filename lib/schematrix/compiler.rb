require "uri"

require_relative "document_store"
require_relative "visitor"

module Schematrix
  # Drives schema compilation with a worklist. Starting from the input
  # files, it visits each discovered locator exactly once, following
  # `$ref` edges on demand. Only schemas actually reachable from the
  # inputs are compiled.
  class Compiler
    # `store` is the Schematrix::DocumentStore every visitor shares.
    # `closed_shapes` treats an absent `additionalProperties` as false
    # (closed classes), instead of the spec's open default.
    def initialize(
      store: DocumentStore.new,
      closed_shapes: false,
      enums_classes: false,
      max_compilation_work: CompilationBudget::DEFAULT_LIMIT
    )
      @store = store
      @budget = CompilationBudget.new(max_compilation_work)
      @closed_shapes = closed_shapes
      @enums_classes = enums_classes
      @queue = []
      @seen = Set.new
      @objects = {}
      @inputs = Set.new
    end

    # Returns a hash of locator => Schema for every object schema
    # reachable from the given input files. Locators are URI strings
    # (`file:///path/schema.json#/properties/address`); the Schema
    # records are the internal representation the generators render.
    def compile(input_files)
      input_files.each do |file|
        root = root_locator(file)
        @store.register_root(root)
        @inputs << @store.document_key(root)
        discover(root)
      end

      visit(@queue.shift) until @queue.empty?

      @objects
    end

    # Whether a compiled locator is in one of the input files. A
    # remote locator into an input file is too, because its key is
    # the locator of the input file.
    def input_document?(locator)
      @inputs.include?(@store.document_key(URI(locator)))
    end

    private

    # Compiles one locator through a Visitor and merges its findings:
    # objects into the registry, edges into the worklist.
    def visit(uri)
      node = @store.node_at(uri)
      visitor =
        Visitor.new(
          uri,
          @store,
          closed_shapes: @closed_shapes,
          enums_classes: @enums_classes,
          budget: @budget,
        ).compile(node)

      @objects.merge!(visitor.objects)
      visitor.edges.each { |edge| discover(edge) }
    end

    # Queues a locator for visiting. The seen set drops repeats by
    # compilation key, so each schema compiles exactly once even under
    # diamond-shaped reference graphs, and a remote locator into an
    # input file adds nothing (see DocumentStore#compilation_key).
    def discover(uri)
      key = @store.compilation_key(uri).to_s
      return if @seen.include?(key)

      @budget.consume!
      @seen.add(key)
      @queue << uri
    end

    # The file:// locator of a document root. The expanded path is
    # percent-escaped so it stays a valid URI; readers unescape it
    # back.
    def root_locator(input_file)
      # Paths may carry characters a URI cannot (spaces), so the
      # expanded path is percent-escaped; readers unescape it back.
      path = URI::RFC2396_PARSER.escape(File.expand_path(input_file))
      URI("file://#{path}#/")
    end
  end
end
