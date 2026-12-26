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
      # readers never observe a partially written file. If the write fails,
      # any existing file at the target path is left intact. A symlinked path
      # stays a link, and the file it points to is replaced.
      #
      # Where the directory does not allow a temp file or a rename (a read-only
      # directory, a single-file bind mount), the target is written in place,
      # which is not atomic. So is a pipe or a device, which must not be replaced.
      # @rbs (String) -> Integer
      def write(data)
        stat = existing_stat
        return ::File.write(@path, data) if stat && !(stat.file? && stat.writable?)

        begin
          replace_atomically(::File.realdirpath(@path), data, stat && (stat.mode & 0o777))
        rescue Errno::EACCES, Errno::EPERM, Errno::EROFS, Errno::EBUSY, Errno::ENOTSUP, Errno::EOPNOTSUPP
          ::File.write(@path, data)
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

      private

      # The temp file gets the target's mode when it is created, so a private
      # model is never readable by others while it is written.
      # @rbs (String, String, Integer?) -> Integer
      def replace_atomically(target, data, mode)
        tmp_path = ::File.join(::File.dirname(target), ".classifier.#{::Random.urandom(16).unpack1('H*')}.tmp")
        leftover = nil #: String?
        begin
          written = ::File.open(tmp_path, ::File::WRONLY | ::File::CREAT | ::File::EXCL, mode || 0o666) do |tmp|
            leftover = tmp_path
            bytes = tmp.write(data)
            tmp.chmod(mode) if mode
            bytes
          end
          ::File.rename(tmp_path, target)
          leftover = nil
          written
        ensure
          remove_leftover(leftover) if leftover
        end
      end

      # @rbs (String) -> void
      def remove_leftover(path)
        ::File.unlink(path)
      rescue Errno::ENOENT
        nil
      end

      # @rbs () -> ::File::Stat?
      def existing_stat
        ::File.stat(@path)
      rescue Errno::ENOENT
        nil
      end
    end
  end
end
