# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'tmpdir'

require_relative '../../script/oracle_guard'

class OracleGuardTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_current_repository_does_not_change_protected_files_against_itself
    files = working_tree_oracle

    assert_empty OracleGuard.compare(files, files)
  end

  def test_live_resource_budget_edit_fails
    base = working_tree_oracle
    head = working_tree_oracle
    original = base['benchmarks/resource_budget.rb']
    value = original[/allocations:\s*([0-9_]+)/, 1]
    changed = original.sub("allocations: #{value}", "allocations: #{value.delete('_').to_i + 1}")
    head['benchmarks/resource_budget.rb'] = changed

    refute_nil value
    refute_equal original, changed
    assert_finding OracleGuard.compare(base, head), 'benchmarks/resource_budget.rb', /modified/
  end

  def test_cli_fails_when_the_adr_changes
    Dir.mktmpdir do |dir|
      write_tree(dir, working_tree_oracle)
      git(dir, 'init')
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'base')
      File.write(File.join(dir, OracleGuard::ADR_PATH), "changed\n")
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'change')

      output, status = Open3.capture2e(
        cli_env,
        'ruby', File.join(ROOT, 'script/oracle_guard.rb'),
        chdir: dir
      )

      refute_predicate status, :success?, output
      assert_match(/protected file was modified/, output)
      assert_match(/override check failed/, output)
    end
  end

  def test_cli_fails_when_rakelib_is_added_as_a_symlink
    Dir.mktmpdir do |dir|
      write_tree(dir, working_tree_oracle)
      git(dir, 'init')
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'base')
      FileUtils.mkdir_p(File.join(dir, 'tasks'))
      File.write(File.join(dir, 'tasks/bypass.rake'), "task :bypass\n")
      File.symlink('tasks', File.join(dir, 'rakelib'))
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'symlink')

      listing, status = Open3.capture2('git', '-C', dir, 'ls-tree', '-r', '--name-only', 'HEAD')

      assert_predicate status, :success?, listing
      assert_includes listing.split("\n"), 'rakelib'

      output, cli_status = Open3.capture2e(
        cli_env,
        'ruby', File.join(ROOT, 'script/oracle_guard.rb'),
        chdir: dir
      )

      refute_predicate cli_status, :success?, output
      assert_match(/rakelib: protected file was added/, output)
    end
  end

  def test_cli_passes_when_only_an_unrelated_file_changes
    Dir.mktmpdir do |dir|
      write_tree(dir, working_tree_oracle)
      File.write(File.join(dir, 'README.md'), "hello\n")
      git(dir, 'init')
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'base')
      File.write(File.join(dir, 'README.md'), "hello again\n")
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'docs')

      output, status = Open3.capture2e(
        cli_env,
        'ruby', File.join(ROOT, 'script/oracle_guard.rb'),
        chdir: dir
      )

      assert_predicate status, :success?, output
    end
  end

  private

  def cli_env
    {
      'ORACLE_GUARD_BASE' => 'HEAD~1',
      'ORACLE_GUARD_HEAD' => 'HEAD',
      'GITHUB_REPOSITORY' => nil,
      'GITHUB_TOKEN' => nil,
      'ORACLE_GUARD_PR_NUMBER' => nil
    }
  end

  def assert_finding(findings, path, pattern)
    match = findings.find { |finding| finding.path == path && finding.message.match?(pattern) }

    assert match, "expected #{path} #{pattern.inspect} in:\n#{findings.join("\n")}"
  end

  def working_tree_oracle
    files = {}
    Dir.chdir(ROOT) do
      paths = [
        OracleGuard::ADR_PATH,
        *OracleGuard::RAKEFILE_NAMES,
        *Dir['rakelib/**/*'],
        OracleGuard::RESOURCE_BUDGET_PATH,
        OracleGuard::CONTRACT_ROOT,
        *Dir['lib/classifier/contracts/**/*'],
        *Dir['test/property/**/*'],
        *Dir['test/verification/**/*'],
        *Dir['test/oracle_guard/**/*'],
        *Dir['.github/workflows/*.{yml,yaml}'],
        'script/oracle_guard.rb',
        *Dir['script/oracle_guard/**/*']
      ]
      paths.each do |path|
        files[path] = File.read(path) if File.file?(path)
      end
    end
    files
  end

  def write_tree(dir, files)
    files.each do |path, content|
      full = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, content)
    end
  end

  def git(dir, *)
    output, status = Open3.capture2e('git', *, chdir: dir)

    assert_predicate status, :success?, output
  end
end
