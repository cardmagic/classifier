require_relative '../test_helper'
require 'rbconfig'
require 'tempfile'

class IncrementalEmptyVocabularyTest < Minitest::Test
  LIB_DIR = File.expand_path('../../lib', __dir__)
  PROCESS_DEADLINE = 30.0
  PROBE_DEADLINE = 10.0

  SKIP_WORD_PAIR = ['the and of', 'to is in'].freeze
  EMPTY_VOCABULARY_PAIRS = [SKIP_WORD_PAIR, [' ', '  '], ['ab cd', 'ef gh']].freeze
  BUILDS = %w[add build_index].freeze
  QUERIES = ['the and of', 'ruby', ''].freeze
  OUTSIDE_QUERIES = ['ruby', ''].freeze
  SKIP_WORD_PAIR_ANSWER = {
    'classify' => 'a',
    'classify_with_confidence' => [nil, nil],
    'search' => ['to is in', 'the and of']
  }.freeze

  CHILD_PROGRAM = <<~'RUBY'.freeze
    require 'json'
    require 'classifier'

    def outcome
      yield
    rescue StandardError => e
      { 'error' => e.class.name }
    end

    def build_lsi(pair, build, options)
      index = Classifier::LSI.new(**options, auto_rebuild: build == 'add')
      index.add(a: pair[0], b: pair[1])
      index.build_index if build == 'build_index'
      index
    end

    def answers(index, queries)
      queries.to_h do |query|
        [query, {
          'classify' => outcome { index.classify(query) },
          'classify_with_confidence' => outcome { index.classify_with_confidence(query) },
          'search' => outcome { index.search(query) }
        }]
      end
    end

    pairs, builds, queries = JSON.parse(ARGV.fetch(0)).values_at('pairs', 'builds', 'queries')
    cases = pairs.product(builds).map do |pair, build|
      case_queries = [pair[0], *queries].uniq
      {
        'pair' => pair,
        'build' => build,
        'incremental' => answers(build_lsi(pair, build, { incremental: true }), case_queries),
        'standard' => answers(build_lsi(pair, build, {}), case_queries)
      }
    end
    puts "REPORT #{JSON.generate('backend' => Classifier::LSI.backend.to_s, 'cases' => cases)}"
  RUBY

  PROBE_PROGRAM = <<~'RUBY'.freeze
    require 'classifier'

    Classifier::LSI.new.add(a: 'the and of', b: 'to is in')
    puts "REPORT #{Classifier::LSI.backend}"
  RUBY

  def test_pure_ruby_incremental_index_answers_queries_outside_the_index
    OUTSIDE_QUERIES.each do |query|
      assert_equal SKIP_WORD_PAIR_ANSWER, incremental_answer(:ruby, 'add', query), "query #{query.inspect}"
    end
  end

  def test_pure_ruby_incremental_index_built_by_build_index_answers_queries_outside_the_index
    OUTSIDE_QUERIES.each do |query|
      assert_equal SKIP_WORD_PAIR_ANSWER, incremental_answer(:ruby, 'build_index', query), "query #{query.inspect}"
    end
  end

  def test_pure_ruby_incremental_index_keeps_indexed_item_answers
    BUILDS.each do |build|
      assert_equal SKIP_WORD_PAIR_ANSWER, incremental_answer(:ruby, build, 'the and of'), "build #{build}"
    end
  end

  def test_pure_ruby_incremental_index_answers_like_a_standard_index
    assert_incremental_matches_standard(:ruby)
  end

  def test_native_incremental_index_answers_like_a_standard_index
    assert_incremental_matches_standard(:native)
  end

  def test_native_incremental_index_answers_like_pure_ruby
    native = report(:native)['cases'].map { |result| result.slice('pair', 'build', 'incremental') }
    ruby = report(:ruby)['cases'].map { |result| result.slice('pair', 'build', 'incremental') }

    native.each { |result| assert_empty raised(result['incremental']), "native #{result['pair'].inspect} #{result['build']}" }
    assert_equal ruby, native
  end

  def test_child_output_keeps_stdout_and_stderr
    program = "$stdout.write('o' * 100_000); $stdout.flush; warn 'stderr line'"
    _, text = self.class.spawn_child(:ruby, program, [], PROCESS_DEADLINE)

    assert_includes text, 'o' * 100_000
    assert_includes text, 'stderr line'
  end

  class << self
    def reports
      @reports ||= {}
    end

    def native_built?
      return @native_built unless @native_built.nil?

      env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => nil }
      probe = 'require "classifier"; print Classifier::LSI.backend'
      output = IO.popen(env, [RbConfig.ruby, '-I', LIB_DIR, '-e', probe], err: File::NULL, &:read)
      @native_built = output == 'native'
    end

    def native_empty_vocabulary_build_returns?
      return @native_build_returns unless @native_build_returns.nil?

      status, = spawn_child(:native, PROBE_PROGRAM, [], PROBE_DEADLINE)
      @native_build_returns = status&.success? == true
    end

    def spawn_child(backend, program, arguments, deadline)
      env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => backend == :ruby ? 'true' : nil }
      Tempfile.create('lsi-incremental-empty-vocabulary') do |output|
        pid = Process.spawn(env, RbConfig.ruby, '-I', LIB_DIR, '-e', program, '--', *arguments,
                            out: output.path, err: %i[child out])
        [wait_or_kill(pid, deadline), File.read(output.path)]
      end
    end

    def wait_or_kill(pid, deadline)
      stop_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + deadline
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= stop_at

        sleep 0.05
      end
      Process.kill(:KILL, pid)
      Process.wait(pid)
      nil
    end
  end

  private

  def incremental_answer(backend, build, query)
    result = report(backend)['cases'].find { |entry| entry['pair'] == SKIP_WORD_PAIR && entry['build'] == build }
    result['incremental'][query]
  end

  def assert_incremental_matches_standard(backend)
    report(backend)['cases'].each do |result|
      label = "#{backend} #{result['pair'].inspect} #{result['build']}"

      assert_empty raised(result['standard']), "standard index raised: #{label}"
      assert_equal result['standard'], result['incremental'], label
    end
  end

  def raised(answers)
    answers.values.flat_map(&:values).grep(Hash)
  end

  def report(backend)
    require_backend(backend)
    self.class.reports[backend] ||= run_child(backend)
  end

  def require_backend(backend)
    return if backend == :ruby

    skip 'native extension is not built' unless self.class.native_built?
    skip 'native SVD hangs on an empty vocabulary (#243)' unless self.class.native_empty_vocabulary_build_returns?
  end

  def run_child(backend)
    arguments = [JSON.generate('pairs' => EMPTY_VOCABULARY_PAIRS, 'builds' => BUILDS, 'queries' => QUERIES)]
    status, text = self.class.spawn_child(backend, CHILD_PROGRAM, arguments, PROCESS_DEADLINE)

    refute_nil status, "child Ruby (#{backend}) did not finish in #{PROCESS_DEADLINE} s and was killed"
    assert_predicate status, :success?, "child Ruby (#{backend}) failed:\n#{text}"
    report = JSON.parse(text[/^REPORT (.*)$/, 1])

    assert_equal backend.to_s, report['backend']
    report
  end
end
