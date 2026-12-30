require_relative '../test_helper'
require 'open3'
require 'rbconfig'

# The shared modules must work for a custom classifier that does not load the
# whole gem.
class SeparateRequireTest < Minitest::Test
  LIBRARY = File.expand_path('../../lib', __dir__)

  def test_streaming_saves_a_checkpoint_without_the_whole_gem
    assert_runs <<~'RUBY_SOURCE'
      require 'tmpdir'
      require 'classifier/storage'
      require 'classifier/streaming'

      class CustomClassifier
        include Classifier::Streaming
        attr_accessor :storage

        def save = storage.write('{}')
      end

      Dir.mktmpdir do |directory|
        classifier = CustomClassifier.new
        classifier.storage = Classifier::Storage::File.new(path: "#{directory}/model.json")
        classifier.save_checkpoint('first')
        abort 'no checkpoint' unless classifier.list_checkpoints == ['first']
      end
    RUBY_SOURCE
  end

  def test_locked_save_writes_a_snapshot_without_the_whole_gem
    assert_runs <<~RUBY_SOURCE
      require 'json'
      require 'mutex_m'
      require 'classifier/locked_save'

      class CustomClassifier
        include Mutex_m
        include Classifier::LockedSave

        def save = write_snapshot { |json| json }

        private

        def as_json_unlocked = { type: 'custom' }
      end

      abort 'wrong snapshot' unless CustomClassifier.new.save == '{"type":"custom"}'
    RUBY_SOURCE
  end

  private

  def assert_runs(script)
    output, status = Open3.capture2e(RbConfig.ruby, '-W0', '-I', LIBRARY, '-e', script)

    assert_predicate status, :success?, output
  end
end
