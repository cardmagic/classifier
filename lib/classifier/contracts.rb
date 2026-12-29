# rbs_inline: enabled

module Classifier
  # Resolve the verifier's `extend Trustmark` declaration to an opt-in adapter.
  # In normal library use we never load the gem, evaluate contract blocks, or
  # install method wrappers. A consumer using Trustmark elsewhere is unaffected.
  module Trustmark
    ENABLED = ENV['CLASSIFIER_TRUSTMARK'] == '1' #: bool
    require 'trustmark' if ENABLED

    # @rbs () -> bool
    def self.enabled?
      ENABLED
    end

    # @rbs (Module) -> void
    def self.extended(base)
      base.extend(::Trustmark) if ENABLED
    end

    private

    # @rbs () { () [self: ::Trustmark::Contract] -> void } -> nil
    def contract
      nil
    end
  end
  private_constant :Trustmark
end
