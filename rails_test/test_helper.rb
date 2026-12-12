$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))

require 'fileutils'
require 'minitest/autorun'
require 'active_record'
require 'rails/generators'
require 'rails/generators/test_case'
require 'classifier'
require 'generators/classifier/install/install_generator'
