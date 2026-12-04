# frozen_string_literal: true

module Compressor
  # Sends the file of an attachment to the API and puts the result in its place.
  #
  # @api private
  class AttachmentCompressor
    # The result has to come back to be attached.
    REFUSED = %w[async webhook store].freeze

    def self.check(options)
      given = options.keys.map(&:to_s) & REFUSED

      return if given.empty?

      raise ArgumentError,
            "An attachment cannot be compressed with #{given.map { |name| "`#{name}`" }.join(", ")}: " \
            "the result has to come back to replace the file. Use Compressor.upload or Compressor.fetch instead."
    end

    def initialize(attachment, options)
      self.class.check(options)

      @attachment = attachment
      @blob = attachment.blob
      @options = options
    end

    def call
      ActiveSupport::Notifications.instrument("compress.compressor", attachment: @attachment) do |payload|
        job = payload[:job] = process

        worthwhile?(job) ? replace(job) : mark(@blob, job)

        job
      end
    end

    private

    def process
      client = Compressor.client

      if Compressor.config.transfer.to_s == "fetch"
        client.fetch(@blob.url(expires_in: 3600), @options)
      else
        @blob.open { |file| client.upload(file, @options, filename: @blob.filename.to_s) }
      end
    end

    # A result that is not smaller is only wanted when it is another format.
    def worthwhile?(job)
      job.saved_bytes.to_i.positive? || job.output&.format != job.input&.format
    end

    def replace(job)
      Tempfile.create("compressor", binmode: true) do |file|
        job.stream(file)
        file.rewind

        result = ::ActiveStorage::Blob.create_and_upload!(
          io: file,
          filename: filename(job),
          content_type: job.output.mime || @blob.content_type,
          metadata: { "compressor" => details(job) },
          service_name: @blob.service_name,
          identify: false
        )

        @attachment.update!(blob: result)
        result.analyze_later
      end

      # Unless another record uses the same file.
      @blob.purge_later if @blob.attachments.reload.none?
    end

    def mark(blob, job)
      blob.update!(metadata: blob.metadata.merge("compressor" => details(job)))
    end

    def details(job)
      { "job" => job.id, "saved_bytes" => job.saved_bytes.to_i, "original_size" => job.input&.size }
    end

    # The name of the file, with the extension of the new format when converted.
    def filename(job)
      extension = File.extname(job.output.name.to_s)

      return @blob.filename.to_s if extension.empty? || job.output.format == job.input.format

      "#{@blob.filename.base}#{extension}"
    end
  end
end
