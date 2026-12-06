module G4
  # Values of run.rb's --tokenizer option. "default" is the classifier's
  # built-in pipeline: no tokenizer: argument is passed, so the run uses the
  # same code path as a run without the option. "ngram:MIN-MAX" is
  # Classifier::Tokenizer::NGram over Classifier::Tokenizer::Default.
  module TokenizerOption
    module_function

    DEFAULT = 'default'.freeze
    NGRAM = /\Angram:(\d+)-(\d+)\z/

    def error(name)
      return nil if name == DEFAULT

      match = NGRAM.match(name)
      return "Unknown --tokenizer #{name.inspect}; use default or ngram:MIN-MAX (for example ngram:1-2)" unless match

      min, max = match.captures.map { |n| Integer(n, 10) }
      "--tokenizer #{name}: need 1 <= MIN <= MAX" unless min.between?(1, max)
    end

    # Keyword arguments for a classifier constructor. Empty for the
    # default, so the published gem's constructors are called unchanged.
    def model_options(name)
      return {} if name.nil? || name == DEFAULT

      min, max = NGRAM.match(name).captures.map { |n| Integer(n, 10) }
      { tokenizer: Classifier::Tokenizer::NGram.new(range: [min, max]) }
    end

    # The Markdown environment row; none when --tokenizer was not given.
    def row(env)
      env.key?(:tokenizer) ? { 'Tokenizer' => label(env[:tokenizer]) } : {}
    end

    # How the results Markdown describes the tokenizer.
    def label(name)
      return "#{name} (the classifier's built-in pipeline)" if name == DEFAULT

      "#{name} (`Classifier::Tokenizer::NGram` over `Classifier::Tokenizer::Default`)"
    end

    # What the LSI matrix-size note counts.
    def term_unit(name)
      file_suffix(name) ? 'tokenizer terms' : 'stems'
    end

    # Suffix for results file names; nil keeps today's names.
    def file_suffix(name)
      return nil if name.nil? || name == DEFAULT

      "tokenizer-#{name.tr(':', '-')}"
    end
  end
end
