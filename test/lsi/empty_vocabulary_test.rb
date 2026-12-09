require_relative '../test_helper'
require 'rbconfig'
require 'tempfile'

# Regression tests for #243: on the native backend, building an LSI index whose
# vocabulary is empty (every document is skip words, short words, punctuation,
# or whitespace) used to hang inside the C SVD. Timeout.timeout cannot interrupt
# a loop stuck in C, so every case runs in a child Ruby process that is killed
# with SIGKILL at a deadline. A regression fails the test instead of hanging CI.
class EmptyVocabularyTest < Minitest::Test
  LIB_DIR = File.expand_path('../../lib', __dir__)
  CALL_LIMIT = 5.0 # seconds the call under test may take
  PROCESS_DEADLINE = 30.0 # seconds before the child process is killed

  EMPTY_VOCABULARY_PAIRS = [
    ['the and of', 'to is in'],
    ['ab cd', 'ef gh'],
    [' ', '  '],
    ['...', '!!!']
  ].freeze

  QUERIES = ['the and of', 'ruby', ''].freeze

  # Child program: builds one LSI index and prints a JSON report of its state,
  # the elapsed time of the build, and the query results.
  CHILD_PROGRAM = <<~'RUBY'.freeze
    require 'json'
    require 'classifier'

    mode, first, second = ARGV
    report = { 'backend' => Classifier::LSI.backend.to_s }
    def outcome
      yield
    rescue StandardError => e
      { 'error' => e.class.name }
    end

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    lsi = case mode
          when 'add'
            Classifier::LSI.new.tap { |index| index.add(a: first, b: second) }
          when 'manual'
            Classifier::LSI.new(auto_rebuild: false).tap do |index|
              index.add(a: first, b: second)
              index.build_index
            end
          when 'incremental'
            Classifier::LSI.new(incremental: true).tap { |index| index.add(a: first, b: second) }
          end
    report['elapsed'] = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    report['singular_values'] = lsi.instance_variable_get(:@singular_values)
    report['vectors'] = lsi.instance_variable_get(:@items).to_h do |key, node|
      [key.to_s, [node.lsi_vector&.to_a, node.lsi_norm&.to_a]]
    end
    report['queries'] = ['the and of', 'ruby', ''].to_h do |query|
      [query, {
        'classify' => outcome { lsi.classify(query) },
        'classify_with_confidence' => outcome { lsi.classify_with_confidence(query) },
        'search' => outcome { lsi.search(query) }
      }]
    end
    puts "REPORT #{JSON.generate(report)}"
  RUBY

  # Child program: calls SV_decomp on a matrix with no columns or no rows.
  SVD_PROGRAM = <<~'RUBY'.freeze
    require 'json'
    require 'classifier'

    rows, cols = ARGV.map(&:to_i)
    native = Classifier::LSI.backend == :native
    base_rows = rows.zero? ? cols : rows
    empty_rows = Array.new(base_rows) { [] }
    matrix = native ? Classifier::Linalg::Matrix.alloc(*empty_rows) : Matrix.rows(empty_rows)
    matrix = matrix.trans if rows.zero?
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    u, v, s = matrix.SV_decomp
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    puts "REPORT #{JSON.generate('backend' => Classifier::LSI.backend.to_s, 'elapsed' => elapsed,
                                 'shape' => [matrix.row_size, matrix.column_size],
                                 'u' => [u.row_size, u.column_size], 'v' => [v.row_size, v.column_size],
                                 'singular_values' => s.to_a)}"
  RUBY

  def test_add_returns_on_native_backend
    EMPTY_VOCABULARY_PAIRS.each do |first, second|
      report = run_child(:native, CHILD_PROGRAM, 'add', first, second)

      assert_operator report['elapsed'], :<, CALL_LIMIT, "add(#{first.inspect}, #{second.inspect}) took too long"
    end
  end

  def test_manual_build_index_returns_on_native_backend
    report = run_child(:native, CHILD_PROGRAM, 'manual', 'the and of', 'to is in')

    assert_operator report['elapsed'], :<, CALL_LIMIT
  end

  def test_incremental_add_returns_on_native_backend
    report = run_child(:native, CHILD_PROGRAM, 'incremental', 'the and of', 'to is in')

    assert_operator report['elapsed'], :<, CALL_LIMIT
  end

  def test_pure_ruby_skip_word_index_results_are_pinned
    report = run_child(:ruby, CHILD_PROGRAM, 'add', 'the and of', 'to is in')

    assert_empty report['singular_values']
    assert_equal({ 'the and of' => [[], []], 'to is in' => [[], []] }, report['vectors'])
    QUERIES.each do |query|
      results = report['queries'][query]

      assert_equal 'a', results['classify'], "classify(#{query.inspect})"
      assert_equal [nil, nil], results['classify_with_confidence'], "classify_with_confidence(#{query.inspect})"
      assert_equal ['to is in', 'the and of'], results['search'], "search(#{query.inspect})"
    end
  end

  def test_native_results_match_pure_ruby
    cases = EMPTY_VOCABULARY_PAIRS.map { |pair| ['add', *pair] }
    cases << ['manual', 'the and of', 'to is in']
    cases << ['incremental', 'the and of', 'to is in']

    cases.each do |arguments|
      native = run_child(:native, CHILD_PROGRAM, *arguments)
      ruby = run_child(:ruby, CHILD_PROGRAM, *arguments)

      %w[singular_values vectors queries].each do |field|
        assert_equal ruby[field], native[field], "#{field} differs for #{arguments.inspect}"
      end
    end
  end

  def test_native_sv_decomp_on_empty_matrices_matches_pure_ruby
    [[2, 0], [1, 0], [0, 2]].each do |rows, cols|
      native = run_child(:native, SVD_PROGRAM, rows.to_s, cols.to_s)
      ruby = run_child(:ruby, SVD_PROGRAM, rows.to_s, cols.to_s)

      assert_equal [rows, cols], native['shape']
      assert_operator native['elapsed'], :<, CALL_LIMIT, "SV_decomp on #{rows}x#{cols} took too long"
      assert_empty native['singular_values']
      %w[singular_values u v].each do |field|
        assert_equal ruby[field], native[field], "#{field} differs for #{rows}x#{cols}"
      end
    end
  end

  def self.native_built?
    return @native_built unless @native_built.nil?

    env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => nil }
    probe = 'require "classifier"; print Classifier::LSI.backend'
    output = IO.popen(env, [RbConfig.ruby, '-I', LIB_DIR, '-e', probe], err: File::NULL, &:read)
    @native_built = output == 'native'
  end

  private

  # Runs program in a child Ruby on the given backend and returns its JSON report.
  # The child is killed with SIGKILL if it is still running at PROCESS_DEADLINE.
  def run_child(backend, program, *arguments)
    skip 'native extension is not built' if backend == :native && !self.class.native_built?

    status, text = spawn_child(backend, program, arguments)

    refute_nil status, "child Ruby (#{backend}, #{arguments.inspect}) did not finish in #{PROCESS_DEADLINE} s and was killed"
    assert_predicate status, :success?, "child Ruby (#{backend}, #{arguments.inspect}) failed:\n#{text}"
    report = JSON.parse(text[/^REPORT (.*)$/, 1])

    assert_equal backend.to_s, report['backend']
    report
  end

  def spawn_child(backend, program, arguments)
    env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => backend == :ruby ? 'true' : nil }
    Tempfile.create('lsi-empty-vocabulary') do |output|
      pid = Process.spawn(env, RbConfig.ruby, '-I', LIB_DIR, '-e', program, '--', *arguments,
                          out: output.path, err: output.path)
      [wait_or_kill(pid), File.read(output.path)]
    end
  end

  def wait_or_kill(pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + PROCESS_DEADLINE
    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      return status if status

      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.05
    end
    Process.kill(:KILL, pid)
    Process.wait(pid)
    nil
  end
end
