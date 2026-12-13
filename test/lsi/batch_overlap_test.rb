require_relative '../test_helper'

# Two batch adds that overlap must not leave auto_rebuild switched off.
class LSIBatchOverlapTest < Minitest::Test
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
end
