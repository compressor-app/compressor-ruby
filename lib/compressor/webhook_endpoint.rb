# frozen_string_literal: true

module Compressor
  # A Rack endpoint that receives the webhooks of Compressor. Mount it in the
  # routes:
  #
  #   mount Compressor::WebhookEndpoint => "/compressor/webhook"
  #
  # It verifies the signature of each delivery with the webhook signing secret
  # and publishes the job through ActiveSupport::Notifications, as
  # "completed.compressor" or "failed.compressor":
  #
  #   ActiveSupport::Notifications.subscribe("completed.compressor") do |event|
  #     job = event.payload[:job]
  #   end
  class WebhookEndpoint
    def self.call(env)
      new.call(env)
    end

    def call(env)
      unless env["REQUEST_METHOD"] == "POST"
        return [405, { "content-type" => "text/plain", "allow" => "POST" },
                ["Method Not Allowed"]]
      end

      secret = Compressor.config.webhook_secret

      return plain(500, "The webhook signing secret of Compressor is not set") if secret.to_s.empty?

      job = Webhooks.verify(env["rack.input"].read.to_s, env["HTTP_COMPRESSOR_SIGNATURE"], secret)

      publish(job, env["HTTP_COMPRESSOR_DELIVERY"])

      [204, {}, []]
    rescue WebhookVerificationError => e
      plain(403, e.message)
    end

    private

    def plain(status, message)
      [status, { "content-type" => "text/plain" }, [message]]
    end

    def publish(job, delivery)
      # The API repeats a delivery it got no answer to.
      return unless first?(delivery)

      begin
        ActiveSupport::Notifications.instrument("#{job.failed? ? "failed" : "completed"}.compressor", job: job,
                                                                                                      delivery: delivery)
      rescue StandardError
        # So that the repeated delivery is handled.
        forget(delivery)

        raise
      end
    end

    def first?(delivery)
      return true if delivery.to_s.empty? || cache.nil?

      cache.write(key(delivery), true, unless_exist: true, expires_in: 86_400) != false
    end

    def forget(delivery)
      cache&.delete(key(delivery)) unless delivery.to_s.empty?
    end

    def key(delivery)
      "compressor:delivery:#{delivery}"
    end

    def cache
      defined?(::Rails) && ::Rails.respond_to?(:cache) ? ::Rails.cache : nil
    end
  end
end
