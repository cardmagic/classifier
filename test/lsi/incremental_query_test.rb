require_relative '../test_helper'
require 'rbconfig'
require 'tempfile'

class LSIIncrementalQueryTest < Minitest::Test
  DOCUMENTS = {
    c0: 'ruby programming language tutorial',
    c1: 'python programming language guide'
  }.freeze
  FRAMEWORK_DOCUMENT = 'ruby rails web framework'.freeze
  NEW_WORDS_DOCUMENT = 'javascript browser scripting frameworks'.freeze
  OVERLAP_DOCUMENT = 'ruby language guide'.freeze
  QUERY = 'ruby tutorial'.freeze
  WIDE_CUTOFF = 0.9
  LIB_DIR = File.expand_path('../../lib', __dir__)
  PROCESS_DEADLINE = 30.0

  CHILD_PROGRAM = <<~'RUBY'.freeze
    require 'json'
    require 'classifier'

    documents = { c0: 'ruby programming language tutorial', c1: 'python programming language guide',
                  c2: 'rails web framework ruby' }
    queries = ['ruby tutorial', 'python guide', 'web framework', 'ruby', 'unknown words here']

    build = lambda do |incremental, count, manual|
      index = Classifier::LSI.new(incremental: incremental, auto_rebuild: !manual)
      documents.first(count).each { |label, text| index.add(label => text) }
      index.build_index if manual
      index
    end
    answers = lambda do |index|
      queries.to_h do |query|
        [query, { 'classify' => index.classify(query), 'confidence' => index.classify_with_confidence(query),
                  'search' => index.search(query) }]
      end
    end

    cases = { 'two documents' => [2, false], 'three documents, manual build' => [3, true] }.map do |name, (count, manual)|
      { 'name' => name, 'incremental_active' => build.call(true, count, manual).incremental_enabled?,
        'incremental' => answers.call(build.call(true, count, manual)),
        'standard' => answers.call(build.call(false, count, manual)) }
    end
    puts "REPORT #{JSON.generate('backend' => Classifier::LSI.backend.to_s, 'cases' => cases)}"
  RUBY

  def self.spawn_child(backend)
    env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => backend == :ruby ? 'true' : nil }
    Tempfile.create('lsi-incremental-query') do |output|
      pid = Process.spawn(env, RbConfig.ruby, '-I', LIB_DIR, '-e', CHILD_PROGRAM, out: output.path, err: %i[child out])
      [wait_or_kill(pid), File.read(output.path)]
    end
  end

  def self.wait_or_kill(pid)
    stop_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + PROCESS_DEADLINE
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

  def self.native_built?
    env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => nil }
    probe = 'require "classifier"; print Classifier::LSI.backend'
    IO.popen(env, [RbConfig.ruby, '-I', LIB_DIR, '-e', probe], err: File::NULL, &:read) == 'native'
  end

  def test_two_documents_answer_non_indexed_queries_like_a_full_index
    each_backend do
      incremental = two_documents(incremental: true)
      reference = two_documents(incremental: false)

      assert_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, QUERY
    end
  end

  def test_manual_build_of_two_documents_answers_non_indexed_queries_like_a_full_index
    each_backend do
      incremental = manual_build(DOCUMENTS, incremental: true)
      reference = manual_build(DOCUMENTS, incremental: false)

      assert_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, QUERY
    end
  end

  def test_manual_build_of_three_documents_answers_non_indexed_queries_like_a_full_index
    documents = DOCUMENTS.merge(c2: FRAMEWORK_DOCUMENT)
    each_backend do
      incremental = manual_build(documents, incremental: true)
      reference = manual_build(documents, incremental: false)

      assert_predicate incremental, :incremental_enabled?
      assert_equal 2, incremental.instance_variable_get(:@u_matrix).column_size
      assert_same_answers reference, incremental, QUERY
    end
  end

  def test_more_documents_than_terms_answers_non_indexed_queries_like_a_full_index
    documents = { fruit: ['apple banana', 'apple apple'], yellow: 'banana banana banana' }
    each_backend do
      incremental = manual_build(documents, incremental: true)
      reference = manual_build(documents, incremental: false)

      assert_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, 'banana'
    end
  end

  def test_indexed_queries_answer_like_a_full_index
    documents = DOCUMENTS.merge(c2: FRAMEWORK_DOCUMENT)
    each_backend do
      incremental = manual_build(documents, incremental: true)
      reference = manual_build(documents, incremental: false)

      documents.each_value { |document| assert_same_answers reference, incremental, document }
    end
  end

  def test_highest_ranked_stems_match_a_full_index
    documents = { dog: 'dog dog dog puppy puppy bark', cat: 'cat cat purr', bird: 'bird bird bird bird sing dog' }
    each_backend do
      incremental = manual_build(documents, incremental: true)
      reference = manual_build(documents, incremental: false)

      documents.each_value do |document|
        assert_equal reference.highest_ranked_stems(document, 2), incremental.highest_ranked_stems(document, 2)
      end
    end
  end

  def test_highest_ranked_stems_after_an_incremental_update_match_a_full_index
    documents = { dog: 'dog dog dog puppy puppy bark', cat: 'cat cat purr', bird: 'bird bird bird bird sing dog' }
    update = 'bark bark dog cat'
    each_backend do
      incremental = manual_build(documents, incremental: true)
      incremental.add(dog: update)
      reference = manual_build(documents.merge(update: update), incremental: false)

      assert_predicate incremental, :incremental_enabled?
      assert_equal 3, incremental.instance_variable_get(:@u_matrix).column_size
      documents.each_value do |document|
        assert_equal reference.highest_ranked_stems(document, 2), incremental.highest_ranked_stems(document, 2)
      end
      assert_empty incremental.highest_ranked_stems(update, 2) - %i[bark dog cat]
    end
  end

  def test_incremental_build_does_not_assign_term_space_document_vectors
    each_backend do
      lsi = Classifier::LSI.new(incremental: true, auto_rebuild: false)
      lsi.add(**DOCUMENTS)
      %i[assign_native_ext_lsi_vectors assign_ruby_lsi_vectors].each do |name|
        lsi.define_singleton_method(name) { |*| raise "#{name} builds vectors that incremental mode discards" }
      end
      lsi.build_index

      assert_equal 2, lsi.instance_variable_get(:@items).values.first.lsi_vector.size
    end
  end

  def test_disabled_incremental_mode_answers_non_indexed_queries_like_a_full_index
    each_backend do
      incremental = two_documents(incremental: true)
      incremental.disable_incremental_mode!
      reference = two_documents(incremental: false)

      refute_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, QUERY
    end
  end

  def test_disabled_incremental_mode_keeps_highest_ranked_stems_of_a_full_index
    documents = { dog: 'dog dog dog puppy puppy bark', cat: 'cat cat purr', bird: 'bird bird bird bird sing dog' }
    each_backend do
      incremental = manual_build(documents, incremental: true)
      incremental.disable_incremental_mode!
      reference = manual_build(documents, incremental: false)

      documents.each_value do |document|
        assert_equal reference.highest_ranked_stems(document, 2), incremental.highest_ranked_stems(document, 2)
      end
    end
  end

  def test_disable_incremental_mode_waits_for_the_index_lock
    lsi = two_documents(incremental: true)
    disabler = nil
    lsi.synchronize do
      disabler = Thread.new { lsi.disable_incremental_mode! }

      assert_nil disabler.join(0.2)
      assert_predicate lsi, :incremental_enabled?
    end
    disabler.join(5)

    refute_predicate lsi, :incremental_enabled?
  end

  def test_marshal_dump_waits_for_the_index_lock
    lsi = two_documents(incremental: true)
    dumper = nil
    lsi.synchronize do
      dumper = Thread.new { Marshal.dump(lsi) }

      assert_nil dumper.join(0.2)
    end

    assert_kind_of String, dumper.value
  end

  def test_marshal_copy_answers_non_indexed_queries_like_a_full_index
    each_backend do
      incremental = two_documents(incremental: true)
      copy = Marshal.load(Marshal.dump(incremental))
      reference = two_documents(incremental: false)

      assert_same_answers reference, copy, QUERY
      assert_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, QUERY
    end
  end

  def test_marshal_copy_and_disabled_mode_after_an_incremental_update_answer_queries
    expected = [DOCUMENTS[:c0], OVERLAP_DOCUMENT, DOCUMENTS[:c1]]
    each_backend do
      incremental = two_documents(incremental: true)
      incremental.add(c2: OVERLAP_DOCUMENT)
      copy = Marshal.load(Marshal.dump(incremental))
      incremental.disable_incremental_mode!

      [copy, incremental].each do |lsi|
        assert_equal 'c0', lsi.classify(QUERY)
        assert_equal expected, lsi.search(QUERY)
      end
    end
  end

  def test_native_backend_projects_documents_with_native_products
    skip 'native extension not available' unless defined?(Classifier::Linalg::Matrix)

    with_backend(:native) do
      lsi = Classifier::LSI.new(incremental: true, auto_rebuild: false)
      lsi.add(**DOCUMENTS)
      lsi.define_singleton_method(:assign_lsi_vector_incremental) { |*| raise 'projects one document in Ruby' }
      lsi.build_index
      lsi.instance_variable_get(:@u_matrix).define_singleton_method(:*) { |*| raise 'multiplies U in Ruby' }

      Marshal.dump(lsi)
      lsi.disable_incremental_mode!

      assert_equal 6, lsi.instance_variable_get(:@items).values.first.lsi_vector.size
    end
  end

  def test_new_words_disable_incremental_mode_and_keep_full_index_answers
    each_backend do
      incremental = two_documents(incremental: true)
      incremental.add(c2: NEW_WORDS_DOCUMENT)
      reference = two_documents(incremental: false)
      reference.add(c2: NEW_WORDS_DOCUMENT)

      refute_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, QUERY
    end
  end

  def test_ten_documents_added_one_by_one_keep_full_index_answers
    each_backend do
      incremental = ten_documents(incremental: true)
      reference = ten_documents(incremental: false)

      refute_predicate incremental, :incremental_enabled?
      assert_same_answers reference, incremental, 'topic1 words'
    end
  end

  def test_incremental_update_with_overlapping_words_answers_non_indexed_queries
    each_backend do
      incremental = two_documents(incremental: true)
      incremental.add(c2: OVERLAP_DOCUMENT)

      assert_predicate incremental, :incremental_enabled?
      assert_equal 3, incremental.instance_variable_get(:@u_matrix).column_size
      assert_equal 'c0', incremental.classify(QUERY)
      assert_equal 'c0', incremental.classify_with_confidence(QUERY).first
      assert_equal [DOCUMENTS[:c0], OVERLAP_DOCUMENT, DOCUMENTS[:c1]], incremental.search(QUERY)
    end
  end

  def test_pure_ruby_incremental_index_answers_like_a_standard_index_in_a_deadline_process
    assert_child_matches_standard_index(:ruby)
  end

  def test_native_incremental_index_answers_like_a_standard_index_in_a_deadline_process
    skip 'native extension is not built' unless self.class.native_built?

    assert_child_matches_standard_index(:native)
  end

  private

  def assert_child_matches_standard_index(backend)
    status, text = self.class.spawn_child(backend)

    refute_nil status, "child Ruby (#{backend}) did not finish in #{PROCESS_DEADLINE} s and was killed"
    assert_predicate status, :success?, "child Ruby (#{backend}) failed:\n#{text}"
    report = JSON.parse(text[/^REPORT (.*)$/, 1])

    assert_equal backend.to_s, report['backend']
    report['cases'].each { |result| assert_child_case_matches_standard(backend, result) }
  end

  def assert_child_case_matches_standard(backend, result)
    label = "#{backend} #{result['name']}"

    assert result['incremental_active'], "incremental mode is not active: #{label}"
    result['standard'].each do |query, expected|
      actual = result['incremental'].fetch(query)

      message = "#{label}, query #{query.inspect}"

      assert_same_label expected['classify'], actual['classify'], message
      assert_equal expected['search'], actual['search'], message
      assert_same_label expected['confidence'].first, actual['confidence'].first, message
      assert_in_delta expected['confidence'].last.to_f, actual['confidence'].last.to_f, 1e-6, message
    end
  end

  def assert_same_label(expected, actual, message)
    if expected.nil?
      assert_nil actual, message
    else
      assert_equal expected, actual, message
    end
  end

  def each_backend
    backends = defined?(Classifier::Linalg::Matrix) ? %i[native ruby] : %i[ruby]
    previous = Classifier::LSI.backend
    backends.each do |backend|
      Classifier::LSI.backend = backend
      yield
    end
  ensure
    Classifier::LSI.backend = previous
  end

  def with_backend(backend)
    previous = Classifier::LSI.backend
    Classifier::LSI.backend = backend
    yield
  ensure
    Classifier::LSI.backend = previous
  end

  def two_documents(incremental:)
    lsi = Classifier::LSI.new(incremental: incremental)
    lsi.add(**DOCUMENTS)
    lsi
  end

  def manual_build(documents, incremental:)
    lsi = Classifier::LSI.new(incremental: incremental, auto_rebuild: false)
    lsi.add(**documents)
    lsi.build_index
    lsi
  end

  def ten_documents(incremental:)
    lsi = Classifier::LSI.new(incremental: incremental)
    10.times { |index| lsi.add_item("topic#{index} shared words number#{index}", "c#{index % 3}") }
    lsi
  end

  def assert_same_answers(reference, incremental, query)
    message = "backend #{Classifier::LSI.backend}, query #{query.inspect}"

    assert_equal reference.classify(query), incremental.classify(query), message
    assert_equal reference.search(query), incremental.search(query), message
    [LSIIncrementalQueryTest::WIDE_CUTOFF, 0.3].each do |cutoff|
      expected_label, expected_confidence = reference.classify_with_confidence(query, cutoff)
      label, confidence = incremental.classify_with_confidence(query, cutoff)

      assert_equal expected_label, label, message
      assert_in_delta expected_confidence, confidence, 1e-6, message
    end
  end
end
