require_relative 'tokenizer_option'

module G4
  module Source
    module_function

    def checkout?(env)
      env[:classifier_source] == 'checkout'
    end

    def file_stem(env)
      return "#{env[:date][0, 10]}-classifier-#{env[:classifier_gem]}" unless checkout?(env)

      suffix = TokenizerOption.file_suffix(env[:tokenizer])
      ["#{env[:date][0, 10]}-classifier-checkout-#{env[:script_git_sha][0, 7]}", suffix].compact.join('-')
    end

    def title(env)
      return "G4 baseline: classifier #{env[:classifier_gem]}" unless checkout?(env)

      title = "G4 results: classifier #{env[:classifier_gem]} checkout #{env[:script_git_sha][0, 7]}"
      TokenizerOption.file_suffix(env[:tokenizer]) ? "#{title}, tokenizer #{env[:tokenizer]}" : title
    end

    def checkout_error(lib_dir, features:, backend:)
      root = "#{File.expand_path(lib_dir)}/"
      ruby = features.find { |path| path.end_with?('/classifier.rb') }.to_s
      return "classifier loaded from #{ruby}, not #{lib_dir}" unless ruby.start_with?(root)
      return nil unless backend == :native

      native = features.find { |path| path.include?('/classifier/classifier_ext.') }.to_s
      return nil if native.start_with?(root)

      "native extension loaded from #{native}, not #{lib_dir}. Run bundle exec rake compile in the repository root " \
        'first, or set NATIVE_VECTOR=true to use the pure Ruby backend.'
    end
  end
end
