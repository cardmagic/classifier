# rbs_inline: enabled

module Classifier
  module Stemmer
    # Porter2, the Snowball English stemmer, in plain Ruby: a port of
    # ext/classifier_stemmer/porter2.c, written from the published
    # description at https://snowballstem.org/algorithms/english/stemmer.html.
    # Classifier uses this when the C extension is not compiled. Both give
    # the same stems as the Snowball project's libstemmer 2.2.0.
    #
    # The word is handled as bytes, as Snowball's UTF-8 stemmer does: only
    # ASCII letters are letters of the algorithm, and a character of more
    # than one byte counts as one non-vowel.
    module Porter2
      EXCEPTION1 = {
        'skis' => 'ski', 'skies' => 'sky', 'dying' => 'die', 'lying' => 'lie', 'tying' => 'tie',
        'idly' => 'idl', 'gently' => 'gentl', 'ugly' => 'ugli', 'early' => 'earli', 'only' => 'onli',
        'singly' => 'singl',
        # invariant forms
        'sky' => 'sky', 'news' => 'news', 'howe' => 'howe', 'atlas' => 'atlas', 'cosmos' => 'cosmos',
        'bias' => 'bias', 'andes' => 'andes'
      }.freeze #: Hash[String, String]

      EXCEPTION2 = %w[inning outing canning herring earring proceed exceed succeed].freeze #: Array[String]

      PREFIXES = %w[gener commun arsen].freeze #: Array[String]

      STEP1A = { 'sses' => 'ss', 'ied' => nil, 'ies' => nil, 's' => nil, 'us' => nil, 'ss' => nil }.freeze #: Hash[String, String?]

      STEP1B = { 'eed' => 'ee', 'eedly' => 'ee', 'ed' => nil, 'edly' => nil, 'ing' => nil, 'ingly' => nil }.freeze #: Hash[String, String?]

      DOUBLES = %w[bb dd ff gg mm nn pp rr tt].freeze #: Array[String]

      STEP2 = {
        'tional' => 'tion', 'enci' => 'ence', 'anci' => 'ance', 'abli' => 'able', 'entli' => 'ent',
        'izer' => 'ize', 'ization' => 'ize', 'ational' => 'ate', 'ation' => 'ate', 'ator' => 'ate',
        'alism' => 'al', 'aliti' => 'al', 'alli' => 'al', 'fulness' => 'ful', 'ousli' => 'ous',
        'ousness' => 'ous', 'iveness' => 'ive', 'iviti' => 'ive', 'biliti' => 'ble', 'bli' => 'ble',
        'ogi' => nil, 'fulli' => 'ful', 'lessli' => 'less', 'li' => nil
      }.freeze #: Hash[String, String?]

      STEP3 = {
        'tional' => 'tion', 'ational' => 'ate', 'alize' => 'al', 'icate' => 'ic', 'iciti' => 'ic',
        'ical' => 'ic', 'ful' => '', 'ness' => '', 'ative' => nil
      }.freeze #: Hash[String, String?]

      STEP4 = {
        'al' => '', 'ance' => '', 'ence' => '', 'er' => '', 'ic' => '', 'able' => '', 'ible' => '',
        'ant' => '', 'ement' => '', 'ment' => '', 'ent' => '', 'ism' => '', 'ate' => '', 'iti' => '',
        'ous' => '', 'ive' => '', 'ize' => '', 'ion' => nil
      }.freeze #: Hash[String, String?]

      VOWELS = 'aeiouy'.bytes.freeze #: Array[Integer]
      V_WXY = 'aeiouywxY'.bytes.freeze #: Array[Integer]
      VALID_LI = 'cdeghkmnrt'.bytes.freeze #: Array[Integer]
      L_BYTE = 'l'.bytes.freeze #: Array[Integer]

      class << self
        # Returns the stem of +word+: its bytes up to the first NUL, stemmed,
        # as a new binary String.
        # @rbs (String) -> String
        def stem(word)
          b = word.b
          nul = b.index("\0")
          b = b.byteslice(0, nul) || '' if nul
          State.new(b).run
        end
      end

      # The word being stemmed and the starts of its regions R1 and R2.
      class State
        # @rbs @b: String
        # @rbs @p1: Integer
        # @rbs @p2: Integer
        # @rbs @y_found: bool

        # @rbs (String) -> void
        def initialize(word)
          @b = word
          @p1 = @p2 = word.bytesize
          @y_found = false
        end

        # @rbs () -> String
        def run
          exception = EXCEPTION1[@b]
          return exception.b if exception
          return @b unless chars_at_least?(@b.bytesize, 3)

          prelude
          mark_regions
          step1a
          unless EXCEPTION2.include?(@b)
            step1b
            step1c
            step2
            step3
            step4
            step5
          end
          postlude
          @b
        end

        private

        # @rbs (Integer) -> Integer
        def byte(pos) = @b.getbyte(pos) || 0

        # @rbs (Integer) -> bool
        def vowel_at?(pos) = VOWELS.include?(byte(pos))

        # @rbs (Integer) -> bool
        def continuation?(pos) = byte(pos) & 0xC0 == 0x80

        # The start of the character that ends just before byte pos (pos > 0).
        # @rbs (Integer) -> Integer
        def char_before(pos)
          pos -= 1
          pos -= 1 while pos.positive? && continuation?(pos)
          pos
        end

        # The byte after the character that starts at byte pos.
        # @rbs (Integer) -> Integer
        def char_after(pos)
          lead = byte(pos)
          pos += 1
          pos += 1 while lead >= 0xC0 && pos < @b.bytesize && continuation?(pos)
          pos
        end

        # True when b[0...finish] holds at least n characters.
        # @rbs (Integer, Integer) -> bool
        def chars_at_least?(finish, count)
          i = 0
          count.times do
            return false if i >= finish

            i = char_after(i)
          end
          true
        end

        # True when b[0...finish] contains a vowel.
        # @rbs (Integer) -> bool
        def vowel_before?(finish)
          (0...finish).any? { |i| vowel_at?(i) }
        end

        # The longest suffix of the word among the keys of +rules+, or nil.
        # @rbs (Hash[String, String?] | Array[String]) -> String?
        def longest(rules)
          suffixes = rules.is_a?(Hash) ? rules.keys : rules
          suffixes.select { |suffix| @b.end_with?(suffix) }.max_by(&:bytesize)
        end

        # @rbs (Integer, String) -> void
        def replace_end(start, replacement)
          @b = (@b.byteslice(0, start) || '') + replacement.b
        end

        # @rbs (Integer) -> void
        def truncate(length)
          @b = @b.byteslice(0, length) || ''
        end

        # True when the word up to byte +finish+ ends in a short syllable.
        # @rbs (Integer) -> bool
        def short_syllable?(finish)
          return false if finish <= 0

          c1 = char_before(finish)
          return false if vowel_at?(c1) || c1 <= 0

          c2 = char_before(c1)
          return false unless vowel_at?(c2)
          return true if c2.zero?

          !V_WXY.include?(byte(c1)) && !vowel_at?(char_before(c2))
        end

        # @rbs () -> void
        def prelude
          @b = @b.byteslice(1, @b.bytesize - 1) || '' if @b.start_with?("'")
          if @b.start_with?('y')
            @b.setbyte(0, 'Y'.ord)
            @y_found = true
          end
          (0...(@b.bytesize - 1)).each do |i|
            next unless vowel_at?(i) && byte(i + 1) == 'y'.ord

            @b.setbyte(i + 1, 'Y'.ord)
            @y_found = true
          end
        end

        # @rbs (Integer) -> Integer?
        def past_vowel(pos)
          while pos < @b.bytesize
            return pos + 1 if vowel_at?(pos)

            pos = char_after(pos)
          end
          nil
        end

        # @rbs (Integer) -> Integer?
        def past_non_vowel(pos)
          while pos < @b.bytesize
            return char_after(pos) unless vowel_at?(pos)

            pos += 1
          end
          nil
        end

        # R1 starts after the first non-vowel that follows a vowel (or after
        # one of the PREFIXES), and R2 the same way after the start of R1.
        # @rbs () -> void
        def mark_regions
          @p1 = @p2 = @b.bytesize
          prefix = PREFIXES.find { |p| @b.start_with?(p) }
          p1 = prefix ? prefix.bytesize : region_start(0)
          return unless p1

          @p1 = p1
          @p2 = region_start(p1) || @p2
        end

        # The byte after the first non-vowel that follows a vowel at or after
        # byte pos, or nil.
        # @rbs (Integer) -> Integer?
        def region_start(pos)
          after_vowel = past_vowel(pos)
          after_vowel && past_non_vowel(after_vowel)
        end

        # @rbs () -> void
        def step1a
          apostrophe = longest(["'", "'s", "'s'"])
          truncate(@b.bytesize - apostrophe.bytesize) if apostrophe

          suffix = longest(STEP1A) or return
          start = @b.bytesize - suffix.bytesize
          case suffix
          when 'sses' then replace_end(start, 'ss')
          when 'ied', 'ies' then replace_end(start, chars_at_least?(start, 2) ? 'i' : 'ie')
          when 's' then truncate(start) if start.positive? && vowel_before?(char_before(start))
          end
        end

        # @rbs () -> void
        def step1b
          suffix = longest(STEP1B) or return
          start = @b.bytesize - suffix.bytesize
          replacement = STEP1B[suffix]
          replace_end(start, replacement) if replacement && start >= @p1
          return if replacement || !vowel_before?(start)

          truncate(start)
          step1b_ending
        end

        # After step1b removes a suffix: undouble a final double consonant, or
        # add an e after at/bl/iz or a short word.
        # @rbs () -> void
        def step1b_ending
          if @b.end_with?(*DOUBLES)
            truncate(@b.bytesize - 1)
          elsif @b.end_with?('at', 'bl', 'iz') || (@b.bytesize == @p1 && short_syllable?(@b.bytesize))
            @b << 'e'
          end
        end

        # @rbs () -> void
        def step1c
          last = @b.bytesize - 1
          return if last < 1 || !'yY'.include?(byte(last).chr)

          c = char_before(last)
          return if vowel_at?(c) || c.zero?

          @b.setbyte(last, 'i'.ord)
        end

        # @rbs () -> void
        def step2
          suffix = longest(STEP2) or return
          start = @b.bytesize - suffix.bytesize
          return if start < @p1

          replacement = STEP2[suffix]
          if replacement
            replace_end(start, replacement)
          elsif suffix == 'ogi' && preceded_by?(start, L_BYTE)
            replace_end(start, 'og')
          elsif suffix == 'li' && preceded_by?(start, VALID_LI)
            truncate(start)
          end
        end

        # @rbs () -> void
        def step3
          suffix = longest(STEP3) or return
          start = @b.bytesize - suffix.bytesize
          return if start < @p1

          replacement = STEP3[suffix]
          if replacement
            replace_end(start, replacement)
          elsif start >= @p2 # ative
            truncate(start)
          end
        end

        # @rbs () -> void
        def step4
          suffix = longest(STEP4) or return
          start = @b.bytesize - suffix.bytesize
          return if start < @p2
          return if STEP4[suffix].nil? && !(start.positive? && 'st'.include?(byte(start - 1).chr))

          truncate(start)
        end

        # @rbs () -> void
        def step5
          start = @b.bytesize - 1
          return if start.negative?

          truncate(start) if step5_delete?(start)
        end

        # @rbs (Integer, Array[Integer]) -> bool
        def preceded_by?(pos, bytes)
          pos.positive? && bytes.include?(byte(pos - 1))
        end

        # A final e goes in R2, or in R1 when it doesn't end a short syllable;
        # a final l goes in R2 after another l.
        # @rbs (Integer) -> bool
        def step5_delete?(start)
          case byte(start)
          when 'e'.ord then start >= @p2 || (start >= @p1 && !short_syllable?(start))
          when 'l'.ord then start >= @p2 && preceded_by?(start, L_BYTE)
          else false
          end
        end

        # @rbs () -> void
        def postlude
          @b = @b.tr('Y', 'y') if @y_found
        end
      end
    end
  end
end
