require_relative '../test_helper'

# Two batch adds that overlap must not leave auto_rebuild switched off.
class LSIBatchOverlapTest < Minitest::Test
  INDEXED_DOCUMENTS = ['dogs are loyal friends', 'cats nap in the sun', 'horses run in the field'].freeze

  def test_overlapping_add_batch_calls_keep_auto_rebuild_on
    lsi = Classifier::LSI.new(auto_rebuild: true)
    in_second_batch = Queue.new
    finish_second = Queue.new
    second = nil

    lsi.add_batch(batch_size: 1, Dog: ['dogs are loyal', 'puppies are cute']) do |progress|
      next unless progress.current_batch == 1

      second = Thread.new do
        lsi.add_batch(batch_size: 1, Cat: ['cats nap all day', 'kittens play']) do
          in_second_batch << true
          finish_second.pop
        end
      end
      in_second_batch.pop
    end
    finish_second << true
    finish_second << true
    second.join

    assert lsi.auto_rebuild, 'auto_rebuild was left off after overlapping batches'
    refute_predicate lsi, :needs_rebuild?

    lsi.add(Bird: 'birds sing in the morning')

    refute_predicate lsi, :needs_rebuild?, 'a plain add after the batches did not rebuild'
  end

  def test_overlapping_train_from_stream_calls_keep_auto_rebuild_on
    lsi = Classifier::LSI.new(auto_rebuild: true)
    in_second_batch = Queue.new
    finish_second = Queue.new
    second = nil

    lsi.train_from_stream(:Dog, StringIO.new("dogs are loyal\npuppies are cute\n"), batch_size: 1) do |progress|
      next unless progress.current_batch == 1

      second = Thread.new do
        lsi.train_from_stream(:Cat, StringIO.new("cats nap all day\nkittens play\n"), batch_size: 1) do
          in_second_batch << true
          finish_second.pop
        end
      end
      in_second_batch.pop
    end
    finish_second << true
    finish_second << true
    second.join

    assert lsi.auto_rebuild, 'auto_rebuild was left off after overlapping streams'
    refute_predicate lsi, :needs_rebuild?
  end

  def test_removing_an_item_during_a_batch_waits_for_the_batch_rebuild
    lsi = Classifier::LSI.new(auto_rebuild: true)
    lsi.add(Dog: 'dogs are loyal friends', Cat: 'cats nap in the sun')
    rebuilds = 0
    lsi.singleton_class.prepend(Module.new do
      define_method(:build_index) do |*args, **kwargs|
        rebuilds += 1
        super(*args, **kwargs)
      end
    end)

    lsi.add_batch(batch_size: 1, Bird: ['birds sing at dawn', 'parrots talk']) do |progress|
      lsi.remove_item('cats nap in the sun') if progress.current_batch == 1
    end

    assert_equal 1, rebuilds, 'a removal during the batch rebuilt the index before the batch ended'
    refute_predicate lsi, :needs_rebuild?
  end

  [true, false].each do |auto_rebuild|
    define_method("test_replacing_items_in_an_incremental_batch_builds_once_with_auto_rebuild_#{auto_rebuild}") do
      lsi = incremental_index(auto_rebuild: auto_rebuild)
      builds = count_builds(lsi)

      lsi.add_batch(Pet: INDEXED_DOCUMENTS)

      assert_equal 1, builds.size
      refute_predicate lsi, :needs_rebuild?
      assert_predicate lsi, :incremental_enabled?
      assert_equal 'Pet', lsi.classify('dogs loyal friends')
    end
  end

  def test_replacing_an_item_outside_a_batch_keeps_the_incremental_index_current
    lsi = incremental_index(auto_rebuild: false)
    builds = count_builds(lsi)

    lsi.add_item(INDEXED_DOCUMENTS.first, 'Pet')

    assert_equal 1, builds.size
    refute_predicate lsi, :needs_rebuild?
  end

  def test_a_batch_without_replaced_items_leaves_the_build_to_the_caller
    lsi = incremental_index(auto_rebuild: false)
    lsi.add_batch(Pet: INDEXED_DOCUMENTS)
    lsi.remove_item(INDEXED_DOCUMENTS.first)
    builds = count_builds(lsi)

    lsi.add_batch(Bird: ['birds sing at dawn'])

    assert_empty builds
    assert_predicate lsi, :needs_rebuild?
  end

  def test_new_words_in_an_incremental_batch_build_once_at_its_end
    [true, false].each do |auto_rebuild|
      lsi = incremental_index(auto_rebuild: auto_rebuild)
      builds = count_builds(lsi)
      builds_during_the_batch = nil

      lsi.add_batch(Science: ['quantum particles carry energy', 'planets orbit distant stars']) do
        builds_during_the_batch = builds.size
      end

      assert_equal 0, builds_during_the_batch
      assert_equal 1, builds.size
      refute_predicate lsi, :needs_rebuild?
      assert_equal 'Science', lsi.classify('distant planets')
    end
  end

  def test_ranked_stems_stay_correct_when_a_batch_ends_incremental_mode
    lsi = incremental_index(auto_rebuild: false)
    document = INDEXED_DOCUMENTS.last
    expected = lsi.highest_ranked_stems(document, 3)
    during_the_batch = nil

    lsi.add_batch(Science: ['quantum particles carry energy']) do
      during_the_batch = lsi.highest_ranked_stems(document, 3)
    end

    assert_equal expected, during_the_batch
    refute_predicate lsi, :incremental_enabled?
  end

  %i[dup clone].each do |copy_method|
    define_method("test_#{copy_method}_during_a_batch_is_not_in_the_batch") do
      lsi = Classifier::LSI.new
      copy = nil
      lsi.add_batch(Animal: INDEXED_DOCUMENTS) { copy = lsi.public_send(copy_method) }

      copy.add(Bird: 'birds sing at dawn')

      refute_predicate copy, :needs_rebuild?
      builds = count_builds(copy)
      copy.add_batch(Fish: ['fish swim in the sea', 'sharks hunt at night'])

      assert_equal 1, builds.size
      refute_predicate copy, :needs_rebuild?
    end
  end

  def test_copy_does_not_take_over_the_build_that_a_batch_requested
    lsi = incremental_index(auto_rebuild: false)
    copy = nil
    lsi.add_batch(Pet: INDEXED_DOCUMENTS) { copy = lsi.dup }
    builds = count_builds(copy)

    copy.add_batch(Bird: ['birds sing at dawn'])

    assert_empty builds
  end

  def test_a_batch_killed_before_it_starts_does_not_change_later_batches
    lsi = Classifier::LSI.new
    waiting = nil
    lsi.synchronize do
      waiting = Thread.new { lsi.add_batch(Animal: ['dogs are loyal friends']) }
      Thread.pass until waiting.stop?
      waiting.kill
    end
    waiting.join
    builds = count_builds(lsi)

    lsi.add_batch(Animal: INDEXED_DOCUMENTS)

    assert_equal 1, builds.size
    refute_predicate lsi, :needs_rebuild?
  end

  def test_a_batch_killed_at_its_end_does_not_change_later_batches
    lsi = Classifier::LSI.new
    at_the_end = Queue.new
    locked = Queue.new
    batch = Thread.new do
      lsi.send(:batching) do
        at_the_end << true
        locked.pop
      end
    end
    at_the_end.pop
    lsi.synchronize do
      locked << true
      Thread.pass until batch.stop? && locked.empty? && locked.num_waiting.zero?
      batch.kill
    end
    batch.join
    builds = count_builds(lsi)

    lsi.add_batch(Animal: INDEXED_DOCUMENTS)

    assert_equal 1, builds.size
    refute_predicate lsi, :needs_rebuild?
  end

  private

  def incremental_index(auto_rebuild:)
    lsi = Classifier::LSI.new(incremental: true, auto_rebuild: false)
    lsi.add(Animal: INDEXED_DOCUMENTS)
    lsi.build_index
    lsi.auto_rebuild = auto_rebuild
    lsi
  end

  def count_builds(lsi)
    builds = []
    lsi.singleton_class.prepend(Module.new do
      define_method(:make_word_list) do
        builds << true
        super()
      end
    end)
    builds
  end
end
