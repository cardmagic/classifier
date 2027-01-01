# frozen_string_literal: true

require_relative 'paths'

module OracleGuard
  module_function

  def compare(base_files, head_files)
    paths = (base_files.keys | head_files.keys).sort
    paths.filter_map do |path|
      base = base_files[path]
      head = head_files[path]
      next unless protected_path?(path, entry_content(base), entry_content(head))
      next if base == head

      Finding.new(path: path, message: change_message(base, head))
    end
  end

  def entry_content(entry)
    return entry[:content] if entry.is_a?(Hash)

    entry
  end

  def change_message(base, head)
    return 'protected file was added' if base.nil?
    return 'protected file was deleted' if head.nil?

    'protected file was modified'
  end
end
