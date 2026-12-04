# frozen_string_literal: true

require "fileutils"
require "json"
require "net/http"
require "openssl"
require "pathname"
require "securerandom"
require "stringio"
require "time"
require "uri"
require "zlib"

require_relative "compressor/version"
require_relative "compressor/errors"
require_relative "compressor/job"
require_relative "compressor/transport"
require_relative "compressor/upload_source"
require_relative "compressor/client"
require_relative "compressor/webhooks"

# The official Ruby library of the Compressor API: https://compressor.app/docs/api
module Compressor
  USER_AGENT = "compressor-ruby/#{VERSION} ruby/#{RUBY_VERSION}".freeze

  # Settings shared by every client made without arguments, and by the Rails
  # integration.
  class Configuration
    attr_accessor :api_key, :base_url, :timeout, :max_retries
    # The webhook signing secret of the account.
    attr_accessor :webhook_secret
    # Rails: the Active Job queue of Compressor::CompressJob.
    attr_accessor :queue
    # Rails: how the file of an attachment gets to the API. :upload sends it
    # through the application; :fetch hands the API a signed URL of the
    # storage service, which suits S3, Google Cloud Storage and Azure.
    attr_accessor :transfer
  end

  class << self
    def config
      @config ||= Configuration.new
    end

    #   Compressor.configure do |config|
    #     config.api_key = ENV["COMPRESSOR_API_KEY"]
    #   end
    def configure
      yield config

      @client = nil

      config
    end

    # A client built from the configuration, made once and shared.
    def client
      @client ||= Client.new
    end

    # Replaces the shared client, or with nil has it built again.
    attr_writer :client

    # Shortcuts for the shared client.
    def upload(...) = client.upload(...)
    def fetch(...) = client.fetch(...)
    def jobs = client.jobs
    def account = client.account
  end
end

require_relative "compressor/railtie" if defined?(Rails::Railtie)
