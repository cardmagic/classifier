source 'https://rubygems.org'
gemspec

gem 'matrix'
gem 'mutex_m'
gem 'ostruct'

group :test do
  gem 'packed_arena', '~> 0.3.0', require: false
  gem 'rantly', require: false
  gem 'simplecov', require: false
end

group :development do
  gem 'rubocop', require: false
  gem 'rubocop-minitest', require: false
  # steep's ffi dependency doesn't support Ruby 4.0 yet
  install_if -> { RUBY_VERSION < '4.0' } do
    gem 'steep', require: false
  end
end
