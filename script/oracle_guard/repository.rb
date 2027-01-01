# frozen_string_literal: true

require 'open3'

module OracleGuard
  module_function

  def load_git_tree(ref, repo_root)
    files = {}
    listing, status = Open3.capture2('git', '-C', repo_root, 'ls-tree', '-r', '-z', ref)
    raise "git ls-tree failed for #{ref}" unless status.success?

    listing.split("\0").each do |record|
      next if record.empty?

      meta, path = record.split("\t", 2)
      next if path.to_s.empty? || !loaded_path?(path)

      mode = meta.to_s.split(' ', 2).first
      content, show_status = Open3.capture2('git', '-C', repo_root, 'show', "#{ref}:#{path}")
      raise "git show failed for #{ref}:#{path}" unless show_status.success?

      files[path] = { mode: mode, content: content }
    end
    files
  end

  def git_merge_base(base, head, repo_root)
    output, status = Open3.capture2('git', '-C', repo_root, 'merge-base', base, head)
    raise "git merge-base failed for #{base} and #{head}" unless status.success?

    output.strip
  end

  def default_base(repo_root)
    %w[origin/master master].each do |ref|
      _out, status = Open3.capture2('git', '-C', repo_root, 'rev-parse', '--verify', ref)
      return ref if status.success?
    end
    raise 'could not determine a base ref; set ORACLE_GUARD_BASE'
  end
end
