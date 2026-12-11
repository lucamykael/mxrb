# frozen_string_literal: true

Gem::Specification.new do |s|
  s.name        = "mxrb"
  s.version     = "0.1.7"
  s.summary     = "Pure-Ruby read/write engine for Mendix .mpr projects — no mxcli required"
  s.description = "mxrb reads and writes Mendix .mpr files (SQLite3) directly, providing a Ruby DSL to define entities, pages, microflows and modules without any dependency on the official mxcli tooling."
  s.authors     = ["Lucas Moura"]
  s.license     = "MIT"
  s.homepage    = "https://github.com/lucamykael/mxrb"
  s.metadata    = {
    "source_code_uri" => s.homepage,
    "documentation_uri" => "#{s.homepage}/tree/main/docs",
    "changelog_uri" => "#{s.homepage}/releases",
    "rubygems_mfa_required" => "true"
  }

  s.required_ruby_version = ">= 4.0"

  s.files = Dir[
    "lib/**/*", "bin/*", "docker/**/*", "docs/**/*.md", "marketplace/**/*",
    "examples/**/*.rb", "README*.md", "LICENSE"
  ].select { File.file?(_1) }
  s.executables = ["mxrb"]
  s.require_paths = ["lib"]

  s.add_dependency "sqlite3", ">= 2.9.6", "< 3"
  s.add_dependency "bson",    "~> 5.2"
  s.add_dependency "base64",     "~> 0.2"
  s.add_dependency "bcrypt",     "~> 3.1"
  s.add_dependency "bigdecimal", ">= 3.1", "< 5"
  s.add_dependency "csv",        "~> 3.3"
  s.add_dependency "dotenv",     "~> 3.0"
  s.add_dependency "rexml",      "~> 3.3"
  s.add_dependency "rubyzip",    "~> 3.0"
  s.add_dependency "tzinfo",     "~> 2.0"
  s.add_dependency "puma",       "~> 8.0"

  s.add_development_dependency "benchmark", "~> 0.5"
  s.add_development_dependency "rspec",     "~> 3.13"
  s.add_development_dependency "rubocop",   "~> 1.93.0"

  # Optional: semantic vector search. Install to enable Index#semantic_search
  # with sqlite-vec KNN. The native gem does not publish every architecture
  # represented in this project's lockfile, so it remains an explicit extra.
  # Informers/ONNX development support lives in Gemfile's optional onnx group.
end
