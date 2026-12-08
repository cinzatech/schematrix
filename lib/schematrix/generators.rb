require_relative "generators/base"
require_relative "generators/auxiliary_files"
require_relative "generators/maybe"
require_relative "generators/dsl_parser"

module Schematrix
  # The generator registry the CLI resolves `-g` names against:
  # `plain_ruby`, `rbs`, `sorbet_ruby`, `rbi`, the dsl_ prefixed
  # builders of each, the partial_ prefixed partial classes of each,
  # and the run-once generators. Each shared file has its own
  # run-once generator: `auxiliary_files` writes the coercion helper,
  # `dsl_parser_runtime` the parser runtime, and the _maybe suffixed
  # generators the generated Maybe of each flavor.
  GENERATORS = {
    "plain_ruby_enums" => Generators::PlainRubyEnums,
    "sorbet_ruby_enums" => Generators::SorbetRubyEnums,
    "rbi_enums" => Generators::RbiEnums,
    "rbs_enums" => Generators::RbsEnums,
    "plain_ruby" => Generators::PlainRuby,
    "rbs" => Generators::Rbs,
    "sorbet_ruby" => Generators::SorbetRuby,
    "rbi" => Generators::Rbi,
    "dsl_parser" => Generators::DslParser,
    "dsl_parser_runtime" => Generators::DslParserRuntime,
    "dsl_plain_ruby" => Generators::DslPlainRuby,
    "dsl_sorbet_ruby" => Generators::DslSorbetRuby,
    "dsl_rbi" => Generators::DslRbi,
    "dsl_rbs" => Generators::DslRbs,
    "partial_plain_ruby" => Generators::PartialPlainRuby,
    "partial_sorbet_ruby" => Generators::PartialSorbetRuby,
    "partial_rbi" => Generators::PartialRbi,
    "partial_rbs" => Generators::PartialRbs,
    "auxiliary_files" => Generators::AuxiliaryFiles,
    "plain_ruby_maybe" => Generators::PlainRubyMaybe,
    "sorbet_ruby_maybe" => Generators::SorbetRubyMaybe,
    "rbi_maybe" => Generators::RbiMaybe,
    "rbs_maybe" => Generators::RbsMaybe,
  }.freeze
end
