module G4
  # Thin adapters so every algorithm in the published gem is trained and
  # queried the same way. Each adapter maps the gem's category names back
  # to the dataset's labels. +options+ holds extra constructor keywords
  # (only tokenizer:, from --tokenizer); it is empty by default, so the
  # published gem's constructors are called exactly as before.
  module Models
    # Classifier::Bayes with its default settings.
    class Bayes
      def initialize(labels, _seed, **options)
        @names = labels.to_h { |label| [label.to_s.prepare_category_name.to_s, label] }
        @model = Classifier::Bayes.new(*labels, **options)
      end

      def train(rows)
        rows.each { |label, text| @model.train(label, text) }
      end

      def predict(text)
        @names[@model.classify(text)]
      end
    end

    # Classifier::LogisticRegression with its default settings. Its fit
    # shuffles with Kernel#rand, so the global generator is seeded first.
    class LogisticRegression < Bayes
      def initialize(labels, seed, **options)
        super
        @seed = seed
        @model = Classifier::LogisticRegression.new(*labels, **options)
      end

      def train(rows)
        super
        Kernel.srand(@seed)
        @model.fit
      end
    end

    # Classifier::LSI with default cutoffs. Items get unique keys so
    # duplicate messages are all indexed instead of overwriting each other.
    class LSI
      def initialize(_labels, _seed, **options)
        @model = Classifier::LSI.new(auto_rebuild: false, **options)
      end

      def train(rows)
        rows.each_with_index { |(label, text), i| @model.add_item("train-#{i}", label) { text } }
        @model.build_index
      end

      def predict(text)
        @model.classify(text)
      end
    end

    ALL = { 'bayes' => Bayes, 'logistic_regression' => LogisticRegression, 'lsi' => LSI }.freeze
  end
end
