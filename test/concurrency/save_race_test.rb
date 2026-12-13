require_relative '../test_helper'

# Saving must not lose training that happens while the save is writing, and
# the snapshot it writes must be taken under the classifier's lock.
class SaveRaceTest < Minitest::Test
  # A storage that runs a block in the middle of each write, the way a second
  # thread can train while a slow store (a file, Redis, S3) is being written.
  class MidWriteStorage < Classifier::Storage::Memory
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
    knn: -> { Classifier::KNN.new }
  }.freeze

  def train(classifier, text)
    case classifier
    when Classifier::LSI, Classifier::KNN then classifier.add(spam: text)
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
  end
end
