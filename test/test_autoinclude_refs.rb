require_relative "test_helper"
require_relative "../lib/schematrix/cli"
require "tmpdir"

class TestAutoincludeRefs < Minitest::Test
  include SchematrixTestHelper

  G = Schematrix::Generators

  def test_without_autoinclude_a_run_writes_only_the_input_classes
    with_shop do |dir, order, _|
      all = generate(dir, [order])
      own = generate(dir, [order], autoinclude_refs: false)

      assert_includes all.keys, "money.rb"
      assert_includes all.keys, "money/props/currency.rb"
      assert_includes all.keys, "line.rb"
      assert_equal all.reject { |path, _|
                     path.match?(%r{(\A|/)(money|line)[./]})
                   },
                   own
    end
  end

  def test_without_autoinclude_a_remote_ref_into_an_input_is_written
    with_shop do |dir, order, money|
      all = generate(dir, [order, money])
      own = generate(dir, [order, money], autoinclude_refs: false)

      assert_includes own.keys, "money.rb"
      assert_equal all.reject { |path, _| path.match?(%r{(\A|/)line[./]}) }, own
    end
  end

  def test_the_cli_flag_turns_autoinclude_off
    previous_logger = Schematrix.logger
    with_shop do |dir, order, _|
      out = File.join(dir, "out")
      cli = Schematrix::CLI.new
      cli.parse(
        [
          "-g",
          "rbs",
          "-m",
          "Shop",
          "-o",
          out,
          "--schema-dir",
          File.join(dir, "schemas"),
          "--no-autoinclude-refs",
          order,
        ],
      )
      assert_empty cli.params.errors.to_a
      cli.run

      assert_equal %w[order.rbs order/defs/note.rbs],
                   Dir.glob("**/*.rbs", base: out).sort
    end
  ensure
    Schematrix.logger = previous_logger
  end

  private

  # Writes the output of one run and returns it as a hash of relative
  # path => content.
  def generate(dir, inputs, **)
    out = File.join(dir, "out")
    FileUtils.rm_rf(out)
    generators = [
      G::PlainRuby.new(out, "Shop", optionals: :maybe),
      G::PlainRubyEnums.new(out, "Shop"),
      G::Rbs.new(out, "Shop"),
      G::DslPlainRuby.new(out, "Shop"),
      G::AuxiliaryFiles.new(out, "Shop"),
    ]
    Schematrix.generate(
      generators:,
      input_files: inputs,
      schema_dirs: [File.join(dir, "schemas")],
      **,
    )
    Dir
      .glob("**/*", base: out)
      .reject { |path| File.directory?(File.join(out, path)) }
      .to_h { |path| [path, File.read(File.join(out, path))] }
  end

  def with_shop
    Dir.mktmpdir do |dir|
      money =
        write_json(
          File.join(dir, "schemas", "example.com", "schemas", "money.json"),
          "type" => "object",
          "properties" => {
            "cents" => {
              "type" => "integer",
            },
            "currency" => {
              "type" => "string",
              "enum" => %w[eur usd],
            },
          },
        )
      write_json(
        File.join(dir, "line.json"),
        "type" => "object",
        "properties" => {
          "sku" => {
            "type" => "string",
          },
        },
      )
      order =
        write_json(
          File.join(dir, "order.json"),
          "type" => "object",
          "properties" => {
            "total" => {
              "$ref" => "https://example.com/schemas/money",
            },
            "lines" => {
              "type" => "array",
              "items" => {
                "$ref" => "line.json",
              },
            },
            "status" => {
              "type" => "string",
              "enum" => %w[open paid],
            },
            "note" => {
              "$ref" => "#/$defs/note",
            },
          },
          "$defs" => {
            "note" => {
              "type" => "object",
              "properties" => {
                "text" => {
                  "type" => "string",
                },
              },
            },
          },
        )
      yield dir, order, money
    end
  end

  def write_json(path, document)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(document))
    path
  end
end
