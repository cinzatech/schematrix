require "tty-logger"

require_relative "schematrix/version"
require_relative "schematrix/meta"
require_relative "schematrix/scalar_types"
require_relative "schematrix/compiler"

# Compiles JSON Schema documents and generates Ruby source and type
# signatures from them. The CLI (Schematrix::CLI) and the library entry
# point (Schematrix.generate) share this pipeline.
module Schematrix
  class << self
    # The pipeline logs through this object when one is set. `nil` by
    # default, so library runs are silent. The CLI assigns a
    # TTY::Logger; anything answering `debug`, `info`, `warn` and
    # `fatal` works.
    attr_accessor :logger
  end

  # Raised before any file is written, when two outputs would land on
  # the same path: two input files with the same basename, two
  # generators sharing a file extension in one output directory, or
  # names whose folding collides.
  class OutputCollisionError < StandardError
  end

  # Raised while rendering a class whose coerced property names fold
  # onto the shared coercion helpers: the delegating property methods
  # would override the helpers they call.
  class CoercionHelperCollisionError < StandardError
  end

  # Raised while rendering a class whose schema unions branches that
  # would convert the same JSON type through different coercers: a
  # loaded value carries no mark of the branch it came from, so no
  # converter is correct for every instance the union accepts.
  class CoercionConflictError < StandardError
  end

  # Compiles every schema reachable from `input_files` and writes one
  # file per compiled object schema per generator, plus each run-once
  # generator's auxiliary files.
  #
  # - `generators`: generator instances, one per output format. Each
  #   per-locator generator receives a `write(locator, node, enums:)` call
  #   per compiled class; a run-once generator (one answering
  #   `run_once?`) receives a single `write_run_once(objects)` call
  #   with the whole compiled record set.
  # - `input_files`: paths to JSON or YAML schema documents. Each is a
  #   compilation root; `$ref` edges reachable from it are followed.
  # - `closed_shapes`: when true, an absent `additionalProperties`
  #   behaves as `false` (closed classes, no catch-all). The spec
  #   default is the open catch-all.
  # - `schema_dirs`: directories that remote `http(s)` schema URIs
  #   resolve through, in search order. Nothing is ever fetched over
  #   the network.
  # - The `names:` object that one or more generators receive applies
  #   to each generator of the run. Two different objects raise
  #   ArgumentError.
  # - `autoinclude_refs`: when false, the run writes only the classes
  #   of the input files. It still reads and compiles each file that
  #   the inputs reach, so each file that it writes has the same
  #   content as with the option on. The run-once files do not change.
  # - `max_compilation_work`: positive cumulative work limit across all
  #   roots and references. Exceeding it raises CompilationLimitError
  #   before any output is written. See docs/limits.md for scope.
  #
  # Returns the compiled records as a hash keyed by schema locator
  # (a URI string such as
  # `file:///path/person.schema.json#/properties/address`), with
  # Schematrix::Schema values.
  #
  # Raises Schematrix::InvalidSchemaError when a document cannot be a
  # schema, Schematrix::UnsupportedDialectError when a `$schema` header
  # names a dialect that is neither draft 2020-12 nor a custom dialect
  # built on its vocabularies,
  # Schematrix::UnresolvableLocatorError when a reference cannot be
  # resolved, Schematrix::OutputCollisionError when two outputs would
  # share one file, and Schematrix::CoercionHelperCollisionError when
  # a property name would override a generated coercion helper.
  # Output collisions are detected before the first write, so such
  # failures leave no partial output.
  def self.generate(
    generators:,
    input_files:,
    closed_shapes: false,
    schema_dirs: [],
    autoinclude_refs: true,
    max_compilation_work: CompilationBudget::DEFAULT_LIMIT
  )
    support =
      generators
        .flat_map(&:support_generators)
        .uniq do |generator|
          [generator.class, generator.output_dir, generator.module_name]
        end
    generators += support
    names = run_names(generators)
    generators.each { |generator| generator.use_names(names) }
    mode = enum_mode(generators)
    enum_writers =
      generators.any? { |generator| generator.class.enum_generator? }
    if mode == :classes && !enum_writers
      logger&.warn "enums: :classes references enum constants; add a " \
                     "*_enums generator to write their class files"
    end
    store = DocumentStore.new(schema_dirs:)
    compiler =
      Compiler.new(
        store:,
        closed_shapes:,
        enums_classes: mode == :classes || enum_writers,
        max_compilation_work:,
      )
    objects = compiler.compile(input_files)
    written =
      if autoinclude_refs
        objects
      else
        objects.select { |locator, _| compiler.input_document?(locator) }
      end

    assert_distinct_targets(generators, written)

    per_locator, run_once = generators.partition { |g| !g.class.run_once? }
    written.each do |locator, node|
      logger&.info "Writing output for #{locator}"
      per_locator.each do |generator|
        next unless generator.class.enum_generator? == node.enum_class?

        generator.write(locator, node, enums: mode)
      end
    end
    run_once.each do |generator|
      logger&.info "Writing auxiliary output for #{generator.class}"
      generator.write_run_once(objects)
    end

    maybe_writers(objects, per_locator).each do |generator|
      logger&.info "Writing generated Maybe for #{generator.module_name} " \
                     "in #{generator.output_dir}"
      generator.write_run_once(objects)
    end

    objects
  end

  # The names object of the run: the one that the generators received.
  # It applies to each generator, also to one that did not receive it.
  def self.run_names(generators)
    given = generators.filter_map(&:names).uniq(&:__id__)
    if given.size > 1
      raise ArgumentError, "conflicting names objects: #{given.inspect}"
    end

    given.first
  end

  def self.enum_mode(generators)
    modes = generators.filter_map(&:enums).uniq
    if modes.size > 1
      raise ArgumentError, "conflicting enums modes: #{modes.inspect}"
    end

    modes.first ||
      (
        if generators.any? { |generator| generator.class.enum_generator? }
          :classes
        else
          :unions
        end
      )
  end

  # One generated Maybe per output directory, flavor, and module:
  # generators sharing all three share one file; anything less (two
  # flavors, or two modules in one directory) collides in
  # assert_distinct_targets, because one maybe.rb declares one
  # namespace and every other module's Maybe reference would dangle.
  def self.maybe_writers(_objects, generators)
    writers = {}
    generators.each do |generator|
      next unless generator.maybe_needed?

      key = [
        generator.output_dir,
        generator.class.maybe_flavor,
        generator.module_name,
      ]
      writers[key] ||= Generators::Maybe.new(
        generator.output_dir,
        generator.module_name,
        flavor: generator.class.maybe_flavor,
        format: generator.format,
        command: generator.command,
      )
    end
    writers.values
  end

  # Checks that every generator writing every compiled locator lands
  # on a distinct file, and that run-once generators' auxiliary paths
  # stay clear of everything else, and raises
  # Schematrix::OutputCollisionError when two outputs share a path.
  # Container provenance is part of every class name, so distinct
  # locators almost always map to distinct files; this check catches
  # what name folding cannot express (two input files with the same
  # basename, property names that normalize to one identifier, two
  # same-extension generators in one directory, an auxiliary file a
  # class would fold onto) before any file is written.
  def self.assert_distinct_targets(generators, objects)
    claimed = {}
    claimed_maybe = {}
    claim =
      lambda do |generator, path, locator|
        if claimed.key?(path)
          raise OutputCollisionError,
                "#{generator.class} writes #{locator} to #{path}, " \
                  "already claimed by #{claimed[path]}"
        end

        claimed[path] = locator
      end
    generators.each do |generator|
      if generator.class.run_once?
        generator.run_once_target_paths.each do |path|
          claim.call(generator, path, "auxiliary output")
        end
      else
        objects.each do |locator, node|
          next unless generator.class.enum_generator? == node.enum_class?

          claim.call(generator, generator.target_path(locator), locator)
          generator.validate_enum_members(locator, node) if node.enum_class?
        end
        next unless generator.maybe_needed?

        maybe_key = [
          generator.output_dir,
          generator.class.maybe_flavor,
          generator.module_name,
        ]
        next if claimed_maybe.key?(maybe_key)

        claimed_maybe[maybe_key] = true
        Generators::Maybe
          .new(
            generator.output_dir,
            generator.module_name,
            flavor: generator.class.maybe_flavor,
            format: generator.format,
            command: generator.command,
          )
          .run_once_target_paths
          .each { |path| claim.call(generator, path, "generated Maybe") }
      end
    end
  end
end
