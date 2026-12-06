# rbs_inline: enabled

# Author::    David Fayram  (mailto:dfayram@lensmen.net)
# Copyright:: Copyright (c) 2005 David Fayram II
# License::   LGPL

module Classifier
  # This is an internal data structure class for the LSI node. Save for
  # raw_vector_with, it should be fairly straightforward to understand.
  # You should never have to use it directly.
  class ContentNode
    # @rbs @word_hash: Hash[Symbol, Integer]

    # @rbs @raw_vector: untyped
    # @rbs @raw_norm: untyped
    # @rbs @lsi_vector: untyped
    # @rbs @lsi_norm: untyped
    attr_accessor :raw_vector, :raw_norm, :lsi_vector, :lsi_norm

    # @rbs @categories: Array[String | Symbol]
    attr_accessor :categories

    attr_reader :word_hash

    # If text_proc is not specified, the source will be duck-typed
    # via source.to_s
    #
    # @rbs (Hash[Symbol, Integer], *String | Symbol) -> void
    def initialize(word_frequencies, *categories)
      @categories = categories || []
      @word_hash = word_frequencies
    end

    # Use this to fetch the appropriate search vector.
    #
    # @rbs () -> untyped
    def search_vector
      @lsi_vector || @raw_vector
    end

    # Use this to fetch the appropriate search vector in normalized form.
    #
    # @rbs () -> untyped
    def search_norm
      @lsi_norm || @raw_norm
    end

    # Returns this node's weighted term vector over word_list in sparse
    # form: sorted term indices and their weights, with the same weighting
    # as raw_vector_with.
    #
    # @rbs (WordList) -> [Array[Integer], Array[Float]]
    def sparse_raw_vector_with(word_list)
      pairs = @word_hash.filter_map do |word, count|
        index = word_list[word]
        [index, count.to_f] if index && count.positive?
      end
      pairs.sort_by!(&:first)
      [pairs.map(&:first), weighted_values(pairs.map(&:last))]
    end

    # Creates the raw vector out of word_hash using word_list as the
    # key for mapping the vector space.
    #
    # @rbs (WordList) -> untyped
    def raw_vector_with(word_list)
      vec = if Classifier::LSI.native_available?
              Classifier::LSI.vector_class.alloc(word_list.size)
            else
              Array.new(word_list.size, 0)
            end

      @word_hash.each_key do |word|
        vec[word_list[word]] = @word_hash[word] if word_list[word]
      end

      # Perform the scaling transform
      total_words = Classifier::LSI.native_available? ? vec.sum : vec.sum_with_identity
      vec_array = Classifier::LSI.native_available? ? vec.to_a : vec
      total_unique_words = vec_array.count { |word| word != 0 }

      # Perform first-order association transform if this vector has more
      # than one word in it.
      if total_words > 1.0 && total_unique_words > 1
        weighted_total = 0.0

        vec.each do |term|
          next unless term.positive?
          next if total_words.zero?

          term_over_total = term / total_words
          val = term_over_total * Math.log(term_over_total)
          weighted_total += val unless val.nan?
        end

        sign = weighted_total.negative? ? 1.0 : -1.0
        divisor = sign * [weighted_total.abs, Vector::EPSILON].max
        vec = vec.collect { |val| Math.log(val + 1) / divisor }
      end

      if Classifier::LSI.native_available?
        @raw_norm   = vec.normalize
        @raw_vector = vec
      else
        @raw_norm   = Vector[*vec].normalize
        @raw_vector = Vector[*vec]
      end
    end

    private

    # @rbs (Array[Float]) -> Array[Float]
    def weighted_values(counts)
      total_words = counts.sum
      return counts unless total_words > 1.0 && counts.size > 1

      weighted_total = counts.sum do |term|
        term_over_total = term / total_words
        value = term_over_total * Math.log(term_over_total)
        value.nan? ? 0.0 : value
      end
      sign = weighted_total.negative? ? 1.0 : -1.0
      divisor = sign * [weighted_total.abs, Vector::EPSILON].max
      counts.map { |count| Math.log(count + 1) / divisor }
    end
  end
end
