# frozen_string_literal: true

module Compressor
  # Added to ActiveStorage::Attachment, and through it to `has_one_attached`:
  #
  #   user.avatar.compress(image: { compression: "ultra" })
  #   user.avatar.compress_later
  module Attachment
    def self.included(base)
      base.after_create_commit :compress_as_declared
    end

    # Compresses the file and replaces it with the result. Returns the
    # Compressor::Job. The attachment is left as it is when the result is not
    # smaller.
    def compress(options = nil, **more)
      AttachmentCompressor.new(self, (options || {}).merge(more)).call
    end

    # The same in a background job.
    def compress_later(options = nil, **more)
      CompressJob.perform_later(self, (options || {}).merge(more).deep_stringify_keys)
    end

    # Whether the file is already a result of Compressor.
    def compressed?
      blob.metadata.key?("compressor")
    end

    private

    # Runs for attachments named in `compress_attached`.
    def compress_as_declared
      declared = record.class.try(:compressor_attachments)
      options = declared && declared[name.to_s]

      compress_later(options) if options && !compressed?
    end
  end

  # Added to `has_many_attached`:
  #
  #   post.images.compress_later(image: { output: { format: "webp" } })
  module AttachedMany
    # Compresses every file. Returns the jobs.
    def compress(options = nil, **more)
      attachments.map { |attachment| attachment.compress(options, **more) }
    end

    def compress_later(options = nil, **more)
      attachments.each { |attachment| attachment.compress_later(options, **more) }
    end
  end

  # Added to Active Record models.
  module Model
    # Compresses the named attachments in the background whenever a file is
    # attached. Options are the processing options of the API.
    #
    #   class User < ApplicationRecord
    #     has_one_attached :avatar
    #     compress_attached :avatar, image: { compression: "ultra" }
    #   end
    def compress_attached(*names, **options)
      raise ArgumentError, "compress_attached needs the name of an attachment" if names.empty?

      AttachmentCompressor.check(options)

      class_attribute :compressor_attachments, instance_writer: false, default: {} unless respond_to?(:compressor_attachments)

      self.compressor_attachments = compressor_attachments.merge(
        names.to_h { |name| [name.to_s, options.deep_stringify_keys] }
      )
    end
  end
end
