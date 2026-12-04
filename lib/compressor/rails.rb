# frozen_string_literal: true

# Loads the Rails integration. Inside a Rails application `require
# "compressor"` does it by itself; this file is for the case where the gem
# was loaded before Rails.
require "compressor"
require_relative "railtie"
