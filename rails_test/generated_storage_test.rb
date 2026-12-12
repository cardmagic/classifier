require_relative 'test_helper'

class GeneratedStorageTest < Minitest::Test
  APP_ROOT = File.expand_path('../tmp/rails_test/app', __dir__)

  def self.install_generated_app
    FileUtils.rm_rf(APP_ROOT)
    Classifier::Generators::InstallGenerator.start(['--quiet'], destination_root: APP_ROOT)
    ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
    ActiveRecord::Migration.verbose = false
    Object.const_set(:ApplicationRecord, Class.new(ActiveRecord::Base) { self.abstract_class = true })
    Dir.glob(File.join(APP_ROOT, '{db/migrate,app/models}/*.rb')).each { |path| load path }
    CreateTrainedClassifiers.migrate(:up)
  end

  install_generated_app

  def setup
    TrainedClassifier.delete_all
  end

  def test_bayes_round_trips_through_the_database
    classifier = trained_bayes
    classifier.storage = ClassifierStorage.new(key: 'k')
    classifier.save

    loaded = Classifier::Bayes.load(storage: ClassifierStorage.new(key: 'k'))

    assert_equal 'Spam', classifier.classify('cheap pills now')
    assert_equal 'Spam', loaded.classify('cheap pills now')
    assert_equal classifier.classifications('see you at lunch'), loaded.classifications('see you at lunch')
  end

  def test_second_save_updates_the_one_row
    classifier = trained_bayes
    classifier.storage = ClassifierStorage.new(key: 'k')
    classifier.save
    first_updated_at = TrainedClassifier.find_by!(key: 'k').updated_at
    sleep 0.05
    classifier.train(ham: 'the standup moved to ten')
    classifier.save

    assert_equal 1, TrainedClassifier.count
    assert_operator TrainedClassifier.sole.updated_at, :>, first_updated_at
    assert_equal classifier.to_json, TrainedClassifier.sole.data
  end

  def test_exists_and_delete_act_on_one_key
    storage = ClassifierStorage.new(key: 'a')

    refute_predicate storage, :exists?

    storage.write('alpha')
    ClassifierStorage.new(key: 'b').write('beta')

    assert_predicate storage, :exists?

    storage.delete

    refute_predicate storage, :exists?
    assert_equal 'beta', ClassifierStorage.new(key: 'b').read
  end

  def test_read_on_a_missing_key_returns_nil
    assert_nil ClassifierStorage.new(key: 'missing').read
  end

  def test_load_on_a_missing_key_raises_storage_error
    assert_raises(Classifier::StorageError) { Classifier::Bayes.load(storage: ClassifierStorage.new(key: 'missing')) }
  end

  def test_payload_over_one_megabyte_round_trips_unchanged
    payload = Array.new(150_000) { |index| "word#{index}" }.join(' ')
    storage = ClassifierStorage.new(key: 'large')
    storage.write(payload)

    assert_operator payload.bytesize, :>, 1_048_576
    assert_equal payload, storage.read
  end

  def test_reads_see_a_save_from_another_process_while_the_query_cache_is_on
    storage = ClassifierStorage.new(key: 'k')

    TrainedClassifier.cache do
      refute_predicate storage, :exists?
      assert_nil storage.read

      insert_outside_active_record(key: 'k', data: 'saved elsewhere')

      assert_predicate storage, :exists?
      assert_equal 'saved elsewhere', storage.read
    end
  end

  def test_write_names_the_key_as_conflict_target_when_the_adapter_supports_it
    assert_equal({ unique_by: :key }, captured_upsert_options(conflict_target: true))
  end

  def test_write_omits_the_conflict_target_when_the_adapter_does_not_support_it
    assert_empty captured_upsert_options(conflict_target: false)
  end

  private

  def trained_bayes
    classifier = Classifier::Bayes.new('Spam', 'Ham')
    classifier.train(spam: ['Buy cheap pills now', 'You won a cash prize'])
    classifier.train(ham: ['Lunch meeting at noon', 'See you at the standup tomorrow'])
    classifier
  end

  def insert_outside_active_record(key:, data:)
    TrainedClassifier.with_connection do |connection|
      connection.raw_connection.execute(
        'INSERT INTO trained_classifiers (key, data, created_at, updated_at) VALUES (?, ?, 0, 0)', [key, data]
      )
    end
  end

  def captured_upsert_options(conflict_target:)
    captured = nil
    connection = TrainedClassifier.with_connection(&:itself)
    with_singleton_method(connection, :supports_insert_conflict_target?, -> { conflict_target }) do
      with_singleton_method(TrainedClassifier, :upsert, ->(_attributes, **options) { captured = options }) do
        ClassifierStorage.new(key: 'k').write('data')
      end
    end
    captured
  end

  def with_singleton_method(object, name, body)
    object.define_singleton_method(name, &body)
    yield
  ensure
    object.singleton_class.remove_method(name)
  end
end
