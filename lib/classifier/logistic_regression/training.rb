# rbs_inline: enabled

module Classifier
  class LogisticRegression
    # Training data copied into arrays. Weights are one dense row per
    # category, indexed by the word columns in +index+. Sample +s+ owns
    # entries offsets[s]...offsets[s + 1] of +indices+ and +values+.
    class TrainingProblem
      attr_reader :index #: Hash[Symbol, Integer]
      attr_reader :weights #: Array[Array[Float]]
      attr_reader :bias #: Array[Float]
      attr_reader :offsets #: Array[Integer]
      attr_reader :indices #: Array[Integer]
      attr_reader :values #: Array[Float | Integer]
      attr_reader :labels #: Array[Integer]

      # @rbs (Hash[Symbol, Integer], Array[Array[Float]], Array[Float]) -> void
      def initialize(index, weights, bias)
        @index = index
        @weights = weights
        @bias = bias
        @offsets = [0]
        @indices = []
        @values = []
        @labels = []
      end

      # @rbs (Hash[Symbol, Float | Integer], Integer) -> void
      def add_sample(features, label)
        features.each do |word, value|
          @indices << @index.fetch(word)
          @values << value
        end
        @offsets << @indices.size
        @labels << label
      end

      # @rbs () -> Integer
      def samples
        @labels.size
      end
    end

    # Runs SGD epochs over a TrainingProblem in pure Ruby.
    class RubyTrainer
      # @rbs @problem: TrainingProblem
      # @rbs @weights: Array[Array[Float]]
      # @rbs @bias: Array[Float]

      attr_reader :weights #: Array[Array[Float]]
      attr_reader :bias #: Array[Float]

      # @rbs (TrainingProblem) -> void
      def initialize(problem)
        @problem = problem
        @weights = problem.weights
        @bias = problem.bias
      end

      # Visits the samples in +order+ and returns the summed cross-entropy
      # loss plus the L2 penalty of the updated weights.
      # @rbs (Array[Integer], Float, Float) -> Float
      def epoch(order, learning_rate, regularization)
        total_loss = 0.0
        order.each do |sample|
          probs = probabilities(sample)
          label = @problem.labels[sample]
          update(sample, probs, label, learning_rate, regularization)
          total_loss -= Math.log([probs[label], 1e-15].max)
        end
        total_loss + l2_penalty(regularization)
      end

      private

      # @rbs (Integer) -> Array[Float]
      def probabilities(sample)
        start = @problem.offsets[sample]
        stop = @problem.offsets[sample + 1]
        indices = @problem.indices
        values = @problem.values
        scores = Array.new(@weights.size) do |c|
          row = @weights[c]
          score = @bias[c]
          e = start
          while e < stop
            score += row[indices[e]] * values[e]
            e += 1
          end
          score
        end
        max_score = scores.max || 0.0
        exps = scores.map { |score| Math.exp(score - max_score) }
        sum = exps.sum.to_f
        exps.map { |value| (value / sum).to_f }
      end

      # @rbs (Integer, Array[Float], Integer, Float, Float) -> void
      def update(sample, probs, label, learning_rate, regularization)
        start = @problem.offsets[sample]
        stop = @problem.offsets[sample + 1]
        indices = @problem.indices
        values = @problem.values
        @weights.each_with_index do |row, c|
          error = probs[c] - (c == label ? 1.0 : 0.0)
          @bias[c] -= learning_rate * error
          e = start
          while e < stop
            word = indices[e]
            row[word] -= learning_rate * ((error * values[e]) + (regularization * row[word]))
            e += 1
          end
        end
      end

      # @rbs (Float) -> Float
      def l2_penalty(regularization)
        penalty = 0.0
        @weights.each do |row|
          row.each { |weight| penalty += 0.5 * regularization * weight * weight }
        end
        penalty
      end
    end

    # Runs SGD epochs over a TrainingProblem with the native extension.
    # Each epoch does the same arithmetic as RubyTrainer, in C.
    class NativeTrainer
      # @rbs @problem: TrainingProblem
      # @rbs @weights: Classifier::Linalg::Matrix
      # @rbs @bias: Classifier::Linalg::Matrix

      # @rbs (TrainingProblem) -> void
      def initialize(problem)
        @problem = problem
        @weights = Classifier::Linalg::Matrix.alloc(problem.weights)
        @bias = Classifier::Linalg::Matrix.alloc([problem.bias])
      end

      # @rbs (Array[Integer], Float, Float) -> Float
      def epoch(order, learning_rate, regularization)
        @weights.softmax_sgd_epoch(@bias, @problem.offsets, @problem.indices, @problem.values,
                                   @problem.labels, order, learning_rate.to_f, regularization.to_f)
      end

      # @rbs () -> Array[Array[Float]]
      def weights
        @weights.to_a
      end

      # @rbs () -> Array[Float]
      def bias
        @bias.to_a.first || []
      end
    end

    private_constant :TrainingProblem, :RubyTrainer, :NativeTrainer
  end
end
