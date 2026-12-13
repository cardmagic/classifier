require_relative '../test_helper'
require 'open3'
require 'rbconfig'

class GemspecTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_gem_files_include_every_generator_file
    generator_files = Dir.glob('lib/generators/**/*', base: ROOT).select { |path| File.file?(File.join(ROOT, path)) }

    assert_includes generator_files, 'lib/generators/classifier/install/install_generator.rb'
    assert_includes generator_files, 'lib/generators/classifier/install/USAGE'
    assert_empty generator_files - gemspec.files
  end

  def test_gem_has_no_rails_runtime_dependency
    names = gemspec.runtime_dependencies.map(&:name)

    assert_empty names.grep(/\A(rail|active|action)/i)
  end

  def test_gem_builds_the_stemmer_extension
    stemmer_files = %w[extconf.rb porter.c porter2.c stemmer.c stemmer.h].map { |f| "ext/classifier_stemmer/#{f}" }

    assert_empty stemmer_files - gemspec.files
    assert_includes gemspec.extensions, 'ext/classifier_stemmer/extconf.rb'
    refute_includes gemspec.runtime_dependencies.map(&:name), 'fast-stemmer'
  end

  def test_require_classifier_loads_no_rails
    script = 'require "classifier"; abort "Rails loaded" if defined?(Rails) || defined?(ActiveRecord)'
    output, status = Open3.capture2e(RbConfig.ruby, '-I', File.join(ROOT, 'lib'), '-e', script)

    assert_predicate status, :success?, output
  end

  private

  def gemspec
    Dir.chdir(ROOT) { Gem::Specification.load(File.join(ROOT, 'classifier.gemspec')) }
  end
end
