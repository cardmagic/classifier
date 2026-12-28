require 'minitest/autorun'
require 'classifier'
require_relative '../../benchmarks/lib/g4/environment'

class EnvironmentTest < Minitest::Test
  def test_records_a_placeholder_instead_of_the_checkout_path
    env = G4::Environment.capture(seed: 42, classifier_source: 'checkout')

    assert_equal '(local path removed)', env[:classifier_gem_path]
    refute env[:classifier_gem_path].start_with?('/')
  end

  def test_records_a_placeholder_instead_of_the_rubygems_path
    # The rubygems source reads Gem.loaded_specs, which only holds the gem when
    # it is activated (under bundler). Stub it with a minimal spec so the test
    # is hermetic and also passes the documented single-file `ruby -Ilib` run.
    original = Gem.loaded_specs['classifier']
    Gem.loaded_specs['classifier'] = Struct.new(:version).new(Gem::Version.new('3.3.0'))

    env = G4::Environment.capture(seed: 42, classifier_source: 'rubygems')

    assert_equal '(local path removed)', env[:classifier_gem_path]
    refute env[:classifier_gem_path].start_with?('/')
  ensure
    if original.nil?
      Gem.loaded_specs.delete('classifier')
    else
      Gem.loaded_specs['classifier'] = original
    end
  end
end
