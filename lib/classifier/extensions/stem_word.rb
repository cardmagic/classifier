# rbs_inline: enabled

# fast-stemmer, the gem classifier used for stemming before, defined
# Stemmer.stem_word. Classifier keeps it for code that called it after
# requiring classifier. If fast-stemmer is loaded too, either one's
# stem_word gives the same stems.
unless defined?(Stemmer)
  module Stemmer
    # The Porter stem of +word+, as Classifier::Stemmer.porter returns it.
    # @rbs (String) -> String
    def self.stem_word(word)
      Classifier::Stemmer.porter(word)
    end
  end
end
