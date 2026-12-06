# frozen_string_literal: true

# Generates the default-tokenizer fixtures used by test/tokenizer/default_fixtures_test.rb.
#
# The expected values were generated from the code at master cf422d7, before
# Classifier::Tokenizer existed, and must not be regenerated from later code:
# they prove the default tokenization path is unchanged.
#
#   # 1. Models saved by the published 2.7.2 gem (gem install classifier -v 2.7.2):
#   GEM_HOME=/tmp/gem272 ruby test/fixtures/default_tokenizer/generate.rb legacy
#   GEM_HOME=/tmp/gem272 NATIVE_VECTOR=true ruby test/fixtures/default_tokenizer/generate.rb legacy
#   # 2. Expected values from this checkout (native, then pure Ruby backend):
#   ruby -Ilib test/fixtures/default_tokenizer/generate.rb expected
#   NATIVE_VECTOR=true ruby -Ilib test/fixtures/default_tokenizer/generate.rb expected

require 'fileutils'
require 'json'
require_relative 'corpus'

module DefaultTokenizerFixtures # rubocop:disable Metrics/ModuleLength
  DIR = __dir__

  module_function

  def backend
    Classifier::LSI.backend.to_s
  end

  def pairs(hash)
    hash.map { |key, value| [key.to_s, value] }
  end

  def write(name, content)
    File.binwrite(File.join(DIR, name), content)
  end

  def bayes(**options)
    classifier = Classifier::Bayes.new(*CATEGORIES, **options)
    TRAINING.each { |category, texts| texts.each { |text| classifier.train(category, text) } }
    classifier
  end

  def logistic_regression(**options)
    classifier = Classifier::LogisticRegression.new(*CATEGORIES, **options)
    TRAINING.each { |category, texts| texts.each { |text| classifier.train(category, text) } }
    Kernel.srand(SEED)
    classifier.fit
    classifier
  end

  def lsi(**options)
    lsi = Classifier::LSI.new(auto_rebuild: false, **options)
    TRAINING.each { |category, texts| texts.each { |text| lsi.add_item(text, category) } }
    lsi.build_index
    lsi
  end

  def knn(**options)
    knn = Classifier::KNN.new(k: 3, **options)
    TRAINING.each { |category, texts| knn.add(category => texts) }
    knn
  end

  def tfidf(**options)
    Classifier::TFIDF.new(**options).tap { |t| t.fit(TRAINING.values.flatten) }
  end

  def scores(models)
    {
      'bayes' => QUERIES.map do |q|
        { 'classify' => models[:bayes].classify(q), 'classifications' => pairs(models[:bayes].classifications(q)) }
      end,
      'logistic_regression' => QUERIES.map do |q|
        lr = models[:logistic_regression]
        { 'classify' => lr.classify(q), 'classifications' => pairs(lr.classifications(q)), 'probabilities' => pairs(lr.probabilities(q)) }
      end,
      'lsi' => QUERIES.map do |q|
        lsi = models[:lsi]
        confidence = lsi.classify_with_confidence(q)
        { 'classify' => lsi.classify(q)&.to_s, 'vote' => pairs(lsi.vote(q)), 'confidence' => [confidence[0]&.to_s, confidence[1]],
          'search' => lsi.search(q, 3), 'find_related' => lsi.find_related(q, 3) }
      end,
      'knn' => QUERIES.map do |q|
        result = models[:knn].classify_with_neighbors(q)
        { 'classify' => models[:knn].classify(q), 'category' => result[:category]&.to_s, 'confidence' => result[:confidence],
          'neighbors' => result[:neighbors].map { |n| [n[:item], n[:category].to_s, n[:similarity]] }, 'votes' => pairs(result[:votes]) }
      end,
      'tfidf' => QUERIES.map { |q| pairs(models[:tfidf].transform(q)) }
    }
  end

  def tokens
    [3, 2, 1, 5].flat_map do |min|
      TOKEN_CORPUS.map do |text|
        { 'text' => text, 'min_word_length' => min, 'word_hash' => pairs(text.word_hash(min)),
          'clean_word_hash' => pairs(text.clean_word_hash(min)), 'stem_to_word_hash' => pairs(text.stem_to_word_hash(min)) }
      end
    end
  end

  def legacy
    require 'classifier'
    models = { bayes: bayes, logistic_regression: logistic_regression, lsi: lsi, knn: knn, tfidf: tfidf }
    dir = File.join(DIR, 'legacy-2.7.2')
    FileUtils.mkdir_p(dir)
    models.each do |name, model|
      File.binwrite(File.join(dir, "#{name}.json"), model.to_json) if backend == 'ruby'
      File.binwrite(File.join(dir, "#{name}-#{backend}.marshal"), Marshal.dump(model))
    end
    File.binwrite(File.join(dir, "VERSION-#{backend}"), "#{Classifier::VERSION} #{RUBY_DESCRIPTION}\n")
  end

  def model_classes
    { bayes: Classifier::Bayes, logistic_regression: Classifier::LogisticRegression, lsi: Classifier::LSI,
      knn: Classifier::KNN, tfidf: Classifier::TFIDF }
  end

  def legacy_scores
    dir = File.join(DIR, 'legacy-2.7.2')
    from_json = model_classes.to_h do |name, klass|
      [name, klass.from_json(File.read(File.join(dir, "#{name}.json")))]
    end
    from_marshal = model_classes.to_h do |name, _klass|
      [name, Marshal.load(File.binread(File.join(dir, "#{name}-#{backend}.marshal")))]
    end
    { 'json' => scores(from_json), 'marshal' => scores(from_marshal) }
  end

  def expected
    require 'classifier'
    models = { bayes: bayes, logistic_regression: logistic_regression, lsi: lsi, knn: knn, tfidf: tfidf }
    write('tokens.json', "#{JSON.pretty_generate(tokens)}\n") if backend == 'native'
    write("scores-#{backend}.json", "#{JSON.pretty_generate(scores(models))}\n")
    write("legacy-scores-#{backend}.json", "#{JSON.pretty_generate(legacy_scores)}\n")
    models.each { |name, model| write("to_json-#{name}-#{backend}.json", model.to_json) }
  end
end

DefaultTokenizerFixtures.public_send(ARGV.fetch(0)) if $PROGRAM_NAME == __FILE__
