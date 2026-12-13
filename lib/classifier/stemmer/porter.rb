# rbs_inline: enabled

module Classifier
  module Stemmer
    # Martin Porter's stemming algorithm in plain Ruby: a line-by-line port
    # of ext/classifier_stemmer/porter.c, which is his own C encoding of it
    # (see that file for its credits and license). Classifier uses this when
    # the C extension is not compiled, as in a source checkout. Both give the
    # same stems as fast-stemmer 1.0.2.
    module Porter
      # The suffix rules of steps 2 and 3, keyed by the letter that the C
      # code switches on. Each rule is a suffix and its replacement; the
      # first suffix that matches decides the step.
      STEP2 = {
        'a' => [%w[ational ate], %w[tional tion]],
        'c' => [%w[enci ence], %w[anci ance]],
        'e' => [%w[izer ize]],
        'l' => [%w[bli ble], %w[alli al], %w[entli ent], %w[eli e], %w[ousli ous]],
        'o' => [%w[ization ize], %w[ation ate], %w[ator ate]],
        's' => [%w[alism al], %w[iveness ive], %w[fulness ful], %w[ousness ous]],
        't' => [%w[aliti al], %w[iviti ive], %w[biliti ble]],
        'g' => [%w[logi log]]
      }.freeze #: Hash[String, Array[[String, String]]]

      STEP3 = {
        'e' => [%w[icate ic], ['ative', ''], %w[alize al]],
        'i' => [%w[iciti ic]],
        'l' => [%w[ical ic], ['ful', '']],
        's' => [['ness', '']]
      }.freeze #: Hash[String, Array[[String, String]]]

      STEP4 = {
        'a' => %w[al],
        'c' => %w[ance ence],
        'e' => %w[er],
        'i' => %w[ic],
        'l' => %w[able ible],
        'n' => %w[ant ement ment ent],
        's' => %w[ism],
        't' => %w[ate iti],
        'u' => %w[ous],
        'v' => %w[ive],
        'z' => %w[ize]
      }.freeze #: Hash[String, Array[String]]

      VOWELS = 'aeiou'.b.bytes.freeze #: Array[Integer]
      Y = 'y'.ord #: Integer

      class << self
        # Returns the stem of +word+: its bytes up to the first NUL, stemmed,
        # as a new binary String.
        # @rbs (String) -> String
        def stem(word)
          b = word.b
          nul = b.index("\0")
          b = b.byteslice(0, nul) || '' if nul
          return b if b.bytesize <= 2

          State.new(b).run
        end
      end

      # The word being stemmed: its bytes in b[0..k], and j, an offset that
      # ends records, as in the C code.
      class State
        # @rbs @b: String
        # @rbs @k: Integer
        # @rbs @j: Integer

        # @rbs (String) -> void
        def initialize(word)
          @b = word
          @k = word.bytesize - 1
          @j = 0
        end

        # @rbs () -> String
        def run
          step1ab
          step1c
          step2
          step3
          step4
          step5
          @b.byteslice(0, @k + 1) || ''
        end

        private

        # @rbs (Integer) -> Integer
        def byte(pos) = @b.getbyte(pos) || 0

        # True when b[i] is a consonant. A y is a consonant at the start of
        # the word or after a vowel, so each y flips the answer for the
        # letter before it.
        # @rbs (Integer) -> bool
        def cons?(pos)
          flip = false
          loop do
            c = byte(pos)
            return flip if VOWELS.include?(c)
            return !flip unless c == Y
            return !flip if pos.zero?

            flip = !flip
            pos -= 1
          end
        end

        # cons?(i) when prev is cons?(i - 1).
        # @rbs (Integer, bool) -> bool
        def cons_next?(pos, prev)
          c = byte(pos)
          return false if VOWELS.include?(c)
          return true unless c == Y

          pos.zero? || !prev
        end

        # The number of places in 0..j where a vowel is followed by a
        # consonant.
        # @rbs () -> Integer
        def m
          n = 0
          prev = true
          (0..@j).each do |i|
            c = cons_next?(i, prev)
            n += 1 if c && !prev
            prev = c
          end
          n
        end

        # @rbs () -> bool
        def vowel_in_stem?
          prev = true
          (0..@j).each do |i|
            prev = cons_next?(i, prev)
            return true unless prev
          end
          false
        end

        # @rbs (Integer) -> bool
        def double_consonant?(pos)
          return false if pos < 1
          return false if byte(pos) != byte(pos - 1)

          cons?(pos)
        end

        # @rbs (Integer) -> bool
        def cvc?(pos)
          return false if pos < 2 || !cons?(pos) || cons?(pos - 1) || !cons?(pos - 2)

          !'wxy'.include?(byte(pos).chr)
        end

        # @rbs (String) -> bool
        def ends?(suffix)
          length = suffix.bytesize
          return false if suffix.getbyte(-1) != byte(@k)
          return false if length > @k + 1
          return false if @b.byteslice(@k - length + 1, length) != suffix

          @j = @k - length
          true
        end

        # @rbs (String) -> void
        def put_suffix(suffix)
          @b.bytesplice(@j + 1, suffix.bytesize, suffix)
          @k = @j + suffix.bytesize
        end

        # @rbs (String) -> void
        def replace(suffix)
          put_suffix(suffix) if m.positive?
        end

        # @rbs () -> void
        def step1ab # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity,Metrics/MethodLength
          if byte(@k) == 's'.ord
            if ends?('sses')
              @k -= 2
            elsif ends?('ies')
              put_suffix('i')
            elsif byte(@k - 1) != 's'.ord
              @k -= 1
            end
          end
          if ends?('eed')
            @k -= 1 if m.positive?
          elsif (ends?('ed') || ends?('ing')) && vowel_in_stem?
            @k = @j
            if ends?('at')
              put_suffix('ate')
            elsif ends?('bl')
              put_suffix('ble')
            elsif ends?('iz')
              put_suffix('ize')
            elsif double_consonant?(@k)
              @k -= 1
              @k += 1 if 'lsz'.include?(byte(@k).chr)
            elsif m == 1 && cvc?(@k)
              put_suffix('e')
            end
          end
        end

        # @rbs () -> void
        def step1c
          @b.setbyte(@k, 'i'.ord) if ends?('y') && vowel_in_stem?
        end

        # A one-letter word has no b[k - 1]; no suffix here could match it.
        # @rbs () -> void
        def step2
          return if @k < 1

          rules = STEP2[byte(@k - 1).chr] or return
          rule = rules.find { |suffix, _| ends?(suffix) } or return
          replace(rule[1])
        end

        # @rbs () -> void
        def step3
          rules = STEP3[byte(@k).chr] or return
          rule = rules.find { |suffix, _| ends?(suffix) } or return
          replace(rule[1])
        end

        # A one-letter word has no b[k - 1]; no suffix here could match it.
        # @rbs () -> void
        def step4
          return if @k < 1

          @k = @j if step4_suffix?(byte(@k - 1).chr) && m > 1
        end

        # True when the word ends in a step 4 suffix, which ends? marks in j.
        # For the word "ion", j is -1: there is no letter before -ion.
        # @rbs (String) -> bool
        def step4_suffix?(letter)
          return (ends?('ion') && @j >= 0 && 'st'.include?(byte(@j).chr)) || ends?('ou') if letter == 'o'

          suffixes = STEP4[letter] or return false
          suffixes.any? { |suffix| ends?(suffix) }
        end

        # @rbs () -> void
        def step5
          @j = @k
          if byte(@k) == 'e'.ord
            a = m
            @k -= 1 if a > 1 || (a == 1 && !cvc?(@k - 1))
          end
          @k -= 1 if byte(@k) == 'l'.ord && double_consonant?(@k) && m > 1
        end
      end
    end
  end
end
