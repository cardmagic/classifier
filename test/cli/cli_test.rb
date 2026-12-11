require_relative '../test_helper'
require 'classifier/cli'
require 'open3'

class CLITest < Minitest::Test
  UNTRAINED_BAYES_MESSAGE = 'Bayes classifier has no training data. Train at least one document.'.freeze

  def setup
    @tmpdir = Dir.mktmpdir
    @model_path = File.join(@tmpdir, 'classifier.json')
  end

  def teardown
    FileUtils.remove_entry(@tmpdir) if @tmpdir && File.exist?(@tmpdir)
  end

  # Helper to run CLI and capture output
  def run_cli(*args, stdin: nil)
    cli = Classifier::CLI.new(args, stdin: stdin)
    cli.run
  end

  # Helper to create a trained model for testing
  def create_trained_bayes_model
    run_cli('train', 'spam', '-f', @model_path, stdin: "buy now\nfree money\nlimited offer")
    run_cli('train', 'ham', '-f', @model_path, stdin: "hello friend\nmeeting tomorrow\nproject update")
  end

  #
  # Version and Help
  #
  def test_version_flag
    result = run_cli('-v')

    assert_match(/\d+\.\d+\.\d+/, result[:output])
    assert_equal 0, result[:exit_code]
  end

  def test_help_flag
    result = run_cli('-h')

    assert_match(/usage:/i, result[:output])
    assert_match(/train/, result[:output])
    assert_match(/classify/i, result[:output])
    assert_equal 0, result[:exit_code]
  end

  def test_getting_started_when_no_model_and_no_args
    result = run_cli('-f', @model_path)

    assert_match(/Get started by training/, result[:output])
    assert_match(/classifier train spam/, result[:output])
    assert_match(/classifier --help/, result[:output])
    assert_equal 0, result[:exit_code]
    assert_empty result[:error]
  end

  #
  # Train Command
  #
  def test_train_from_stdin
    result = run_cli('train', 'spam', '-f', @model_path, stdin: "buy now\nfree money")

    assert_equal 0, result[:exit_code]
    assert_path_exists @model_path
  end

  def test_train_from_file
    corpus_file = File.join(@tmpdir, 'spam.txt')
    File.write(corpus_file, "buy now\nfree money\nlimited offer")

    result = run_cli('train', 'spam', '-f', @model_path, corpus_file)

    assert_equal 0, result[:exit_code]
    assert_path_exists @model_path
  end

  def test_train_multiple_files
    file1 = File.join(@tmpdir, 'spam1.txt')
    file2 = File.join(@tmpdir, 'spam2.txt')
    File.write(file1, 'buy now')
    File.write(file2, 'free money')

    result = run_cli('train', 'spam', '-f', @model_path, file1, file2)

    assert_equal 0, result[:exit_code]
  end

  def test_train_requires_category
    result = run_cli('train', '-f', @model_path)

    assert_equal 2, result[:exit_code]
    assert_match(/category/i, result[:error])
  end

  def test_train_multiple_categories
    run_cli('train', 'spam', '-f', @model_path, stdin: 'buy now')
    result = run_cli('train', 'ham', '-f', @model_path, stdin: 'hello friend')

    assert_equal 0, result[:exit_code]

    # Verify both categories exist
    result = run_cli('info', '-f', @model_path)
    info = JSON.parse(result[:output])

    assert_includes info['categories'], 'Spam'
    assert_includes info['categories'], 'Ham'
  end

  def test_train_same_lowercase_category_twice_keeps_earlier_words
    first = run_cli('train', 'positive', '-f', @model_path, stdin: 'great awesome')
    second = run_cli('train', 'positive', '-f', @model_path, stdin: 'wonderful lovely')

    assert_equal 0, first[:exit_code]
    assert_equal 0, second[:exit_code]
    assert_incremental_positive_training
  end

  def test_train_same_category_with_uppercase_name_keeps_earlier_words
    first = run_cli('train', 'positive', '-f', @model_path, stdin: 'great awesome')
    second = run_cli('train', 'POSITIVE', '-f', @model_path, stdin: 'wonderful lovely')

    assert_equal 0, first[:exit_code]
    assert_equal 0, second[:exit_code]
    assert_incremental_positive_training
  end

  def test_train_same_category_from_files_across_runs_keeps_earlier_words
    file1 = File.join(@tmpdir, 'first.txt')
    file2 = File.join(@tmpdir, 'second.txt')
    File.write(file1, 'great awesome')
    File.write(file2, 'wonderful lovely')

    first = run_cli('train', 'positive', '-f', @model_path, file1)
    second = run_cli('train', 'positive', '-f', @model_path, file2)

    assert_equal 0, first[:exit_code]
    assert_equal 0, second[:exit_code]
    assert_incremental_positive_training
  end

  def test_train_two_files_in_one_command_still_accumulates
    file1 = File.join(@tmpdir, 'first.txt')
    file2 = File.join(@tmpdir, 'second.txt')
    File.write(file1, 'great awesome')
    File.write(file2, 'wonderful lovely')

    result = run_cli('train', 'positive', '-f', @model_path, file1, file2)

    assert_equal 0, result[:exit_code]
    assert_incremental_positive_training
  end

  #
  # Classify Command (Default Action)
  #
  def test_classify_text_argument
    create_trained_bayes_model

    result = run_cli('buy now free money', '-f', @model_path)

    assert_equal 0, result[:exit_code]
    assert_equal 'spam', result[:output].strip.downcase
  end

  def test_classify_from_stdin
    create_trained_bayes_model

    result = run_cli('-f', @model_path, stdin: 'buy now free money')

    assert_equal 0, result[:exit_code]
    assert_equal 'spam', result[:output].strip.downcase
  end

  def test_classify_multiple_lines_from_stdin
    create_trained_bayes_model

    result = run_cli('-f', @model_path, stdin: "buy now\nmeeting tomorrow")
    lines = result[:output].strip.split("\n").map(&:downcase)

    assert_equal 2, lines.size
    assert_equal 'spam', lines[0]
    assert_equal 'ham', lines[1]
  end

  def test_classify_with_probabilities
    create_trained_bayes_model

    result = run_cli('-p', 'buy now free money', '-f', @model_path)

    assert_equal 0, result[:exit_code]
    assert_match(/spam:\d+\.\d+/, result[:output].downcase)
    assert_match(/ham:\d+\.\d+/, result[:output].downcase)
  end

  def test_classify_without_model_fails
    result = run_cli('some text', '-f', '/nonexistent/model.json')

    assert_equal 1, result[:exit_code]
    assert_match(/model|not found|exist/i, result[:error])
  end

  def test_classify_with_untrained_bayes_model_reports_not_fitted
    Classifier::Bayes.new('Spam', 'Ham').save_to_file(@model_path)

    [[], ['-p']].each do |flags|
      result = run_cli(*flags, '-f', @model_path, 'hello world')

      assert_equal 1, result[:exit_code], flags.inspect
      assert_equal "Error: #{UNTRAINED_BAYES_MESSAGE}", result[:error], flags.inspect
      assert_empty result[:output], flags.inspect
    end
  end

  def test_executable_with_untrained_bayes_model_prints_no_backtrace
    Classifier::Bayes.new('Spam', 'Ham').save_to_file(@model_path)
    executable = File.expand_path('../../exe/classifier', __dir__)
    lib = File.expand_path('../../lib', __dir__)
    env = { 'SUPPRESS_LSI_WARNING' => 'true' }

    out, err, status = Open3.capture3(env, RbConfig.ruby, '-I', lib, executable, '-f', @model_path, 'hello world')

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_equal "Error: #{UNTRAINED_BAYES_MESSAGE}", err.lines.last.chomp
    refute_match(/\.rb:\d+:in /, err)
  end

  #
  # Info Command
  #
  def test_info_shows_model_details
    create_trained_bayes_model

    result = run_cli('info', '-f', @model_path)

    assert_equal 0, result[:exit_code]
    info = JSON.parse(result[:output])

    assert_equal 'bayes', info['type']
    assert_includes info['categories'], 'Spam'
    assert_includes info['categories'], 'Ham'
    assert_operator info['category_stats']['Spam']['unique_words'], :>, 0
    assert_operator info['category_stats']['Ham']['unique_words'], :>, 0
  end

  def test_info_without_model_fails
    result = run_cli('info', '-f', '/nonexistent/model.json')

    assert_equal 1, result[:exit_code]
  end

  def test_info_reports_knn_document_count
    run_cli('-m', 'knn', 'train', 'spam', '-f', @model_path, stdin: 'buy cheap pills now')
    result = run_cli('-m', 'knn', 'train', 'ham', '-f', @model_path, stdin: 'meeting agenda for tomorrow')

    assert_equal 0, result[:exit_code]

    result = run_cli('info', '-f', @model_path)

    assert_equal 0, result[:exit_code]
    info = JSON.parse(result[:output])

    assert_equal 'knn', info['type']
    assert_equal 2, info['documents']
    assert_includes info['categories'], 'spam'
    assert_includes info['categories'], 'ham'
  end

  #
  # Classifier Types
  #
  def test_train_with_lsi_type
    result = run_cli('-m', 'lsi', 'train', 'tech', '-f', @model_path, stdin: 'ruby programming language')

    assert_equal 0, result[:exit_code]

    result = run_cli('info', '-f', @model_path)
    info = JSON.parse(result[:output])

    assert_equal 'lsi', info['type']
  end

  def test_train_with_knn_type
    result = run_cli('-m', 'knn', 'train', 'tech', '-f', @model_path, stdin: 'ruby programming language')

    assert_equal 0, result[:exit_code]

    result = run_cli('info', '-f', @model_path)
    info = JSON.parse(result[:output])

    assert_equal 'knn', info['type']
  end

  def test_train_with_lr_type
    result = run_cli('-m', 'lr', 'train', 'tech', '-f', @model_path, stdin: 'ruby programming language')

    assert_equal 0, result[:exit_code]

    result = run_cli('info', '-f', @model_path)
    info = JSON.parse(result[:output])

    assert_equal 'logistic_regression', info['type']
  end

  def test_invalid_classifier_type
    result = run_cli('-m', 'invalid', 'train', 'spam', '-f', @model_path, stdin: 'test')

    assert_equal 2, result[:exit_code]
    assert_match(/invalid|unknown|type/i, result[:error])
  end

  #
  # KNN Options
  #
  def test_knn_with_k_option
    run_cli('-m', 'knn', '-k', '3', 'train', 'tech', '-f', @model_path, stdin: 'ruby programming')
    run_cli('-m', 'knn', 'train', 'sports', '-f', @model_path, stdin: 'football soccer')

    result = run_cli('-m', 'knn', '-k', '3', 'ruby code', '-f', @model_path)

    assert_equal 0, result[:exit_code]
  end

  #
  # Environment Variables
  #
  def test_model_from_environment_variable
    create_trained_bayes_model

    ENV['CLASSIFIER_MODEL'] = @model_path
    result = run_cli('buy now free money')

    assert_equal 0, result[:exit_code]
    assert_equal 'spam', result[:output].strip.downcase
  ensure
    ENV.delete('CLASSIFIER_MODEL')
  end

  def test_type_from_environment_variable
    ENV['CLASSIFIER_TYPE'] = 'lsi'
    ENV['CLASSIFIER_MODEL'] = @model_path

    result = run_cli('train', 'tech', stdin: 'programming code')

    assert_equal 0, result[:exit_code]

    result = run_cli('info')
    info = JSON.parse(result[:output])

    assert_equal 'lsi', info['type']
  ensure
    ENV.delete('CLASSIFIER_TYPE')
    ENV.delete('CLASSIFIER_MODEL')
  end

  #
  # Quiet Mode
  #
  def test_quiet_mode_minimal_output
    create_trained_bayes_model

    result = run_cli('-q', 'buy now', '-f', @model_path)

    assert_equal 0, result[:exit_code]
    # Quiet mode should just output the category, nothing else
    assert_equal 'spam', result[:output].strip.downcase
  end

  private

  def assert_incremental_positive_training
    data = JSON.parse(File.read(@model_path))
    words = data['categories']['Positive']

    assert_equal({ 'awesom' => 1, 'great' => 1, 'love' => 1, 'wonder' => 1 }, words)
    assert_equal 4, data['total_words']
    assert_equal 2, data['category_counts']['Positive']
    assert_equal 4, data['category_word_count']['Positive']

    info = JSON.parse(run_cli('info', '-f', @model_path)[:output])
    stats = info['category_stats']['Positive']

    assert_equal 4, stats['unique_words']
    assert_equal 4, stats['total_words']
  end
end
