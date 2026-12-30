require_relative '../test_helper'

# Saving must not lose training that happens while the save is writing, and
# the snapshot it writes must be taken under the classifier's lock.
class SaveRaceTest < Minitest::Test
  # A storage that runs a block in the middle of each write, the way a second
  # thread can train while a slow store (a file, Redis, S3) is being written.
  class MidWriteStorage < Classifier::Storage::Memory
    attr_writer :during_write

    def initialize(&during_write)
      super()
      @during_write = during_write
    end

    def write(data)
      hook = @during_write
      @during_write = nil
      hook&.call
      super
    end
  end

  class FailingStorage < Classifier::Storage::Memory
    def write(_data) = raise(IOError, 'disk full')
  end

  CLASSIFIERS = {
    bayes: -> { Classifier::Bayes.new('Spam', 'Ham') },
    logistic_regression: -> { Classifier::LogisticRegression.new('Spam', 'Ham') },
    lsi: -> { Classifier::LSI.new(auto_rebuild: false) },
    knn: -> { Classifier::KNN.new },
    tfidf: -> { Classifier::TFIDF.new }
  }.freeze

  def train(classifier, text)
    case classifier
    when Classifier::LSI, Classifier::KNN then classifier.add(spam: text)
    when Classifier::TFIDF then classifier.fit([text])
    else classifier.train(spam: text)
    end
  end

  CLASSIFIERS.each do |name, build|
    define_method("test_#{name}_training_during_a_save_stays_unsaved") do
      classifier = build.call
      train(classifier, 'first document')
      classifier.storage = MidWriteStorage.new { train(classifier, 'second document') }

      classifier.save

      assert_predicate classifier, :dirty?, 'training that landed during the write was marked saved'
      refute_includes classifier.storage.read, 'second'
      assert_raises(Classifier::UnsavedChangesError) { classifier.reload }
    end

    define_method("test_#{name}_failed_save_stays_dirty") do
      classifier = build.call
      train(classifier, 'first document')
      classifier.storage = FailingStorage.new

      assert_raises(IOError) { classifier.save }
      assert_predicate classifier, :dirty?
    end

    define_method("test_#{name}_killed_save_stays_dirty") do
      classifier = build.call
      train(classifier, 'first document')
      in_write = Queue.new
      classifier.storage = MidWriteStorage.new do
        in_write << true
        sleep
      end

      saver = Thread.new { classifier.save }
      in_write.pop
      saver.kill
      saver.join

      assert_predicate classifier, :dirty?, 'a save killed before its write finished was marked saved'
    end

    define_method("test_#{name}_to_json_waits_for_the_lock") do
      classifier = build.call
      train(classifier, 'first document')
      reader = nil

      classifier.synchronize do
        reader = Thread.new { classifier.to_json }

        refute reader.join(0.2), 'to_json read the model while another thread held its lock'
      end

      assert_includes reader.value, 'document'
    end

    define_method("test_#{name}_copy_made_during_a_save_is_unsaved_until_it_reloads") do
      classifier = build.call
      train(classifier, 'first document')
      storage = MidWriteStorage.new
      classifier.storage = storage
      copy = nil
      storage.during_write = -> { copy = classifier.dup }

      classifier.save

      assert_predicate copy, :dirty?, 'a copy made before the write finished was marked saved'
      copy.reload!

      refute_predicate copy, :dirty?, 'the copy still counts the save of the original'
    end

    define_method("test_#{name}_copy_made_during_a_save_can_save_at_once") do
      classifier = build.call
      train(classifier, 'first document')
      copy = nil
      classifier.storage = MidWriteStorage.new do
        copy = classifier.dup
        copy.storage = Classifier::Storage::Memory.new
        copy.save
      end

      classifier.save

      refute_predicate copy, :dirty?
      assert_equal classifier.storage.read, copy.storage.read
    end

    define_method("test_#{name}_reload_during_a_save_is_refused") do
      classifier = build.call
      train(classifier, 'first document')
      storage = MidWriteStorage.new
      classifier.storage = storage
      classifier.save
      train(classifier, 'second document')
      reload_error = nil
      storage.during_write = lambda do
        classifier.reload
      rescue StandardError => e
        reload_error = e
      end

      classifier.save

      assert_kind_of Classifier::UnsavedChangesError, reload_error,
                     'reload ran while a save was still writing'
      assert_includes storage.read, 'second'
    end

    define_method("test_#{name}_an_older_save_never_lands_after_a_newer_one") do
      classifier = build.call
      train(classifier, 'first document')
      in_write = Queue.new
      finish_write = Queue.new
      storage = MidWriteStorage.new do
        in_write << true
        finish_write.pop
      end
      classifier.storage = storage

      older = Thread.new { classifier.save }
      in_write.pop
      train(classifier, 'second document')
      newer = Thread.new { classifier.save }
      Thread.pass while newer.alive? && newer.status != 'sleep'
      finish_write << true
      [older, newer].each(&:join)

      assert_includes storage.read, 'second', 'the older snapshot was written last'
      refute_predicate classifier, :dirty?
    end
  end

  def test_knn_save_in_the_middle_of_an_add_leaves_it_unsaved
    knn = Classifier::KNN.new
    knn.add(spam: 'first document')
    knn.storage = Classifier::Storage::Memory.new
    lsi = knn.instance_variable_get(:@lsi)
    lsi.singleton_class.prepend(Module.new do
      define_method(:add) do |**items|
        knn.save
        super(**items)
      end
    end)

    knn.add(spam: 'second document')

    assert_predicate knn, :dirty?, 'an add that finished after the save was marked saved'
  end

  def test_knn_save_in_the_middle_of_a_remove_leaves_it_unsaved
    knn = Classifier::KNN.new
    knn.add(spam: 'first document', ham: 'second document')
    knn.storage = Classifier::Storage::Memory.new
    lsi = knn.instance_variable_get(:@lsi)
    lsi.singleton_class.prepend(Module.new do
      define_method(:remove_item) do |item|
        knn.save
        super(item)
      end
    end)

    knn.remove_item('second document')

    assert_predicate knn, :dirty?, 'a removal that finished after the save was marked saved'
  end

  %i[dup clone].each do |copy_method|
    define_method("test_knn_#{copy_method}_in_the_middle_of_an_add_can_be_saved") do
      knn = Classifier::KNN.new
      knn.add(spam: 'first document')
      knn.storage = Classifier::Storage::Memory.new
      knn.save
      copy = nil
      knn.instance_variable_get(:@lsi).singleton_class.prepend(Module.new do
        define_method(:add) do |**items|
          copy = knn.public_send(copy_method)
          super(**items)
        end
      end)

      knn.add(ham: 'second document')

      assert_predicate copy, :dirty?, 'the copy shares the index that the add changed'
      copy.save

      refute_predicate copy, :dirty?, 'the copy still counts the add of the original'
    end
  end

  def test_knn_add_killed_before_it_starts_is_not_a_change
    knn = Classifier::KNN.new
    knn.storage = Classifier::Storage::Memory.new
    knn.add(spam: 'first document')
    knn.save
    waiting = nil
    knn.synchronize do
      waiting = Thread.new { knn.add(ham: 'second document') }
      Thread.pass until waiting.stop?
      waiting.kill
    end
    waiting.join

    refute_predicate knn, :dirty?
    assert_equal ['first document'], knn.items
  end

  def test_knn_add_killed_at_its_end_can_be_saved
    knn = Classifier::KNN.new
    knn.storage = Classifier::Storage::Memory.new
    at_the_end = Queue.new
    locked = Queue.new
    change = Thread.new do
      knn.send(:changing) do
        at_the_end << true
        locked.pop
      end
    end
    at_the_end.pop
    knn.synchronize do
      locked << true
      Thread.pass until change.stop? && locked.empty? && locked.num_waiting.zero?
      change.kill
    end
    change.join

    assert_predicate knn, :dirty?
    knn.save

    refute_predicate knn, :dirty?, 'the model still counts the add of the killed thread'
  end

  def test_knn_reload_in_the_middle_of_an_add_is_refused
    knn = Classifier::KNN.new
    knn.add(spam: 'first document')
    knn.storage = Classifier::Storage::Memory.new
    knn.save
    reload_error = nil
    lsi = knn.instance_variable_get(:@lsi)
    lsi.singleton_class.prepend(Module.new do
      define_method(:add) do |**items|
        knn.save
        begin
          knn.reload
        rescue StandardError => e
          reload_error = e
        end
        super(**items)
      end
    end)

    knn.add(ham: 'second document')

    assert_kind_of Classifier::UnsavedChangesError, reload_error, 'reload ran while an add was unfinished'
    assert_includes knn.items, 'second document'
  end

  def test_knn_reload_in_the_middle_of_a_remove_is_refused
    knn = Classifier::KNN.new
    knn.add(spam: 'first document', ham: 'second document')
    knn.storage = Classifier::Storage::Memory.new
    knn.save
    reload_error = nil
    lsi = knn.instance_variable_get(:@lsi)
    lsi.singleton_class.prepend(Module.new do
      define_method(:remove_item) do |item|
        begin
          knn.reload
        rescue StandardError => e
          reload_error = e
        end
        super(item)
      end
    end)

    knn.remove_item('second document')

    assert_kind_of Classifier::UnsavedChangesError, reload_error, 'reload ran while a removal was unfinished'
    refute_includes knn.items, 'second document'
  end
end
