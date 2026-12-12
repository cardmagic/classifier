require_relative 'test_helper'
require 'open3'

class InstallGeneratorTest < Rails::Generators::TestCase
  tests Classifier::Generators::InstallGenerator
  destination File.expand_path('../tmp/rails_test/generator', __dir__)
  setup :prepare_destination

  FIRST_RUN_PATTERN = 'ClassifierStorage.new(key: "spam").exists? ? ' \
                      'Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam")) : ' \
                      'Classifier::Bayes.new("Spam", "Ham")'.freeze

  DISCOVERY_SCRIPT = <<~RUBY.freeze
    require 'rails/generators'
    require 'classifier'
    abort 'The generator is loaded before the lookup.' if defined?(Classifier::Generators)
    print Rails::Generators.find_by_namespace('classifier:install')
  RUBY

  def test_rails_finds_the_generator_by_name_in_a_new_process
    output, errors, status = Open3.capture3(RbConfig.ruby, '-e', DISCOVERY_SCRIPT)

    assert_predicate status, :success?, errors
    assert_equal 'Classifier::Generators::InstallGenerator', output
  end

  def test_creates_only_the_migration_model_and_storage_class
    run_generator

    created = Dir.glob('**/*', base: destination_root).select { |path| File.file?(File.join(destination_root, path)) }

    assert_equal 3, created.size
    assert_migration 'db/migrate/create_trained_classifiers.rb'
    assert_file 'app/models/trained_classifier.rb'
    assert_file 'app/models/classifier_storage.rb'
  end

  def test_migration_creates_the_table_with_constraints
    run_generator

    assert_migration 'db/migrate/create_trained_classifiers.rb' do |migration|
      assert_includes migration, "class CreateTrainedClassifiers < ActiveRecord::Migration[#{ActiveRecord::Migration.current_version}]"
      assert_includes migration, 'create_table :trained_classifiers do |t|'
      assert_includes migration, 't.string :key, null: false'
      assert_includes migration, 't.text :data, null: false, limit: 16_777_215'
      assert_includes migration, 't.timestamps'
      assert_includes migration, 'add_index :trained_classifiers, :key, unique: true'
    end
  end

  def test_model_validates_key_and_data
    run_generator

    assert_file 'app/models/trained_classifier.rb' do |model|
      assert_includes model, 'class TrainedClassifier < ApplicationRecord'
      assert_includes model, 'validates :key, presence: true, uniqueness: true'
      assert_includes model, 'validates :data, presence: true'
    end
  end

  def test_storage_class_implements_the_storage_contract
    run_generator

    assert_file 'app/models/classifier_storage.rb' do |storage|
      assert_includes storage, 'class ClassifierStorage < Classifier::Storage::Base'
      assert_match(/def initialize\(key:\)\n\s+super\(\)\n\s+@key = key/, storage)
      ['write(data)', 'read', 'delete', 'exists?'].each { |name| assert_match(/^\s+def #{Regexp.escape(name)}$/, storage) }
    end
  end

  def test_prints_the_next_steps_and_the_first_run_pattern
    output = run_generator.gsub(/\s+/, ' ')

    assert_includes output, 'bin/rails db:migrate'
    assert_includes output, 'classifier.storage = ClassifierStorage.new(key: "spam") classifier.save'
    assert_includes output, 'Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam")) classifier.classify('
    assert_includes output, FIRST_RUN_PATTERN
  end

  def test_second_run_keeps_one_migration_and_reports_each_file_identical
    run_generator
    output = run_generator

    assert_equal 1, Dir.glob(File.join(destination_root, 'db/migrate/*.rb')).size
    assert_match(%r{identical\s+db/migrate/\d{14}_create_trained_classifiers\.rb}, output)
    assert_match(%r{identical\s+app/models/trained_classifier\.rb}, output)
    assert_match(%r{identical\s+app/models/classifier_storage\.rb}, output)
  end

  def test_destroy_removes_the_generated_files_and_prints_no_next_steps
    run_generator
    output = run_generator([], behavior: :revoke)

    assert_no_migration 'db/migrate/create_trained_classifiers.rb'
    assert_no_file 'app/models/trained_classifier.rb'
    assert_no_file 'app/models/classifier_storage.rb'
    refute_includes output, 'bin/rails db:migrate'
  end
end
