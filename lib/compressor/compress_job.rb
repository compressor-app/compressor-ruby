# frozen_string_literal: true

module Compressor
  # Compresses an Active Storage attachment in the background. Queued by
  # `compress_later` and `compress_attached`.
  class CompressJob < ::ActiveJob::Base
    queue_as { Compressor.config.queue || :default }

    # Worth another try: the network, a rate limit, a failure of the API.
    # Anything else (a refused request, a file that cannot be processed)
    # would fail the same way again and is raised at once.
    retry_on Compressor::ConnectionError, Compressor::RateLimitError, Compressor::ServerError,
             wait: :polynomially_longer, attempts: 5

    # The attachment was removed before the job ran.
    discard_on ::ActiveJob::DeserializationError

    def perform(attachment, options = {})
      attachment.compress(options)
    end
  end
end
