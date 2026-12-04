# frozen_string_literal: true

module Compressor
  # Webhook helpers. They need no client and no API key.
  module Webhooks
    # How far the timestamp of a delivery may be from now, in seconds.
    DEFAULT_TOLERANCE = 300

    module_function

    # Verifies the signature of a webhook delivery and returns its Job.
    #
    # `payload` is the raw request body, exactly as received. Do not parse and
    # re-serialize it: the signature is computed over the original bytes.
    # `signature` is the value of the Compressor-Signature header, `secret` the
    # webhook signing secret of the account.
    #
    # Raises WebhookVerificationError when the header is malformed, the
    # signature does not match or the timestamp is outside the tolerance.
    def verify(payload, signature, secret, tolerance: DEFAULT_TOLERANCE)
      raise ArgumentError, "secret must not be empty" if secret.to_s.empty?
      raise ArgumentError, "payload must be the raw request body, as a String" unless payload.is_a?(String)

      timestamp, signatures = parse_header(signature)
      expected = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{payload}")

      unless signatures.any? { |given| secure_compare(given.downcase, expected) }
        raise WebhookVerificationError, "The webhook signature does not match the payload"
      end

      if (Time.now.to_i - timestamp).abs > tolerance
        raise WebhookVerificationError, "The webhook timestamp is outside the tolerance of #{tolerance} seconds"
      end

      data =
        begin
          JSON.parse(payload)
        rescue JSON::ParserError
          raise WebhookVerificationError, "The webhook payload is not valid JSON"
        end

      raise WebhookVerificationError, "The webhook payload is not a job" unless data.is_a?(Hash) && data["id"].is_a?(String)

      Job.new(data)
    end

    # @api private
    def parse_header(header)
      raise WebhookVerificationError, "The Compressor-Signature header is missing" if header.to_s.empty?

      timestamp = nil
      signatures = []

      header.split(",").each do |item|
        key, value = item.split("=", 2).map { |part| part.to_s.strip }

        if key == "t" && value.match?(/\A\d+\z/)
          timestamp = value.to_i
        elsif key == "v1" && value.match?(/\A\h{64}\z/)
          signatures << value
        end
      end

      if timestamp.nil? || signatures.empty?
        raise WebhookVerificationError,
              "The Compressor-Signature header is malformed: expected t=<unix seconds>,v1=<hex signature>"
      end

      [timestamp, signatures]
    end

    # @api private
    def secure_compare(given, expected)
      given.bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(given, expected)
    end
  end
end
