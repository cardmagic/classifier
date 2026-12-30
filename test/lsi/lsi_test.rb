require_relative '../test_helper'

class LSITest < Minitest::Test
  def setup
    # we repeat principle words to help weight them.
    # This test is rather delicate, since this system is mostly noise.
    @str1 = 'This text deals with dogs. Dogs.'
    @str2 = 'This text involves dogs too. Dogs! '
    @str3 = 'This text revolves around cats. Cats.'
    @str4 = 'This text also involves cats. Cats!'
    @str5 = 'This text involves birds. Birds.'
  end

  def test_items_with_the_same_score_keep_a_fixed_order
    lsi = lsi_with_tied_scores
    scores = lsi.proximity_array_for_content('dogs')
    positions = lsi.items.each_with_index.to_h

    assert_operator scores.map(&:last).tally.values.max, :>, 1
    assert_equal scores.sort_by { |item, score| [-score, -positions[item]] }, scores
    assert_equal scores.map(&:first), lsi.find_related('dogs', 0)
  end

  def test_vote_without_known_words_is_the_same_on_every_platform
    assert_equal({ 'Cat' => 0.0 }, lsi_with_tied_scores.vote('unknown'))
  end

  def test_search_and_classify_keep_a_fixed_order_for_ties
    lsi = lsi_with_tied_scores

    assert_equal lsi.items.reverse, lsi.search('unknown', 0)

    lsi = Classifier::LSI.new(auto_rebuild: false, vote_neighbors: 20)
    20.times { |i| lsi.add_item("word#{'z' * (i + 1)} text", "Category #{i}") }
    lsi.build_index

    assert_equal 20, lsi.vote('unknown', 0.99).size
    assert_equal 'Category 19', lsi.classify('unknown', 0.99)
  end

  def test_classify_with_confidence_keeps_a_fixed_order_for_ties
    categories = Array.new(20) { |i| "Category #{i}" }
    leaders = categories.each_slice(3).map(&:first)
    lsi = Classifier::LSI.new(auto_rebuild: false, vote_neighbors: 2)
    lsi.add_item('dogs bark', *categories)
    lsi.add_item('dogs bark loudly', *leaders)
    lsi.add_item('cats purr', 'Other')
    lsi.build_index
    votes = lsi.vote('dogs', 0.99)

    assert_equal leaders, votes.select { |_, weight| weight == votes.values.max }.keys
    assert_equal leaders.last, lsi.classify_with_confidence('dogs', 0.99).first
  end

  def test_highest_ranked_stems_keep_a_fixed_order_for_ties
    words = Array.new(20) { |i| "word#{'z' * (i + 1)}" }
    repeated = words.each_slice(3).map(&:first)
    text = (words + repeated).join(' ')
    lsi = Classifier::LSI.new(auto_rebuild: false)
    lsi.add_item(text, 'Words')
    lsi.add_item('cats purr', 'Other')
    lsi.build_index

    assert_equal (repeated + (words - repeated)).map(&:to_sym), lsi.highest_ranked_stems(text, 20)
  end

  def test_highest_relative_content_keeps_a_fixed_order_for_ties
    lsi = lsi_with_tied_scores
    densities = lsi.items.to_h { |item| [item, lsi.proximity_array_for_content(item).sum(&:last)] }
    positions = lsi.items.each_with_index.to_h

    assert_operator densities.values.tally.values.max, :>, 1
    assert_equal lsi.items.sort_by { |item| [-densities[item], -positions[item]] },
                 lsi.highest_relative_content(lsi.items.size)
  end

  # Hash-style add API tests (Issue #100)

  def test_add_with_hash_syntax
    lsi = Classifier::LSI.new
    lsi.add('Dog' => 'Dogs are loyal pets')
    lsi.add('Cat' => 'Cats are independent')

    assert_equal 2, lsi.items.size
    assert_includes lsi.items, 'Dogs are loyal pets'
    assert_includes lsi.items, 'Cats are independent'
  end

  def test_add_with_symbol_keys
    lsi = Classifier::LSI.new
    lsi.add(Dog: 'Dogs are loyal', Cat: 'Cats are independent')

    assert_equal 2, lsi.items.size
    assert_equal ['Dog'], lsi.categories_for('Dogs are loyal')
    assert_equal ['Cat'], lsi.categories_for('Cats are independent')
  end

  def test_add_multiple_items_same_category
    lsi = Classifier::LSI.new
    lsi.add('Dog' => ['Dogs are loyal', 'Puppies are cute', 'Canines are friendly'])

    assert_equal 3, lsi.items.size
    assert_equal ['Dog'], lsi.categories_for('Dogs are loyal')
    assert_equal ['Dog'], lsi.categories_for('Puppies are cute')
    assert_equal ['Dog'], lsi.categories_for('Canines are friendly')
  end

  def test_add_batch_operations
    lsi = Classifier::LSI.new
    lsi.add(
      'Dog' => ['Dogs are loyal', 'Puppies are cute'],
      'Cat' => ['Cats are independent', 'Kittens are playful']
    )

    assert_equal 4, lsi.items.size
    assert_equal ['Dog'], lsi.categories_for('Dogs are loyal')
    assert_equal ['Cat'], lsi.categories_for('Cats are independent')
  end

  def test_custom_min_word_length
    lsi = Classifier::LSI.new(min_word_length: 5)
    lsi.add(
      'Dog' => ['Dogs are loyal', 'Puppies are cute'],
      'Cat' => ['Cats are independent', 'Kittens are playful']
    )

    assert_equal(['Dog'], lsi.categories_for('Puppies are cute'))
  end

  def test_classify_of_a_new_query_honors_min_word_length
    shared = 'beautiful landscape photograph captured yesterday afternoon'
    animals = "ox ox ox #{shared}"
    media = "tv tv tv #{shared}"
    query = "ox and the #{shared}"

    lsi = Classifier::LSI.new(min_word_length: 1)
    lsi.add_item(animals, 'Animals')
    lsi.add_item(media, 'Media')

    assert_equal 'Animals', lsi.classify(query)
    votes = lsi.vote(query)

    assert_operator votes['Animals'], :>, votes.fetch('Media', 0.0)
    assert_equal animals, lsi.proximity_array_for_content(query).first[0]
    assert_equal 'Animals', lsi.classify('query-key') { query }
  end

  def test_add_classification_works
    lsi = Classifier::LSI.new
    lsi.add(
      'Dog' => @str2,
      'Cat' => [@str3, @str4],
      'Bird' => @str5
    )

    assert_equal 'Dog', lsi.classify(@str1)
    assert_equal 'Cat', lsi.classify(@str3)
    assert_equal 'Bird', lsi.classify(@str5)
  end

  def test_add_find_related_works
    lsi = Classifier::LSI.new
    lsi.add(
      'Dog' => [@str1, @str2],
      'Cat' => [@str3, @str4],
      'Bird' => @str5
    )

    # The closest match to str1 should be str2 (both about dogs)
    related = lsi.find_related(@str1, 3)

    assert_equal @str2, related.first, 'Most related to dog text should be other dog text'
  end

  def test_add_equivalence_to_add_item
    # Using add
    lsi1 = Classifier::LSI.new
    lsi1.add(
      'Programming' => ['Ruby programming language', 'Java enterprise development'],
      'Entertainment' => 'Cat pictures are cute'
    )

    # Using add_item (legacy)
    lsi2 = Classifier::LSI.new
    lsi2.add_item 'Ruby programming language', 'Programming'
    lsi2.add_item 'Java enterprise development', 'Programming'
    lsi2.add_item 'Cat pictures are cute', 'Entertainment'

    # Both should classify the same
    test_text = 'Python programming'

    assert_equal lsi1.classify(test_text), lsi2.classify(test_text)
  end

  def test_add_and_add_item_category_return_types
    lsi = Classifier::LSI.new
    lsi.add(dog: 'dog puppy canine bark fetch', cat: 'cat kitten feline meow purr')

    assert_equal 'dog', lsi.classify('My puppy barks')
    assert_kind_of String, lsi.classify('My puppy barks')
    assert_equal ['dog', 1.0], lsi.classify_with_confidence('My puppy barks')

    symbol_lsi = Classifier::LSI.new
    symbol_lsi.add_item('dog puppy canine bark fetch', :dog)
    symbol_lsi.add_item('cat kitten feline meow purr', :cat)

    assert_equal :dog, symbol_lsi.classify('My puppy barks')
    assert_kind_of Symbol, symbol_lsi.classify('My puppy barks')
    assert_equal [:dog, 1.0], symbol_lsi.classify_with_confidence('My puppy barks')
  end

  def test_add_triggers_auto_rebuild
    lsi = Classifier::LSI.new auto_rebuild: true
    lsi.add('Dog' => ['Dogs are great', 'More about dogs'])

    refute_predicate lsi, :needs_rebuild?, 'Auto-rebuild should keep index current'
  end

  def test_add_respects_auto_rebuild_false
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add('Dog' => ['Dogs are great', 'More about dogs'])

    assert_predicate lsi, :needs_rebuild?, 'Index should need rebuild when auto_rebuild is false'
  end

  def test_basic_indexing
    lsi = Classifier::LSI.new
    [@str1, @str2, @str3, @str4, @str5].each { |x| lsi << x }

    refute_predicate lsi, :needs_rebuild?

    # NOTE: that the closest match to str1 is str2, even though it is not
    # the closest text match.
    assert_equal [@str2, @str5, @str3], lsi.find_related(@str1, 3)
  end

  def test_not_auto_rebuild
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    assert_predicate lsi, :needs_rebuild?
    lsi.build_index

    refute_predicate lsi, :needs_rebuild?
  end

  def test_basic_categorizing
    lsi = Classifier::LSI.new
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'

    assert_equal 'Dog', lsi.classify(@str1)
    assert_equal 'Cat', lsi.classify(@str3)
    assert_equal 'Bird', lsi.classify(@str5)
    assert_equal 'Bird', lsi.classify('Bird me to Bird')
  end

  def test_external_classifying
    lsi = Classifier::LSI.new
    bayes = Classifier::Bayes.new 'Dog', 'Cat', 'Bird'
    lsi.add_item @str1, 'Dog'
    bayes.train_dog @str1
    lsi.add_item @str2, 'Dog'
    bayes.train_dog @str2
    lsi.add_item @str3, 'Cat'
    bayes.train_cat @str3
    lsi.add_item @str4, 'Cat'
    bayes.train_cat @str4
    lsi.add_item @str5, 'Bird'
    bayes.train_bird @str5

    # Both classifiers should recognize this is about dogs
    tricky_case = 'This text revolves around dogs.'

    assert_equal 'Dog', lsi.classify(tricky_case)
    assert_equal 'Dog', bayes.classify(tricky_case)
  end

  def test_recategorize_interface
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'

    tricky_case = 'This text revolves around dogs.'

    assert_equal 'Dog', lsi.classify(tricky_case)

    # Recategorize as needed.
    lsi.categories_for(@str1).clear.push 'Cow'
    lsi.categories_for(@str2).clear.push 'Cow'

    refute_predicate lsi, :needs_rebuild?
    assert_equal 'Cow', lsi.classify(tricky_case)
  end

  def test_classify_with_confidence
    lsi = Classifier::LSI.new
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'

    category, confidence = lsi.classify_with_confidence(@str1)

    assert_equal 'Dog', category
    assert_operator confidence, :>, 0.5, "Confidence should be greater than 0.5, but was #{confidence}"

    category, confidence = lsi.classify_with_confidence(@str3)

    assert_equal 'Cat', category
    assert_operator confidence, :>, 0.5, "Confidence should be greater than 0.5, but was #{confidence}"

    category, confidence = lsi.classify_with_confidence(@str5)

    assert_equal 'Bird', category
    assert_operator confidence, :>, 0.5, "Confidence should be greater than 0.5, but was #{confidence}"

    tricky_case = 'This text revolves around dogs.'
    category, confidence = lsi.classify_with_confidence(tricky_case)

    assert_equal 'Dog', category
    assert_operator confidence, :>, 0.3, "Confidence should be greater than 0.3, but was #{confidence}"
  end

  def test_search
    lsi = Classifier::LSI.new
    [@str1, @str2, @str3, @str4, @str5].each { |x| lsi << x }

    # Searching by content and text - top 2 should be dog-related
    results = lsi.search('dog involves', 100)

    assert_equal Set.new([@str2, @str1]), Set.new(results.first(2)), 'Top 2 results should be dog-related'
    assert_includes [@str3, @str4], results.last, 'Least related should be cat-only text'
    assert_equal Set.new([@str1, @str2, @str3, @str4, @str5]), Set.new(results)

    # Keyword search - top 2 should be dog-related
    results = lsi.search('dog', 5)

    assert_equal Set.new([@str1, @str2]), Set.new(results.first(2)), 'Top 2 results should be dog-related'
    assert_includes [@str3, @str4], results.last, 'Least related should be cat-only text'
  end

  def test_serialize_safe
    lsi = Classifier::LSI.new
    [@str1, @str2, @str3, @str4, @str5].each { |x| lsi << x }

    lsi_md = Marshal.dump lsi
    lsi_m = Marshal.load lsi_md

    assert_equal lsi_m.search('cat', 3), lsi.search('cat', 3)
    assert_equal lsi_m.find_related(@str1, 3), lsi.find_related(@str1, 3)
  end

  def test_keyword_search
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'

    assert_equal %i[dog text deal], lsi.highest_ranked_stems(@str1)
  end

  def test_highest_ranked_stems_returns_distinct_stems
    lsi = Classifier::LSI.new
    lsi.add(dog: 'dog puppy canine bark fetch loyal', cat: 'cat kitten feline meow purr independent')
    lsi.add_item 'bird sparrow robin fly nest feather', 'Bird'

    stems = lsi.highest_ranked_stems('dog puppy canine bark fetch loyal', 3)

    assert_equal 3, stems.size
    assert_equal stems.uniq, stems
  end

  def test_highest_relative_content_returns_an_array
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    result = lsi.highest_relative_content(2)

    assert_kind_of Array, result
    assert_equal 2, result.size
  end

  def test_highest_relative_content_is_empty_before_a_build
    assert_empty Classifier::LSI.new.highest_relative_content(2)
  end

  def test_highest_relative_content_with_zero_returns_nothing
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_empty lsi.highest_relative_content(0)
  end

  def test_highest_relative_content_with_a_negative_count_raises
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_raises(ArgumentError) { lsi.highest_relative_content(-1) }
  end

  def test_highest_relative_content_with_a_negative_count_raises_before_a_rebuild
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    assert_predicate lsi, :needs_rebuild?
    assert_raises(ArgumentError) { lsi.highest_relative_content(-1) }
  end

  def test_highest_relative_content_with_zero_skips_the_density_calculation
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.define_singleton_method(:proximity_array_for_content_unlocked) { |*| raise 'density was calculated' }

    assert_empty lsi.highest_relative_content(0)
  end

  def test_summary_with_zero_returns_an_empty_string
    assert_equal '', [@str1, @str2, @str3].join.summary(0)
  end

  def test_summary_with_a_negative_count_raises
    assert_raises(ArgumentError) { [@str1, @str2, @str3].join.summary(-1) }
  end

  def test_paragraph_summary_with_zero_returns_an_empty_string
    assert_equal '', [@str1, @str2, @str3].join("\n\n").paragraph_summary(0)
  end

  def test_paragraph_summary_with_a_negative_count_raises
    assert_raises(ArgumentError) { [@str1, @str2, @str3].join("\n\n").paragraph_summary(-1) }
  end

  def test_summary
    summary = [@str1, @str2, @str3, @str4, @str5].join.summary(2)
    # Summary should contain 2 sentences separated by [...]
    assert_match(/\[\.\.\.\]/, summary, 'Summary should contain [...] separator')
    parts = summary.split('[...]').map(&:strip)

    assert_equal 2, parts.size, 'Summary should have 2 parts'
    # Each part should be one of our test strings (stripped)
    all_texts = [@str1, @str2, @str3, @str4, @str5].map(&:strip)

    parts.each do |part|
      assert all_texts.any? { |t| t.include?(part.gsub('This text ', '').split.first) },
             "Summary part '#{part}' should be from test texts"
    end
  end

  # Edge case tests

  def test_empty_index_needs_rebuild
    lsi = Classifier::LSI.new

    refute_predicate lsi, :needs_rebuild?, 'Empty index should not need rebuild'
  end

  def test_search_in_an_index_with_one_document_returns_it
    default = Classifier::LSI.new
    default.add(Dog: @str1)
    replaced = Classifier::LSI.new(incremental: true, auto_rebuild: false)
    replaced.add(Dog: @str1)
    replaced.build_index(force: true)
    replaced.add(Cat: @str1)

    [default, replaced].each do |lsi|
      assert_equal [@str1], lsi.search('dogs')
      assert_equal [[@str1, 1.0]], lsi.proximity_norms_for_content('dogs')
      assert_equal lsi.proximity_array_for_content('dogs'), lsi.proximity_norms_for_content('dogs')
    end
  end

  def test_search_in_an_empty_index_returns_nothing
    assert_empty Classifier::LSI.new.search('dogs')
  end

  def test_single_item_needs_rebuild
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item 'Single document', 'Category'

    refute_predicate lsi, :needs_rebuild?, 'Single item index should not need rebuild'
  end

  def test_remove_item
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    assert_equal 2, lsi.items.size

    lsi.remove_item @str1

    assert_equal 1, lsi.items.size
    refute_includes lsi.items, @str1
  end

  def test_remove_nonexistent_item
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'

    lsi.remove_item 'nonexistent'

    assert_equal 1, lsi.items.size, 'Should not affect index when removing nonexistent item'
  end

  def test_remove_item_triggers_needs_rebuild
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.build_index

    refute_predicate lsi, :needs_rebuild?, 'Index should be current after build'

    lsi.remove_item @str1

    assert_predicate lsi, :needs_rebuild?, 'Index should need rebuild after removing item'
  end

  def test_items_method
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Cat'

    items = lsi.items

    assert_equal 2, items.size
    assert_includes items, @str1
    assert_includes items, @str2
  end

  def test_find_related_excludes_self
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    result = lsi.find_related(@str1, 3)

    refute_includes result, @str1, 'Should not include the source document in related results'
  end

  def test_unicode_mixed_with_ascii
    lsi = Classifier::LSI.new
    lsi.add_item 'English words and text here', 'English'
    lsi.add_item 'More english content available', 'English'
    lsi.add_item 'French words bonjour merci', 'French'

    result = lsi.classify('english content')

    assert_equal 'English', result
  end

  def test_needs_rebuild_with_auto_rebuild_true
    lsi = Classifier::LSI.new auto_rebuild: true
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    refute_predicate lsi, :needs_rebuild?, 'Auto-rebuild should keep index current'
  end

  def test_categories_for_nonexistent_item
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'

    result = lsi.categories_for('nonexistent')

    assert_empty result, 'Should return empty array for nonexistent item'
  end

  # Numerical stability tests

  def test_identical_documents
    lsi = Classifier::LSI.new auto_rebuild: false

    # Identical documents could cause zero singular values
    lsi.add_item 'Exactly the same text', 'A'
    lsi.add_item 'Exactly the same text', 'A'
    lsi.add_item 'Different content here', 'B'

    # Should handle gracefully without crashing
    lsi.build_index

    refute_predicate lsi, :needs_rebuild?
  end

  def test_single_word_documents
    lsi = Classifier::LSI.new auto_rebuild: false

    # Very short documents could cause edge cases
    lsi.add_item 'dog', 'Animal'
    lsi.add_item 'cat', 'Animal'
    lsi.add_item 'car', 'Vehicle'

    # Should handle gracefully
    lsi.build_index

    refute_predicate lsi, :needs_rebuild?
  end

  def test_empty_word_hash_handling
    lsi = Classifier::LSI.new auto_rebuild: false

    # Documents with only stop words result in empty word hashes
    lsi.add_item 'the a an', 'StopWords'
    lsi.add_item 'Dogs are great', 'Animal'
    lsi.add_item 'Cats are nice', 'Animal'

    # Should handle gracefully
    lsi.build_index

    refute_predicate lsi, :needs_rebuild?
  end

  def test_large_similar_document_sets
    # Regression test for issue #72
    # When many similar documents create few unique terms (M < N),
    # native Ruby SVD returns transposed dimensions causing ErrDimensionMismatch
    lsi = Classifier::LSI.new auto_rebuild: false

    10.times do |i|
      lsi.add_item "This text deals with dogs. Dogs number #{i}.", 'Dog'
    end
    10.times do |i|
      lsi.add_item "This text deals with cats. Cats number #{i}.", 'Cat'
    end

    lsi.build_index

    result = lsi.classify('Dogs are great pets')

    assert_equal 'Dog', result
  end

  # Save/Load tests

  def test_as_json
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    data = lsi.as_json

    assert_instance_of Hash, data
    assert_equal 1, data[:version]
    assert_equal 'lsi', data[:type]
    assert_equal 3, data[:items].size
    assert data[:auto_rebuild]
  end

  def test_to_json
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    json = lsi.to_json
    data = JSON.parse(json)

    assert_equal 1, data['version']
    assert_equal 'lsi', data['type']
    assert_equal 3, data['items'].size
    assert data['auto_rebuild']
  end

  def test_from_json_with_string
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    json = lsi.to_json
    loaded = Classifier::LSI.from_json(json)

    assert_equal lsi.items.sort, loaded.items.sort
    assert_equal lsi.classify(@str1), loaded.classify(@str1)
  end

  def test_from_json_with_hash
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    hash = JSON.parse(lsi.to_json)
    loaded = Classifier::LSI.from_json(hash)

    assert_equal lsi.items.sort, loaded.items.sort
    assert_equal lsi.classify(@str1), loaded.classify(@str1)
  end

  def test_from_json_invalid_type
    invalid_json = { version: 1, type: 'invalid' }.to_json

    assert_raises(ArgumentError) { Classifier::LSI.from_json(invalid_json) }
  end

  def test_save_and_load
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'lsi.json')
      lsi.save_to_file(path)

      assert_path_exists path, 'Save should create file'

      loaded = Classifier::LSI.load_from_file(path)

      assert_equal lsi.items.sort, loaded.items.sort
      assert_equal 'Dog', loaded.classify(@str1)
      assert_equal 'Cat', loaded.classify(@str3)
    end
  end

  def test_save_load_preserves_classification
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'lsi.json')
      lsi.save_to_file(path)
      loaded = Classifier::LSI.load_from_file(path)

      # Verify classifications match
      assert_equal lsi.classify(@str1), loaded.classify(@str1)
      assert_equal lsi.classify('Dogs are nice'), loaded.classify('Dogs are nice')
      assert_equal lsi.classify('Cats are cute'), loaded.classify('Cats are cute')
    end
  end

  def test_save_load_preserves_auto_rebuild_setting
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.build_index

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'lsi.json')
      lsi.save_to_file(path)
      loaded = Classifier::LSI.load_from_file(path)

      refute loaded.auto_rebuild, 'Should preserve auto_rebuild: false setting'
    end
  end

  def test_loaded_lsi_can_continue_adding_items
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'lsi.json')
      lsi.save_to_file(path)
      loaded = Classifier::LSI.load_from_file(path)

      # Continue adding items to loaded LSI
      loaded.add_item @str3, 'Cat'
      loaded.add_item @str4, 'Cat'

      assert_equal 4, loaded.items.size
      assert_equal 'Cat', loaded.classify(@str3)
    end
  end

  def test_save_load_search_functionality
    lsi = Classifier::LSI.new
    [@str1, @str2, @str3, @str4, @str5].each { |x| lsi << x }

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'lsi.json')
      lsi.save_to_file(path)
      loaded = Classifier::LSI.load_from_file(path)

      # Verify search works after load
      assert_equal lsi.search('dog', 3), loaded.search('dog', 3)
    end
  end

  def test_json_round_trip_preserves_min_word_length
    lsi = Classifier::LSI.new(min_word_length: 5)
    lsi.add_item('hello world uniquebase', 'Topic')

    assert_equal 5, lsi.as_json[:min_word_length]

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'lsi.json')
      lsi.save_to_file(path)
      loaded = Classifier::LSI.load_from_file(path)

      assert_equal 5, loaded.instance_variable_get(:@min_word_length)

      loaded.add_item('zzz abc uniqueprobe', 'Topic')
      keys = loaded.as_json[:items]['zzz abc uniqueprobe'][:word_hash].keys

      assert_equal ['uniqueprob'], keys.sort
    end
  end

  def test_reload_restores_min_word_length
    storage = Classifier::Storage::Memory.new
    trained = Classifier::LSI.new(min_word_length: 5)
    trained.add_item('hello world uniquebase', 'Topic')
    trained.storage = storage
    trained.save

    lsi = Classifier::LSI.new
    lsi.storage = storage
    lsi.reload

    assert_equal 5, lsi.instance_variable_get(:@min_word_length)

    lsi.add_item('zzz abc uniqueprobe', 'Topic')
    keys = lsi.as_json[:items]['zzz abc uniqueprobe'][:word_hash].keys

    assert_equal ['uniqueprob'], keys.sort
  end

  def test_from_json_without_min_word_length_uses_config_default
    lsi = Classifier::LSI.new(min_word_length: 5)
    lsi.add_item('hello world uniquebase', 'Topic')
    hash = JSON.parse(lsi.to_json)
    hash.delete('min_word_length')

    original = Classifier.config.min_word_length
    begin
      Classifier.config.min_word_length = 4
      loaded = Classifier::LSI.from_json(hash)

      assert_equal 4, loaded.instance_variable_get(:@min_word_length)
    ensure
      Classifier.config.min_word_length = original
    end
  end

  # Cutoff parameter validation tests (Issue #67)

  def test_build_index_cutoff_validation_too_low
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_raises(ArgumentError) { lsi.build_index(0.0) }
    assert_raises(ArgumentError) { lsi.build_index(-0.5) }
  end

  def test_build_index_cutoff_validation_too_high
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_raises(ArgumentError) { lsi.build_index(1.0) }
    assert_raises(ArgumentError) { lsi.build_index(1.5) }
  end

  def test_build_index_cutoff_validation_valid_range
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    # Should not raise for valid cutoffs
    lsi.build_index(0.01)
    lsi.build_index(0.5)
    lsi.build_index(0.99)
  end

  def test_build_index_very_small_cutoff_no_negative_index
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    lsi.build_index(0.01)

    assert_equal 'Dog', lsi.classify(@str1)
    refute_nil lsi.singular_values
  end

  def test_classify_cutoff_validation
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_raises(ArgumentError) { lsi.classify(@str1, 0.0) }
    assert_raises(ArgumentError) { lsi.classify(@str1, 1.0) }
    assert_raises(ArgumentError) { lsi.classify(@str1, -0.1) }
    assert_raises(ArgumentError) { lsi.classify(@str1, 1.5) }
  end

  def test_vote_cutoff_validation
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_raises(ArgumentError) { lsi.vote(@str1, 0.0) }
    assert_raises(ArgumentError) { lsi.vote(@str1, 1.0) }
  end

  def test_classify_with_confidence_cutoff_validation
    lsi = Classifier::LSI.new
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'

    assert_raises(ArgumentError) { lsi.classify_with_confidence(@str1, 0.0) }
    assert_raises(ArgumentError) { lsi.classify_with_confidence(@str1, 1.0) }
  end

  # Singular value introspection tests (Issue #67)

  def test_singular_values_nil_before_build
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    assert_nil lsi.singular_values
  end

  def test_singular_values_populated_after_build
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.build_index

    refute_nil lsi.singular_values
    assert_instance_of Array, lsi.singular_values
    assert(lsi.singular_values.all?(Numeric))
    assert_predicate lsi.singular_values.size, :positive?
  end

  def test_singular_values_sorted_descending
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'
    lsi.build_index

    values = lsi.singular_values
    sorted = values.sort.reverse

    assert_equal sorted, values, 'Singular values should be sorted in descending order'
  end

  def test_singular_value_spectrum_nil_before_build
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'

    assert_nil lsi.singular_value_spectrum
  end

  def test_singular_value_spectrum_structure
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'
    lsi.build_index

    spectrum = lsi.singular_value_spectrum

    refute_nil spectrum
    assert_instance_of Array, spectrum

    # Each entry should have required keys
    spectrum.each_with_index do |entry, i|
      assert_equal i, entry[:dimension]
      assert entry.key?(:value)
      assert entry.key?(:percentage)
      assert entry.key?(:cumulative_percentage)
    end
  end

  def test_singular_value_spectrum_percentages
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'
    lsi.build_index

    spectrum = lsi.singular_value_spectrum

    # Individual percentages should sum to 1
    total_pct = spectrum.sum { |e| e[:percentage] }

    assert_in_delta 1.0, total_pct, 0.001

    # Cumulative should reach 1.0 at the end
    assert_in_delta 1.0, spectrum.last[:cumulative_percentage], 0.001

    # Cumulative should be monotonically increasing
    spectrum.each_cons(2) do |a, b|
      assert_operator a[:cumulative_percentage], :<=, b[:cumulative_percentage]
    end
  end

  def test_singular_value_spectrum_for_tuning
    lsi = Classifier::LSI.new auto_rebuild: false
    lsi.add_item @str1, 'Dog'
    lsi.add_item @str2, 'Dog'
    lsi.add_item @str3, 'Cat'
    lsi.add_item @str4, 'Cat'
    lsi.add_item @str5, 'Bird'
    lsi.build_index

    spectrum = lsi.singular_value_spectrum

    # Find how many dimensions capture 75% of variance (the default cutoff)
    dims_for_threshold = spectrum.find_index { |e| e[:cumulative_percentage] >= 0.75 }

    # This should be usable for tuning decisions
    refute_nil dims_for_threshold, 'Should be able to find dimensions for 75% variance'
    assert_operator dims_for_threshold, :<, spectrum.size, 'Some dimensions should be below 75% threshold'
  end

  private

  def lsi_with_tied_scores
    lsi = Classifier::LSI.new(auto_rebuild: false)
    15.times { |i| lsi.add_item("cats number#{'x' * (i + 1)}", 'Cat') }
    15.times { |i| lsi.add_item("dogs count#{'y' * (i + 1)}", 'Dog') }
    lsi.build_index
    lsi
  end
end
