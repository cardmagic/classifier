# A hand-rolled multinomial Naive Bayes classifier, written from scratch as
# the reference implementation compared in compare_naive_bayes.rb. Plain
# Ruby with no dependencies beyond the standard library.
#
# Tokenizer: downcase the text, then scan runs of ASCII letters (/ [a-z]+ /).
# Numbers, punctuation, and non-ASCII characters are dropped. There is no
# stemming and no stop-word removal, so unlike Classifier::Bayes (Porter
# stemmer plus CORPUS_SKIP_WORDS) and classifier-reborn (fast-stemmer), every
# remaining word is kept as it appears.
#
# Smoothing: Laplace (add-one). For class c and word w,
#   P(w | c) = (count(w, c) + 1) / (total_words(c) + vocabulary_size)
# where vocabulary_size is the number of distinct tokens seen in training and
# total_words(c) is the summed token count of class c. The class prior P(c) is
# the share of training documents that belong to c.
#
# Prediction sums log P(c) plus, over each token, log P(w | c), and returns the
# argmax class, so scores never underflow. Ties go to the first label given to
# new, which makes the result deterministic.
class HandrolledNaiveBayes
  def initialize(labels)
    @labels = labels.map(&:to_s)
    @word_counts = @labels.to_h { |label| [label, Hash.new(0)] }
    @class_words = Hash.new(0)
    @class_docs = Hash.new(0)
    @vocab = {}
    @total_docs = 0
  end

  def train(rows)
    rows.each do |label, text|
      key = label.to_s
      @class_docs[key] += 1
      @total_docs += 1
      tokenize(text).each do |word|
        @word_counts[key][word] += 1
        @class_words[key] += 1
        @vocab[word] = true
      end
    end
    self
  end

  def predict(text)
    words = tokenize(text)
    vocab_size = @vocab.size
    best = nil
    best_score = nil
    @labels.each do |label|
      denominator = @class_words[label] + vocab_size
      score = Math.log(@class_docs[label].fdiv(@total_docs))
      words.each { |word| score += Math.log((@word_counts[label][word] + 1).fdiv(denominator)) }
      if best_score.nil? || score > best_score
        best = label
        best_score = score
      end
    end
    best
  end

  private

  def tokenize(text)
    text.to_s.downcase.scan(/[a-z]+/)
  end
end
