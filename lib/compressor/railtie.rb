# frozen_string_literal: true

module Compressor
  autoload :AttachmentCompressor, "compressor/attachment_compressor"
  autoload :CompressJob, "compressor/compress_job"
  autoload :WebhookEndpoint, "compressor/webhook_endpoint"

  # Loaded when the gem is required inside a Rails application.
  class Railtie < ::Rails::Railtie
    config.compressor = ActiveSupport::OrderedOptions.new

    # Settings come from `config.compressor`, then from the credentials
    # (`compressor: { api_key:, webhook_secret: }`), then from the environment.
    # `Compressor.configure` in an initializer changes them afterwards.
    initializer "compressor.configure" do |app|
      options = app.config.compressor

      credentials =
        begin
          app.credentials[:compressor] || {}
        rescue StandardError
          {}
        end

      Compressor.configure do |config|
        config.api_key = options.api_key || credentials[:api_key] || ENV.fetch("COMPRESSOR_API_KEY", nil)
        config.webhook_secret =
          options.webhook_secret || credentials[:webhook_secret] || ENV.fetch("COMPRESSOR_WEBHOOK_SECRET", nil)

        %i[base_url timeout max_retries queue transfer].each do |name|
          config.public_send(:"#{name}=", options[name]) unless options[name].nil?
        end
      end
    end

    initializer "compressor.active_storage" do
      ActiveSupport.on_load(:active_storage_attachment) do
        require "compressor/attachment"

        include Compressor::Attachment
      end

      ActiveSupport.on_load(:active_record) do
        require "compressor/attachment"

        extend Compressor::Model
      end
    end

    config.after_initialize do
      if defined?(::ActiveStorage::Attached::Many)
        require "compressor/attachment"

        ::ActiveStorage::Attached::Many.include(Compressor::AttachedMany)
      end
    end
  end
end
