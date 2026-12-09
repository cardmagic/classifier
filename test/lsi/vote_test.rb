require_relative '../test_helper'

class LSIVoteTest < Minitest::Test
  TOPICS = %w[meeting lunch project report schedule weekend family dinner office travel].freeze
  QUERY = 'call now to claim your free cash prize'.freeze
  VOTE_RULES = %i[nearest sum].freeze
  NO_MATCH_QUERIES = ['quantum chromodynamics', '', 'the and of to is'].freeze

  # 60 loosely related ham items and 2 close spam items: the imbalanced case
  # where summing over 30% of the index lets the larger category win.
  def imbalanced_index(**)
    lsi = Classifier::LSI.new(auto_rebuild: false, **)
    60.times do |i|
      lsi.add_item("ham#{i}", 'ham') { "call me now about the #{TOPICS[i % 10]} #{TOPICS[(i + 3) % 10]} today" }
    end
    lsi.add_item('spam0', 'spam') { 'win free prize cash call now' }
    lsi.add_item('spam1', 'spam') { 'free cash prize claim winner' }
    lsi.build_index
    lsi
  end

  def dog_cat_index(**)
    lsi = Classifier::LSI.new(**)
    lsi.add(dog: 'dog puppy canine bark fetch', cat: 'cat kitten feline meow purr')
    lsi
  end

  def assert_zero_votes_still_classify(lsi)
    NO_MATCH_QUERIES.each do |query|
      votes = lsi.vote(query)

      refute_empty votes, "vote(#{query.inspect})"
      assert_predicate votes.values.sum, :zero?, "vote(#{query.inspect}) = #{votes.inspect}"
      assert_includes votes.keys, lsi.classify(query), "classify(#{query.inspect})"
      assert_equal [nil, nil], lsi.classify_with_confidence(query), "classify_with_confidence(#{query.inspect})"
    end
  end

  def assert_no_category(lsi, rule)
    assert_empty lsi.vote('dog puppy'), "vote: #{rule}"
    assert_nil lsi.classify('dog puppy'), "classify, vote: #{rule}"
    assert_equal [nil, nil], lsi.classify_with_confidence('dog puppy'), "classify_with_confidence, vote: #{rule}"
  end

  def test_defaults
    lsi = Classifier::LSI.new

    assert_equal :nearest, lsi.vote_rule
    assert_equal Classifier::LSI::DEFAULT_VOTE_NEIGHBORS, lsi.vote_neighbors
  end

  def test_nearest_vote_is_not_won_by_the_larger_category
    lsi = imbalanced_index

    assert_equal 'spam', lsi.classify(QUERY)
    votes = lsi.vote(QUERY)

    assert_operator votes['spam'], :>, votes.fetch('ham', 0.0)
  end

  def test_sum_vote_keeps_the_old_rule
    lsi = imbalanced_index(vote: :sum)

    assert_equal 'ham', lsi.classify(QUERY)
    assert_equal 'ham', lsi.classify_with_confidence(QUERY).first
  end

  def test_nearest_vote_counts_only_vote_neighbors_items
    lsi = imbalanced_index(vote_neighbors: 1)
    votes = lsi.vote(QUERY)

    assert_equal ['spam'], votes.keys
    assert_equal ['spam', 1.0], lsi.classify_with_confidence(QUERY)
  end

  def test_cutoff_still_caps_the_neighbors
    lsi = imbalanced_index(vote_neighbors: 50)

    # 62 items * 0.05 rounds to 3 neighbors, fewer than vote_neighbors.
    assert_operator lsi.vote(QUERY, 0.05).values.sum, :<=, 3.0 + 1e-9
    assert_operator lsi.vote(QUERY).values.sum, :>, 3.0
  end

  def test_confidence_is_a_share_between_zero_and_one
    lsi = imbalanced_index
    category, confidence = lsi.classify_with_confidence(QUERY)

    assert_equal 'spam', category
    assert_operator confidence, :>, 0.0
    assert_operator confidence, :<=, 1.0
  end

  def test_single_item_index_classifies_as_that_item
    lsi = Classifier::LSI.new
    lsi.add_item('only', 'solo') { 'the only document here' }

    assert_equal 'solo', lsi.classify('anything at all')
    assert_equal({ 'solo' => 1.0 }, lsi.vote('anything at all'))
    assert_equal ['solo', 1.0], lsi.classify_with_confidence('anything at all')
  end

  def test_window_that_rounds_to_zero_still_votes
    lsi = Classifier::LSI.new
    lsi.add_item('dog', 'dog') { 'dog puppy bark' }
    lsi.add_item('cat', 'cat') { 'cat kitten meow' }

    # 2 items * 0.1 rounds to 0, which uses the whole index, as the :sum rule does.
    assert_equal 'dog', lsi.classify('puppy bark', 0.1)
  end

  def test_nearest_vote_classify_returns_a_zero_vote_category
    assert_zero_votes_still_classify(dog_cat_index)
  end

  def test_sum_vote_classify_returns_a_zero_vote_category
    assert_zero_votes_still_classify(dog_cat_index(vote: :sum))
  end

  def test_classify_returns_nil_when_no_item_has_a_category
    VOTE_RULES.each do |rule|
      lsi = Classifier::LSI.new(vote: rule)
      lsi << 'dog puppy canine bark fetch'
      lsi << 'cat kitten feline meow purr'

      assert_no_category(lsi, rule)
    end
  end

  def test_classify_returns_nil_on_an_empty_index
    VOTE_RULES.each { |rule| assert_no_category(Classifier::LSI.new(vote: rule), rule) }
  end

  def test_classify_returns_nil_on_an_unbuilt_index
    VOTE_RULES.each do |rule|
      lsi = dog_cat_index(vote: rule, auto_rebuild: false)

      assert_predicate lsi, :needs_rebuild?
      assert_no_category(lsi, rule)
    end
  end

  def test_rejects_invalid_vote_options
    assert_raises(ArgumentError) { Classifier::LSI.new(vote: :majority) }
    assert_raises(ArgumentError) { Classifier::LSI.new(vote_neighbors: 0) }
    assert_raises(ArgumentError) { Classifier::LSI.new(vote_neighbors: 2.5) }
  end

  def test_vote_settings_survive_json_round_trip
    lsi = imbalanced_index(vote: :sum, vote_neighbors: 7)
    loaded = Classifier::LSI.from_json(lsi.to_json)

    assert_equal :sum, loaded.vote_rule
    assert_equal 7, loaded.vote_neighbors
    assert_equal 'ham', loaded.classify(QUERY)
  end

  def test_json_without_vote_settings_uses_the_defaults
    data = JSON.parse(imbalanced_index(vote: :sum).to_json)
    data.delete('vote')
    data.delete('vote_neighbors')
    loaded = Classifier::LSI.from_json(data)

    assert_equal :nearest, loaded.vote_rule
    assert_equal Classifier::LSI::DEFAULT_VOTE_NEIGHBORS, loaded.vote_neighbors
  end

  def test_vote_settings_survive_marshal
    loaded = Marshal.load(Marshal.dump(imbalanced_index(vote: :sum, vote_neighbors: 4)))

    assert_equal :sum, loaded.vote_rule
    assert_equal 4, loaded.vote_neighbors
  end
end
