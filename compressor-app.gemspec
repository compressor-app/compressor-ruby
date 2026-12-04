# frozen_string_literal: true

require_relative "lib/compressor/version"

Gem::Specification.new do |spec|
  spec.name = "compressor-app"
  spec.version = Compressor::VERSION
  spec.authors = ["Compressor"]
  spec.email = ["support@compressor.app"]

  spec.summary = "Official Ruby library of the Compressor API, with a Rails integration"
  spec.description = "Compress, convert and resize images, video, audio and documents with the Compressor API. " \
                     "Includes a Rails integration for Active Storage attachments, Active Job and webhooks."
  spec.homepage = "https://compressor.app/docs/api/sdks"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "documentation_uri" => "https://compressor.app/docs/api",
    "source_code_uri" => "https://github.com/compressor-app/compressor-ruby",
    "changelog_uri" => "https://github.com/compressor-app/compressor-ruby/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/compressor-app/compressor-ruby/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.require_paths = ["lib"]
end
