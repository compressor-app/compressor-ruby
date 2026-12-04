# frozen_string_literal: true

module Compressor
  # The file of an upload, in a form that can be sent more than once if possible.
  #
  # @api private
  class UploadSource
    attr_reader :filename

    def initialize(file, filename)
      raise ArgumentError, "filename must not be empty" if filename && filename.to_s.empty?

      # A Pathname is a path although it has `read`.
      if file.is_a?(String) || file.is_a?(Pathname)
        @path = file.to_s
      elsif file.respond_to?(:read)
        @io = file
      elsif file.respond_to?(:to_path)
        @path = file.to_path
      else
        raise ArgumentError,
              "file must be a path or an object with `read`, such as a File, StringIO or uploaded file, " \
              "not #{file.class}"
      end

      if @path
        raise ArgumentError, "file path must not be empty" if @path.empty?
        raise Errno::ENOENT, @path unless File.file?(@path)
      end

      @filename = (filename || name_of(file) || "file").to_s
    end

    # Whether the file can be sent again when a request is retried.
    def replayable?
      return true if @path
      return false unless @io.respond_to?(:rewind)

      !@io.is_a?(::IO) || @io.stat.file?
    rescue SystemCallError, IOError
      false
    end

    # The content for one attempt.
    def open(attempt)
      if @path
        @opened = File.open(@path, "rb")
      else
        @io.rewind if attempt.positive?
        @io
      end
    end

    def release
      @opened&.close
      @opened = nil
    end

    private

    def name_of(file)
      # An upload from a browser, as Rack and Rails hand it over.
      name = file.original_filename if file.respond_to?(:original_filename)
      name ||= @path
      name ||= file.path if file.respond_to?(:path)

      name = name.to_s

      name.empty? ? nil : File.basename(name)
    end
  end
end
