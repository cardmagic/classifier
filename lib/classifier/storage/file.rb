# rbs_inline: enabled

# Author::    Lucas Carlson  (mailto:lucas@rufy.com)
# Copyright:: Copyright (c) 2005 Lucas Carlson
# License::   LGPL

require_relative 'base'

module Classifier
  module Storage
    # File-based storage backend.
    #
    # Example:
    #   bayes = Classifier::Bayes.new('Spam', 'Ham')
    #   bayes.storage = Classifier::Storage::File.new(path: "/var/models/spam.json")
    #   bayes.train_spam("Buy now!")
    #   bayes.save
    #
    class File < Base
      # @rbs @path: String

      attr_reader :path

      # @rbs (path: String) -> void
      def initialize(path:)
        super()
        @path = path
      end

      # Writes `data` atomically: the payload goes to a temp file in the same
      # directory as the target, then a single rename replaces the target, so
      # readers never observe a partially written file. If the write or the
      # rename fails, the temp file is removed and any existing file at the
      # target path is left intact.
      # @rbs (String) -> Integer
      def write(data)
        dir = ::File.dirname(@path)
        tmp_path = ::File.join(dir, ".#{::File.basename(@path)}.#{::Process.pid}.#{Thread.current.object_id}.tmp")

        begin
          written = ::File.open(tmp_path, ::File::WRONLY | ::File::CREAT | ::File::EXCL) do |tmp|
            bytes = tmp.write(data)
            tmp.flush
            bytes
          end
          # Preserve the existing file's permissions; if the target is absent
          # (or vanishes before the stat), there is nothing to preserve.
          begin
            ::File.chmod(::File.stat(@path).mode & 0o777, tmp_path)
          rescue Errno::ENOENT
            nil # Target absent: nothing to preserve.
          end
          # The rename is atomic and replaces the target itself, so a
          # symlinked target becomes a regular file.
          ::File.rename(tmp_path, @path)
          written
        ensure
          begin
            ::File.unlink(tmp_path)
          rescue Errno::ENOENT
            nil # Already renamed into place, or never created.
          end
        end
      end

      # @rbs () -> String?
      def read
        exists? ? ::File.read(@path) : nil
      end

      # @rbs () -> void
      def delete
        ::File.delete(@path) if exists?
      end

      # @rbs () -> bool
      def exists?
        ::File.exist?(@path)
      end
    end
  end
end
