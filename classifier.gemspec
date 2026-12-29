require_relative 'lib/classifier/version'

Gem::Specification.new do |s|
  s.name        = 'classifier'
  s.version     = Classifier::VERSION
  s.summary     = 'Build a spam filter, document tagger, or ticket and intent router in Ruby from your own examples. Train Naive Bayes, LSI, Logistic Regression, kNN, and TF-IDF models and classify new text locally, with no Python and no external API.'
  s.description = 'A Ruby library for text classification featuring Naive Bayes, LSI (Latent Semantic Indexing), ' \
                  'Logistic Regression, and k-Nearest Neighbors classifiers. Includes TF-IDF vectorization, ' \
                  'streaming/incremental training, pluggable persistence backends, thread safety, and a native ' \
                  'C extension for fast LSI operations.'
  s.author = 'Lucas Carlson'
  s.email = 'lucas@rufy.com'
  s.homepage = 'https://rubyclassifier.com'
  s.metadata = {
    'documentation_uri' => 'https://rubyclassifier.com/docs',
    'source_code_uri' => 'https://github.com/cardmagic/classifier',
    'bug_tracker_uri' => 'https://github.com/cardmagic/classifier/issues',
    'changelog_uri' => 'https://github.com/cardmagic/classifier/blob/master/CHANGELOG.md'
  }
  s.required_ruby_version = '>= 3.3'
  s.files = Dir['{lib,sig,exe}/**/*.{rb,rbs}', 'lib/generators/**/{USAGE,NEXT_STEPS,*.tt}',
                'ext/**/*.{c,h,rb}', 'exe/*', 'bin/*', 'LICENSE',
                'README.md', 'CHANGELOG.md', 'docs/**/*.md', 'test/*']
  s.bindir = 'exe'
  s.executables = %w[classifier keywords]
  s.extensions = ['ext/classifier/extconf.rb', 'ext/classifier_stemmer/extconf.rb']
  s.license = 'LGPL-2.1-only'

  s.add_dependency 'mutex_m', '~> 0.2'
  s.add_dependency 'rake'
  s.add_dependency 'matrix'
  s.add_development_dependency 'minitest'
  s.add_development_dependency 'rbs-inline'
  s.add_development_dependency 'rdoc'
  s.add_development_dependency 'rake-compiler'
  s.add_development_dependency 'webmock'
  s.add_development_dependency 'trustmark', '~> 0.1.0'
end
