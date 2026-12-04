# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "minitest", "~> 5.25"
gem "rake", "~> 13.0"
gem "rubocop", "~> 1.80", require: false
gem "webrick", "~> 1.9"

# The Rails integration is tested against the version in RAILS_VERSION.
rails_version = ENV.fetch("RAILS_VERSION", "8.1")

gem "actionpack", "~> #{rails_version}.0"
gem "activejob", "~> #{rails_version}.0"
gem "activerecord", "~> #{rails_version}.0"
gem "activestorage", "~> #{rails_version}.0"
gem "railties", "~> #{rails_version}.0"
gem "sqlite3", ">= 2.1"

# Active Support 8.0 passes an option that json 3 no longer takes.
gem "json", "< 3" if rails_version == "8.0"
