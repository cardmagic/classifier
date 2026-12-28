require 'etc'
require 'open3'
require 'time'

module G4
  # Facts the results file must state so a rerun can be compared.
  module Environment
    # Result files are committed to a public repository, so the helper records
    # this placeholder instead of the absolute path of the machine that ran
    # the benchmark.
    LOCAL_PATH_REMOVED = '(local path removed)'.freeze

    module_function

    # +tokenizer+ is recorded only when --tokenizer was given, so a run
    # without it writes the same keys as before.
    def capture(seed:, classifier_source:, tokenizer: nil)
      env = { date: Time.now.utc.iso8601, seed: seed,
              ruby: RUBY_DESCRIPTION,
              **classifier(classifier_source),
              fast_stemmer_gem: Gem.loaded_specs['fast-stemmer']&.version&.to_s,
              lsi_backend: Classifier::LSI.backend.to_s,
              os: os_name, cpu: cpu_model, cpus: Etc.nprocessors,
              script_git_sha: git('rev-parse', 'HEAD'),
              script_tree_clean: git('status', '--porcelain', '--', __dir__.sub(%r{/lib/g4\z}, '')).empty? }
      env[:tokenizer] = tokenizer if tokenizer
      env
    end

    def classifier(source)
      if source == 'checkout'
        return { classifier_source: source, classifier_gem: Classifier::VERSION,
                 classifier_gem_path: LOCAL_PATH_REMOVED }
      end

      spec = Gem.loaded_specs.fetch('classifier')
      { classifier_source: source, classifier_gem: spec.version.to_s, classifier_gem_path: LOCAL_PATH_REMOVED }
    end

    def os_name
      release = File.exist?('/etc/os-release') ? File.read('/etc/os-release')[/^PRETTY_NAME="?([^"\n]+)/, 1] : nil
      [release, Etc.uname.values_at(:sysname, :release, :machine).join(' ')].compact.join(', ')
    end

    def cpu_model
      return nil unless File.exist?('/proc/cpuinfo')

      File.read('/proc/cpuinfo')[/^model name\s*:\s*(.+)$/, 1]
    end

    def git(*)
      out, status = Open3.capture2('git', '-C', __dir__, *)
      status.success? ? out.strip : 'unknown'
    end
  end
end
